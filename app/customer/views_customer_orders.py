"""
Customer Android app JSON API - Phase C9: Orders list, detail, cancel, reorder, change address.

Endpoints (all under `api/customer/...`, login required):
    GET  orders/?tab=active|past&page=   the customer's orders (10 / page). `counts` has the totals for both tabs
    GET  orders/{id}/                    full detail: items, bill, payment, store, rider, status timeline
    POST orders/{id}/cancel/             {reason?}   same rules as the web `cancel_order_customer`
    POST orders/{id}/reorder/            {replace_cart?}   put the items of an old order into the cart (latest price + stock check)
    POST orders/{id}/address/            {address_id}   change the delivery address (only while the store has not accepted the order)

No new logic was written; this reuses the web code:
    views_customer_portal : my_orders (meaning of active/past, invoiced = delivered), order_detail_customer (timeline, rider,
                            can_review), cancel_order_customer (rules + notify), update_delivery_address (customer.address)
    views_customer_tools  : reorder_order (skip closed / out-of-stock products, limit qty to stock)
    store_orders          : order_payable_total, store_name, refund_note, notify_admins, notify_vendor_user
    views_customer_checkout : address helpers (_address_text) - same address rule as checkout
    views_customer_cart   : _load_products / _item_for / _save / _locked_cart (with a row lock on the cart)

Rules:
- Everything belongs to profile.customer only. Another customer's order / address -> 404 `not_found` (JSON, not HTML).
- The database is unchanged (no migration). The status timeline is built from SaleOrder.status + DeliveryInfo times
  (the OrderStatusHistory table belongs to CustomerOrder, not SaleOrder).
- Cancel: like the web - a store order only in `pending`, the shop's own order in `pending` / `confirmed`. transaction.atomic +
  select_for_update, so two taps / two phones cancel only once. Admin / store are notified inside try/except
  (if the notification fails the cancel still goes through). The customer is notified by the push signal itself (C2).
- Reorder: if the cart is empty it is filled directly. If the cart already has items: 409 `cart_not_empty`; the app asks
  the customer and resends with `replace_cart=true`. The cart is unchanged if no item is available.
- The rider's phone is shown only during an active delivery (assigned / picked_up / in_transit) and while the order is active.
- Responses carry `Cache-Control: no-store` (customer_api decorator).
"""
import logging
from django.db import transaction
from django.http import JsonResponse

from ..models import ChatMessage, CustomerAddress, DeliveryInfo, OrderReview, SaleOrder
from . import delivery_pin, store_orders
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
DELIVERY_ACTIVE = ('assigned', 'picked_up', 'in_transit')   # rider phone / live location only in these

STAGE_LABEL = {
    'placed': 'Waiting for the store to respond',
    'accepted': 'Store accepted the order',
    'preparing': 'Order is being prepared',
    'ready': 'Order is ready',
    'rider_assigned': 'Rider assigned',
    'on_way': 'Rider is on the way',
    'delivered': 'Delivered',
    'cancelled': 'Cancelled',
    'rejected': 'Store did not accept the order',
}
# How many timeline steps are complete: stage -> step number (delivery orders)
STAGE_RANK = {'placed': 0, 'accepted': 1, 'preparing': 1, 'ready': 2, 'rider_assigned': 2, 'on_way': 3, 'delivered': 4}


# ---------------------------------------------------------------- small helpers

def _mine(profile, pk):
    """Only this customer's order; another customer's / wrong id -> None (the caller returns a JSON 404)."""
    if not pk:
        return None
    return SaleOrder.objects.filter(pk=pk, customer=profile.customer).first()


def _ok(payload):
    out = {'ok': True}
    out.update(payload)
    return JsonResponse(out)


def chat_subject(order):
    """The `subject` of this order's support chat (C10: each order has its own conversation)."""
    return f'Order #{order.order_no}'[:200]


def _chat_unread(order):
    return ChatMessage.objects.filter(conversation__customer_id=order.customer_id,
                                      conversation__subject=chat_subject(order),
                                      sender_type__in=('admin', 'system'), is_read=False).count()


def _not_found():
    return _err('Order not found.', 404, code='not_found')


def _iso(dt):
    return dt.isoformat() if dt else None


def _qty(v):
    """2.0 -> 2 (whole numbers in the app)."""
    try:
        f = float(v)
        return int(f) if f == int(f) else f
    except (TypeError, ValueError):
        return 0


def _display_status(order):
    """Show invoiced as 'delivered' to the customer (like the web)."""
    return 'delivered' if order.status in DONE_STATUSES else order.status


