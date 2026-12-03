"""
Customer Android app ki JSON API - Phase C9: Orders list, detail, cancel, reorder, address badalna.

Endpoints (sab `api/customer/...`, login zaroori):
    GET  orders/?tab=active|past&page=   customer ke orders (10 / page). `counts` mein dono tabs ki ginti
    GET  orders/{id}/                    poora detail: items, bill, payment, store, rider, status timeline
    POST orders/{id}/cancel/             {reason?}   web `cancel_order_customer` ke rules
    POST orders/{id}/reorder/            {replace_cart?}   purane order ka maal cart mein (taza qeemat + stock check)
    POST orders/{id}/address/            {address_id}   delivery address badlo (sirf jab store ne qubool na kiya ho)

Logic naya nahi likha, web ka hi reuse hai:
    views_customer_portal : my_orders (active/past ka matlab, invoiced = delivered), order_detail_customer (timeline, rider,
                            can_review), cancel_order_customer (rules + notify), update_delivery_address (customer.address)
    views_customer_tools  : reorder_order (band / khatam product chhod do, qty stock tak)
    store_orders          : order_payable_total, store_name, refund_note, notify_admins, notify_vendor_user
    views_customer_checkout : address helpers (_address_text) - checkout jaisa hi address rule
    views_customer_cart   : _load_products / _item_for / _save / _locked_cart (cart ki row lock ke sath)

Rules:
- Sab kuch sirf profile.customer ka. Doosre customer ka order / address -> 404 `not_found` (JSON, HTML nahi).
- Database mein kuch nahi badla (migration nahi). Status timeline SaleOrder.status + DeliveryInfo ke waqton se banti hai
  (OrderStatusHistory table CustomerOrder ki hai, SaleOrder ki nahi).
- Cancel: web jaisa - store ka order sirf `pending` mein, shop ka apna order `pending` / `confirmed` mein. transaction.atomic +
  select_for_update, is liye do tap / do phone se ek hi cancel hota hai. Admin / store ko khabar try/except mein
  (khabar fail ho to bhi cancel nahi rukta). Customer ko push signal se khud jati hai (C2).
- Reorder: cart khali ho to seedha bharta hai. Cart mein pehle se maal ho to 409 `cart_not_empty`; app puch kar
  `replace_cart=true` ke sath dobara bhejti hai. Cart mein kuch nahi badalta agar koi item bhi available na ho.
- Rider ka phone sirf active delivery ke dauran (assigned / picked_up / in_transit) aur order active hone par.
- Jawab `Cache-Control: no-store` (customer_api decorator).
"""
import logging
from django.db import transaction
from django.http import JsonResponse

from ..models import ChatMessage, CustomerAddress, DeliveryInfo, OrderReview, SaleOrder
from . import store_orders
from .payment_options import get_payment_options
from .views_customer_api import _data, _err, _media_url, _s, customer_api
from .views_customer_cart import MAX_LINES, ZERO, _int, _is_open, _item_for, _load_products, _locked_cart, _save, _stock_of
from .views_customer_checkout import _address_json, _address_text, _plain
from .views_customer_home import _f
from .views_stores import CURRENCY

logger = logging.getLogger(__name__)

PAGE_SIZE = 10
ACTIVE_STATUSES = ('pending', 'confirmed', 'processing', 'ready', 'partially_delivered')
PAST_STATUSES = ('delivered', 'invoiced', 'cancelled')
DONE_STATUSES = ('delivered', 'invoiced')
DELIVERY_ACTIVE = ('assigned', 'picked_up', 'in_transit')   # rider ka phone / live location in mein hi

STAGE_LABEL = {
    'placed': 'Store ke jawab ka intezar',
    'accepted': 'Store ne order qubool kar liya',
    'preparing': 'Order tayyar ho raha hai',
    'ready': 'Order tayyar hai',
    'rider_assigned': 'Rider assign ho gaya',
    'on_way': 'Rider raste mein hai',
    'delivered': 'Deliver ho gaya',
    'cancelled': 'Cancel ho gaya',
    'rejected': 'Store ne qubool nahi kiya',
}
# Timeline mein kitne qadam poore: stage -> qadam ka number (delivery wale order)
STAGE_RANK = {'placed': 0, 'accepted': 1, 'preparing': 1, 'ready': 2, 'rider_assigned': 2, 'on_way': 3, 'delivered': 4}


# ---------------------------------------------------------------- chhote helpers

def _mine(profile, pk):
    """Sirf is customer ka order; doosre ka / ghalat id -> None (caller JSON 404 deta hai)."""
    if not pk:
        return None
    return SaleOrder.objects.filter(pk=pk, customer=profile.customer).first()


def _ok(payload):
    out = {'ok': True}
    out.update(payload)
    return JsonResponse(out)


def chat_subject(order):
    """Is order ki support chat ka `subject` (C10: har order ki apni conversation)."""
    return f'Order #{order.order_no}'[:200]


def _chat_unread(order):
    return ChatMessage.objects.filter(conversation__customer_id=order.customer_id,
                                      conversation__subject=chat_subject(order),
                                      sender_type__in=('admin', 'system'), is_read=False).count()


def _not_found():
    return _err('Yeh order nahi mila.', 404, code='not_found')


def _iso(dt):
    return dt.isoformat() if dt else None


def _qty(v):
    """2.0 -> 2 (app mein poori ginti)."""
    try:
        f = float(v)
        return int(f) if f == int(f) else f
    except (TypeError, ValueError):
        return 0


def _display_status(order):
    """invoiced ko customer ko 'delivered' dikhao (web jaisa)."""
    return 'delivered' if order.status in DONE_STATUSES else order.status


def _delivery_of(order):
    """Order ki DeliveryInfo (select_related ho to query nahi lagti). Na ho to None."""
    try:
        return order.delivery_info
    except DeliveryInfo.DoesNotExist:
        return None


def _note_value(order, prefix):
    """order.notes ki aakhri line jo `prefix` se shuru ho (checkout ne likhi). Na ho to ''."""
    for line in reversed((order.notes or '').splitlines()):
        if line.startswith(prefix):
            return line[len(prefix):].strip()
    return ''


def _delivery_type(order, di):
    """standard / express / pickup / '' (pehchan nahi hui)."""
    if di is not None and di.delivery_type == 'customer_pickup':
        return 'pickup'
    word = _note_value(order, 'Delivery:').lower()
    return word if word in ('standard', 'express', 'pickup') else ''


def _address_line(order):
    """Order ka delivery address (checkout ya address-badalne ki likhi hui note se). Pickup / purana order ho to ''."""
    return _note_value(order, 'Address (badla gaya):') or _note_value(order, 'Address:')


def _stage(order, di):
    st = order.status
    if st == 'cancelled':
        return 'rejected' if (order.vendor_id and (order.reject_reason or '').strip()) else 'cancelled'
    if st in DONE_STATUSES:
        return 'delivered'
    if st == 'partially_delivered':
        return 'on_way'
    if di is not None and di.status in ('picked_up', 'in_transit'):
        return 'on_way'
    if di is not None and di.status == 'assigned':
        return 'rider_assigned'
    if st == 'ready':
        return 'ready'
    if st == 'processing':
        return 'preparing'
    if st == 'confirmed':
        return 'accepted'
    return 'placed'


def _can_cancel(order):
    """Web `cancel_order_customer` ka rule: store order sirf pending, shop ka apna pending / confirmed."""
    allowed = ('pending',) if order.vendor_id else ('pending', 'confirmed')
    return order.status in allowed


def _cancel_hint(order):
    if _can_cancel(order) or order.status in ('cancelled',) + DONE_STATUSES:
        return ''
    if order.vendor_id and order.status == 'confirmed':
        return 'Store order qubool kar chuka hai. Cancel ke liye store se rabta karein.'
    return 'Is waqt order cancel nahi ho sakta. Store se rabta karein.'