def _delivery_of(order):
    """The order's DeliveryInfo (no extra query if select_related was used). None if missing."""
    try:
        return order.delivery_info
    except DeliveryInfo.DoesNotExist:
        return None


def _note_value(order, prefix):
    """The last line of order.notes that starts with `prefix` (written by checkout). '' if none."""
    for line in reversed((order.notes or '').splitlines()):
        if line.startswith(prefix):
            return line[len(prefix):].strip()
    return ''


def _delivery_type(order, di):
    """standard / express / pickup / '' (not recognised)."""
    if di is not None and di.delivery_type == 'customer_pickup':
        return 'pickup'
    word = _note_value(order, 'Delivery:').lower()
    return word if word in ('standard', 'express', 'pickup') else ''


def _address_line(order):
    """The order's delivery address (from the note written by checkout or by an address change). '' for pickup / old orders."""
    # 'Address (badla gaya):' is the old marker of already-saved orders; new changes write 'Address (changed):'
    return (_note_value(order, 'Address (changed):') or _note_value(order, 'Address (badla gaya):')
            or _note_value(order, 'Address:'))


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
    """Rule of the web `cancel_order_customer`: a store order only when pending, the shop's own order when pending / confirmed."""
    allowed = ('pending',) if order.vendor_id else ('pending', 'confirmed')
    return order.status in allowed


def _cancel_hint(order):
    if _can_cancel(order) or order.status in ('cancelled',) + DONE_STATUSES:
        return ''
    if order.vendor_id and order.status == 'confirmed':
        return 'The store has accepted this order. Please contact the store to cancel.'
    return 'This order cannot be cancelled right now. Please contact the store.'


def _payment_labels():
    try:
        methods, numbers = get_payment_options()
    except Exception:
        logger.exception('could not load payment_options')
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
    """No extra query if prefetched."""
    return list(order.items.all())


def _totals(order, items):
    subtotal = sum((i.total_amt or ZERO for i in items), ZERO)
    discount = order.discount_value or ZERO
    fee = order.delivery_fee or ZERO
    return subtotal, discount, fee, subtotal - discount + fee


# ---------------------------------------------------------------- one order in the list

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
        return _err('Tab must be either active or past.', 400, code='bad_tab')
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
    rows = list(qs[start:start + PAGE_SIZE + 1])          # +1 only to know whether a next page exists
    has_more = len(rows) > PAGE_SIZE
    return _ok({'tab': tab, 'page': page, 'has_more': has_more, 'counts': counts,
                'orders': [_list_row(o) for o in rows[:PAGE_SIZE]]})


# ---------------------------------------------------------------- GET orders/{id}/