def _payment_labels():
    try:
        methods, numbers = get_payment_options()
    except Exception:
        logger.exception('payment_options nahi mile')
        return {}, {}
    return {value: _plain(label) for value, label, _desc in methods}, dict(numbers or {})


def _eta(prof, order):
    if not prof or order.status not in ACTIVE_STATUSES:
        return ''
    return f'{prof.delivery_time_min}-{prof.delivery_time_max} min'


def _store_json(order, prof):
    if prof is not None:
        vendor = getattr(prof, 'vendor', None)
        return {'id': prof.pk, 'name': prof.business_name, 'logo': _media_url(prof.logo),
                'phone': (vendor.contact_number if vendor else '') or '', 'city': prof.city or ''}
    return {'id': None, 'name': store_orders.store_name(order.vendor_id), 'logo': None, 'phone': '', 'city': ''}


def _items_of(order):
    """Prefetch ho to query nahi lagti."""
    return list(order.items.all())


def _totals(order, items):
    subtotal = sum((i.total_amt or ZERO for i in items), ZERO)
    discount = order.discount_value or ZERO
    fee = order.delivery_fee or ZERO
    return subtotal, discount, fee, subtotal - discount + fee


# ---------------------------------------------------------------- list ka ek order

def _list_row(order):
    di = _delivery_of(order)
    stage = _stage(order, di)
    prof = getattr(order.vendor, 'portal_profile', None) if order.vendor_id else None
    items = _items_of(order)
    _sub, _disc, _fee, total = _totals(order, items)
    first = items[0].product if items else None
    names = [i.product.name for i in items[:3]]
    more = len(items) - len(names)
    return {
        'id': order.pk,
        'order_no': order.order_no,
        'status': _display_status(order),
        'stage': stage,
        'status_label': STAGE_LABEL[stage],
        'is_active': order.status in ACTIVE_STATUSES,
        'store': {'id': prof.pk if prof else None,
                  'name': prof.business_name if prof else store_orders.store_name(order.vendor_id),
                  'logo': _media_url(prof.logo) if prof else None},
        'items_count': sum(int(_qty(i.qty)) for i in items),
        'items_preview': ', '.join(names) + (f' +{more}' if more > 0 else ''),
        'thumb': _media_url(first.image) if first is not None else None,
        'total': _f(total),
        'currency': CURRENCY,
        'payment_method': order.payment_method or 'cod',
        'trackable': stage == 'on_way' and di is not None and di.status in ('picked_up', 'in_transit'),
        'created_at': _iso(order.created_at or order.order_date),
    }


# ---------------------------------------------------------------- GET orders/

@customer_api(['GET'])
def api_orders(request, profile):
    tab = (request.GET.get('tab') or 'active').strip().lower()
    if tab not in ('active', 'past'):
        return _err('Tab sirf active ya past ho sakta hai.', 400, code='bad_tab')
    page = _int(request.GET.get('page'), 1)
    if page is None or page < 1:
        page = 1

    base = SaleOrder.objects.filter(customer=profile.customer)
    counts = {'active': base.filter(status__in=ACTIVE_STATUSES).count(),
              'past': base.filter(status__in=PAST_STATUSES).count()}
    statuses = ACTIVE_STATUSES if tab == 'active' else PAST_STATUSES
    qs = (base.filter(status__in=statuses)
          .select_related('vendor__portal_profile', 'delivery_info')
          .prefetch_related('items__product')
          .order_by('-order_date', '-pk'))
    start = (page - 1) * PAGE_SIZE
    rows = list(qs[start:start + PAGE_SIZE + 1])          # +1 sirf yeh jaanne ke liye ke agla page hai
    has_more = len(rows) > PAGE_SIZE
    return _ok({'tab': tab, 'page': page, 'has_more': has_more, 'counts': counts,
                'orders': [_list_row(o) for o in rows[:PAGE_SIZE]]})


# ---------------------------------------------------------------- GET orders/{id}/

def _timeline(order, di, stage, prof):
    """Status ke qadam. Cancel ho to: 'Order mil gaya' -> 'Cancel / Reject'."""
    placed_at = order.created_at or order.order_date
    if stage in ('cancelled', 'rejected'):
        return [
            {'key': 'placed', 'label': 'Order mil gaya', 'time': _iso(placed_at), 'done': True, 'current': False},
            {'key': stage, 'label': STAGE_LABEL[stage], 'time': _iso(order.vendor_responded_at or order.updated_at),
             'done': True, 'current': True},
        ], 1

    pickup = _delivery_type(order, di) == 'pickup'
    rank = STAGE_RANK.get(stage, 0)
    steps = [
        ('placed', 'Order mil gaya', placed_at),
        ('accepted', 'Store ne qubool kiya', order.vendor_responded_at),
        ('ready', 'Pickup ke liye tayyar' if pickup else 'Order tayyar', None),
    ]
    if not pickup:
        steps.append(('on_way', 'Rider raste mein', di.picked_up_at if di else None))
    steps.append(('delivered', 'Le liya' if pickup else 'Pohanch gaya',
                  (di.delivered_at if di else None) or (order.updated_at if stage == 'delivered' else None)))
    out = []
    for key, label, at in steps:
        step_rank = {'placed': 0, 'accepted': 1, 'ready': 2, 'on_way': 3, 'delivered': 4}[key]
        out.append({'key': key, 'label': label, 'time': _iso(at), 'done': rank >= step_rank, 'current': False})
    current = max((n for n, s in enumerate(out) if s['done']), default=0)
    out[current]['current'] = True
    return out, current


def _rider_json(order, di):
    if di is None or getattr(di, 'rider', None) is None:
        return None
    r = di.rider
    active = order.status in ACTIVE_STATUSES and di.status in DELIVERY_ACTIVE
    return {'name': r.name, 'vehicle': r.vehicle or '', 'status': di.status,
            'phone': (r.phone or '') if active else ''}


def _detail(order):
    di = _delivery_of(order)
    stage = _stage(order, di)
    prof = store_orders.get_store_profile(order.vendor_id) if order.vendor_id else None
    items = _items_of(order)
    subtotal, discount, fee, total = _totals(order, items)
    labels, numbers = _payment_labels()
    method = order.payment_method or 'cod'
    online = method != 'cod'
    active = order.status in ACTIVE_STATUSES
    timeline, current = _timeline(order, di, stage, prof)
    review = OrderReview.objects.filter(sale_order=order).first()
    rejected = stage == 'rejected'
    delivered = order.status in DONE_STATUSES
    rider = _rider_json(order, di)
    dtype = _delivery_type(order, di)
    can_edit_address = order.status == 'pending' and dtype != 'pickup'

    return {
        'id': order.pk,
        'order_no': order.order_no,
        'status': _display_status(order),
        'stage': stage,
        'status_label': STAGE_LABEL[stage],
        'is_active': active,
        'created_at': _iso(order.created_at or order.order_date),
        'eta': _eta(prof, order),
        'store': _store_json(order, prof),
        'items': [{
            'product_id': i.product_id, 'name': i.product.name, 'image': _media_url(i.product.image),
            'quantity': _qty(i.qty), 'price': _f(i.price), 'line_total': _f(i.total_amt),
        } for i in items],
        'items_count': sum(int(_qty(i.qty)) for i in items),
        'bill': {'subtotal': _f(subtotal), 'discount': _f(discount), 'delivery_fee': _f(fee), 'total': _f(total),
                 'coupon_code': order.coupon_code or '', 'currency': CURRENCY},
        'payment': {'method': method, 'label': labels.get(method) or ('Cash on Delivery' if not online else method),
                    'is_online': online,
                    'number': numbers.get(method, '') if (online and active) else ''},
        'delivery': {'type': dtype, 'address': _address_line(order), 'note': ''},
        'rider': rider,
        'timeline': timeline,
        'current_step': current,
        'trackable': stage == 'on_way' and di is not None and di.status in ('picked_up', 'in_transit'),
        'can_cancel': _can_cancel(order),
        'cancel_hint': _cancel_hint(order),
        'can_edit_address': can_edit_address,
        # sirf jab address badla ja sakta ho (app ki list ke liye); warna khali
        'addresses': ([_address_json(a) for a in CustomerAddress.objects.filter(customer_id=order.customer_id)
                       .order_by('-is_default', '-created_at')[:20]] if can_edit_address else []),
        'can_reorder': bool(items),
        'rejected': rejected,
        'reject_reason': (order.reject_reason or '') if rejected else '',
        'refund_note': store_orders.refund_note(order) if rejected else '',
        'chat_unread': _chat_unread(order),
        'rated': review is not None,
        'can_rate': delivered and review is None and (bool(order.vendor_id) or rider is not None),
    }