def _timeline(order, di, stage, prof):
    """Status steps. If cancelled: 'Order received' -> 'Cancelled / Rejected'."""
    placed_at = order.created_at or order.order_date
    if stage in ('cancelled', 'rejected'):
        return [
            {'key': 'placed', 'label': 'Order received', 'time': _iso(placed_at), 'done': True, 'current': False},
            {'key': stage, 'label': STAGE_LABEL[stage], 'time': _iso(order.vendor_responded_at or order.updated_at),
             'done': True, 'current': True},
        ], 1

    pickup = _delivery_type(order, di) == 'pickup'
    rank = STAGE_RANK.get(stage, 0)
    steps = [
        ('placed', 'Order received', placed_at),
        ('accepted', 'Store accepted', order.vendor_responded_at),
        ('ready', 'Ready for pickup' if pickup else 'Order ready', None),
    ]
    if not pickup:
        steps.append(('on_way', 'Rider on the way', di.picked_up_at if di else None))
    steps.append(('delivered', 'Picked up' if pickup else 'Delivered',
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
        # only when the address can be changed (list for the app); otherwise empty
        'addresses': ([_address_json(a) for a in CustomerAddress.objects.filter(customer_id=order.customer_id)
                       .order_by('-is_default', '-created_at')[:20]] if can_edit_address else []),
        'can_reorder': bool(items),
        'delivery_pin': delivery_pin.customer_pin(order),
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
            return _err('This order has already been cancelled.', 409, code='already_cancelled')
        if not _can_cancel(order):
            if order.vendor_id and order.status == 'confirmed':
                return _err('The store has accepted this order. Please contact the store to cancel.', 409,
                            code='not_cancellable')
            return _err(f'This order cannot be cancelled (status: {order.get_status_display()}).', 409,
                        code='not_cancellable')

        order.status = 'cancelled'
        order.notes = ((order.notes or '') + f'\n❌ Cancelled by customer: {reason}').strip()
        order.save(update_fields=['status', 'notes', 'updated_at'])
        try:
            profile.record_failed_order(f'Cancelled order #{order.order_no}: {reason}')    # like the web
        except Exception:
            logger.exception('Customer cancel: trust record error')

    # notify after the transaction, inside try/except: a failure never blocks the cancel
    customer = profile.customer
    try:
        msg = f'Customer: {customer.name}\nReason: {reason}'
        store_orders.notify_admins(f'❌ Order Cancelled - #{order.order_no}', msg,
                                   link=f'/orders/sale/{order.id}/', kind='warning')
        store_orders.notify_vendor_user(order, f'❌ Order #{order.order_no} cancelled', msg, kind='warning')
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
    return _ok({'message': f'Order #{order.order_no} has been cancelled.', 'order': _detail(fresh)})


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
        return _err('This order has no items.', 409, code='nothing_available')

    products = _load_products([ln.product_id for ln in lines])
    new_items, skipped, reduced = {}, [], []
    for ln in lines:
        p = products.get(ln.product_id)
        name = ln.product.name
        if p is None:
            skipped.append({'name': name, 'reason': 'No longer available'})
            continue
        if not _is_open(p):
            skipped.append({'name': name, 'reason': 'Store is currently closed'})
            continue
        stock = _stock_of(p)
        want = max(int(_qty(ln.qty)), 1)
        got = min(want, stock)
        if got < 1:
            skipped.append({'name': name, 'reason': 'Out of stock'})
            continue
        if got < want:
            reduced.append({'name': name, 'wanted': want, 'got': got})
        new_items[str(p.pk)] = _item_for(p, got)
    if not new_items:
        return _err('None of the products in this order are available right now.', 409, code='nothing_available', skipped=skipped)
    if len(new_items) > MAX_LINES:
        new_items = dict(list(new_items.items())[:MAX_LINES])

    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        if cart.items and not replace:
            count = sum(_int(it.get('quantity'), 0) or 0 for it in cart.items.values() if isinstance(it, dict))
            return _err('Your cart already has items. Remove them and add the items from this order instead?', 409,
                        code='cart_not_empty', cart_count=count)
        payload = _save(cart, new_items, profile.customer)

    added = len(new_items)
    msg = f'{added} {"item" if added == 1 else "items"} added to your cart at today\'s prices.'
    if skipped or reduced:
        msg += ' Some items were reduced or unavailable.'
    return _ok({'message': msg, 'added': added, 'skipped': skipped, 'reduced': reduced, 'cart': payload})


# ---------------------------------------------------------------- POST orders/{id}/address/

@customer_api(['POST'])
def api_order_address(request, profile, pk):
    body = _data(request)
    addr_id = _int(body.get('address_id'))
    if not addr_id:
        return _err('Please choose an address.', 400, code='bad_address')
    customer = profile.customer
    with transaction.atomic():
        order = SaleOrder.objects.select_for_update().filter(pk=pk, customer=customer).first()
        if order is None:
            return _not_found()
        di = _delivery_of(order)
        if _delivery_type(order, di) == 'pickup':
            return _err('A pickup order has no delivery address.', 409, code='pickup_order')
        if order.status != 'pending':
            return _err('The store has accepted this order, so the address can no longer be changed. Please contact the store.', 409,
                        code='not_editable')
        addr = CustomerAddress.objects.filter(pk=addr_id, customer=customer).first()
        if addr is None:
            return _err('Address not found.', 404, code='address_not_found')

        text = _address_text(addr)
        # like the web update_delivery_address: customer.address + default address (vendors / riders see this)
        customer.address = text
        customer.save(update_fields=['address'])
        if not addr.is_default:
            addr.is_default = True
            addr.save()
        line = f'Address (changed): {addr.full_name}, {addr.phone}, {text}'
        order.notes = ((order.notes or '') + '\n' + line).strip()
        order.save(update_fields=['notes', 'updated_at'])

    try:
        store_orders.notify_vendor_user(order, f'📍 Order #{order.order_no} address changed',
                                        f'New address: {text}', kind='info')
    except Exception:
        logger.exception('Address change: vendor notify error')

    fresh = (SaleOrder.objects.filter(pk=order.pk)
             .select_related('vendor__portal_profile', 'delivery_info__rider')
             .prefetch_related('items__product').first())
    return _ok({'message': 'Delivery address updated.', 'order': _detail(fresh)})