@customer_api(['GET'])
def api_order_detail(request, profile, pk):
    order = (SaleOrder.objects.filter(pk=pk, customer=profile.customer)
             .select_related('vendor__portal_profile', 'delivery_info__rider')
             .prefetch_related('items__product').first())
    if order is None:
        return _not_found()
    return _ok({'order': _detail(order)})


# ---------------------------------------------------------------- POST orders/{id}/cancel/

@customer_api(['POST'])
def api_order_cancel(request, profile, pk):
    body = _data(request)
    reason = _s(body, 'reason', 200) or 'Customer requested cancellation'
    with transaction.atomic():
        order = SaleOrder.objects.select_for_update().filter(pk=pk, customer=profile.customer).first()
        if order is None:
            return _not_found()
        if order.status == 'cancelled':
            return _err('Yeh order pehle hi cancel ho chuka hai.', 409, code='already_cancelled')
        if not _can_cancel(order):
            if order.vendor_id and order.status == 'confirmed':
                return _err('Store order qubool kar chuka hai. Cancel ke liye store se rabta karein.', 409,
                            code='not_cancellable')
            return _err(f'Is order ko cancel nahi kiya ja sakta (status: {order.get_status_display()}).', 409,
                        code='not_cancellable')

        order.status = 'cancelled'
        order.notes = ((order.notes or '') + f'\n❌ Customer ne cancel kiya: {reason}').strip()
        order.save(update_fields=['status', 'notes', 'updated_at'])
        try:
            profile.record_failed_order(f'Cancelled order #{order.order_no}: {reason}')    # web jaisa
        except Exception:
            logger.exception('Customer cancel: trust record error')

    # khabar transaction ke baad, try/except mein: fail ho to cancel kabhi nahi rukta
    customer = profile.customer
    try:
        msg = f'Customer: {customer.name}\nReason: {reason}'
        store_orders.notify_admins(f'❌ Order Cancelled - #{order.order_no}', msg,
                                   link=f'/orders/sale/{order.id}/', kind='warning')
        store_orders.notify_vendor_user(order, f'❌ Order #{order.order_no} cancel ho gaya', msg, kind='warning')
    except Exception:
        logger.exception('Customer cancel: notify error')
    try:
        if order.vendor_id:
            from .. import vendor_push
            vendor_push.notify_order_cancelled(order.pk)
    except Exception:
        logger.exception('Customer cancel: vendor push error')

    fresh = (SaleOrder.objects.filter(pk=order.pk)
             .select_related('vendor__portal_profile', 'delivery_info__rider')
             .prefetch_related('items__product').first())
    return _ok({'message': f'Order #{order.order_no} cancel ho gaya.', 'order': _detail(fresh)})


# ---------------------------------------------------------------- POST orders/{id}/reorder/

@customer_api(['POST'])
def api_order_reorder(request, profile, pk):
    body = _data(request)
    replace = str(body.get('replace_cart', '')).lower() in ('1', 'true', 'yes')
    order = _mine(profile, pk)
    if order is None:
        return _not_found()
    lines = list(order.items.select_related('product'))
    if not lines:
        return _err('Is order mein koi item nahi.', 409, code='nothing_available')

    products = _load_products([ln.product_id for ln in lines])
    new_items, skipped, reduced = {}, [], []
    for ln in lines:
        p = products.get(ln.product_id)
        name = ln.product.name
        if p is None:
            skipped.append({'name': name, 'reason': 'Ab available nahi'})
            continue
        if not _is_open(p):
            skipped.append({'name': name, 'reason': 'Store abhi band hai'})
            continue
        stock = _stock_of(p)
        want = max(int(_qty(ln.qty)), 1)
        got = min(want, stock)
        if got < 1:
            skipped.append({'name': name, 'reason': 'Stock khatam'})
            continue
        if got < want:
            reduced.append({'name': name, 'wanted': want, 'got': got})
        new_items[str(p.pk)] = _item_for(p, got)
    if not new_items:
        return _err('Is order ka koi product abhi available nahi.', 409, code='nothing_available', skipped=skipped)
    if len(new_items) > MAX_LINES:
        new_items = dict(list(new_items.items())[:MAX_LINES])

    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        if cart.items and not replace:
            count = sum(_int(it.get('quantity'), 0) or 0 for it in cart.items.values() if isinstance(it, dict))
            return _err('Aap ke cart mein pehle se maal hai. Usay hata kar is order ka maal lein?', 409,
                        code='cart_not_empty', cart_count=count)
        payload = _save(cart, new_items, profile.customer)

    added = len(new_items)
    msg = f'{added} item cart mein daal diye. Qeemat aaj ki hai.'
    if skipped or reduced:
        msg += ' Kuch items kam ya available nahi the.'
    return _ok({'message': msg, 'added': added, 'skipped': skipped, 'reduced': reduced, 'cart': payload})


# ---------------------------------------------------------------- POST orders/{id}/address/

@customer_api(['POST'])
def api_order_address(request, profile, pk):
    body = _data(request)
    addr_id = _int(body.get('address_id'))
    if not addr_id:
        return _err('Address chunein.', 400, code='bad_address')
    customer = profile.customer
    with transaction.atomic():
        order = SaleOrder.objects.select_for_update().filter(pk=pk, customer=customer).first()
        if order is None:
            return _not_found()
        di = _delivery_of(order)
        if _delivery_type(order, di) == 'pickup':
            return _err('Pickup order mein address nahi hota.', 409, code='pickup_order')
        if order.status != 'pending':
            return _err('Store order qubool kar chuka hai, ab address nahi badal sakta. Store se rabta karein.', 409,
                        code='not_editable')
        addr = CustomerAddress.objects.filter(pk=addr_id, customer=customer).first()
        if addr is None:
            return _err('Yeh address nahi mila', 404, code='address_not_found')

        text = _address_text(addr)
        # web update_delivery_address jaisa: customer.address + default address (vendor / rider yahi dekhte hain)
        customer.address = text
        customer.save(update_fields=['address'])
        if not addr.is_default:
            addr.is_default = True
            addr.save()
        line = f'Address (badla gaya): {addr.full_name}, {addr.phone}, {text}'
        order.notes = ((order.notes or '') + '\n' + line).strip()
        order.save(update_fields=['notes', 'updated_at'])

    try:
        store_orders.notify_vendor_user(order, f'📍 Order #{order.order_no} ka address badla',
                                        f'Naya address: {text}', kind='info')
    except Exception:
        logger.exception('Address change: vendor notify error')

    fresh = (SaleOrder.objects.filter(pk=order.pk)
             .select_related('vendor__portal_profile', 'delivery_info__rider')
             .prefetch_related('items__product').first())
    return _ok({'message': 'Delivery address badal gaya.', 'order': _detail(fresh)})
