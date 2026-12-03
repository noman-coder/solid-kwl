"""
Customer Android app ki JSON API - Phase C8-A: Checkout, coupon, order place.

Endpoints (sab `api/customer/...`, login zaroori):
    GET  checkout/?delivery_type=&coupon=&address_id=
                         addresses, delivery options, payment options, coupon, bill, otp ka haal
    POST coupon/apply/   {code, delivery_type?, address_id?}   coupon parkho (throttle: 10 koshish / 10 minute)
    POST coupon/remove/  {delivery_type?, address_id?}          coupon ke baghair bill wapas
    POST orders/place/   {idempotency_key, address_id, delivery_type, payment_method, coupon?, expected_total?}

Logic naya nahi likha, web ka hi reuse hai:
    views_customer_cart   : build_cart (qeemat / stock / store rules / can_checkout), CustomerCart
    views_customer_portal : calculate_cart_data (subtotal / delivery / store rules), calculate_delivery_charges
    store_orders          : validate_cart_for_order, store_order_fields, notify_vendor_new_order, email_new_order,
                            notify_admins, order_payable_total
    coupons               : evaluate (rules), apply_to_new_order (redeem, limit lock ke sath)
    payment_options       : get_payment_options (COD + JazzCash / EasyPaisa jab number likha ho)
    views_customer_api    : is_order_verified (web wala OTP rule: trusted customer ko nahi)

Farq sirf itna (app ke paas session nahi):
- Coupon session ki jagah har request mein `coupon` code ke sath (server par kuch save nahi hota).
- Double order se bachao: `idempotency_key` (CustomerOrderKey, migration 0068). Wahi key dobara aaye to naya order
  nahi banta, pehla order wapas milta hai (`duplicate: true`).
- Delivery address: customer ka chuna hua address (`address_id`, sirf apna). Web ki tarah order mein alag address
  column nahi, vendor / rider `customer.address` dekhte hain; is liye chuna hua address customer.address aur default
  address ban jata hai (web `update_delivery_address` jaisa) aur order ke notes mein bhi likha jata hai.

Rules:
- Sab kuch sirf profile.customer ka (cart, address, key). Doosre ka address -> 404.
- Paisa / stock / order: transaction.atomic; customer ki profile row + cart row + Inventory rows select_for_update.
  Isi lock se do phone / do tap ek saath chalen to ek hi order banta hai.
- `expected_total` bhejein to qeemat badli hone par order nahi banta (409 `price_changed` + naya bill).
- Jawab `Cache-Control: no-store`. Order ke baad ke kaam (vendor ko khabar, email, admin alert) on_commit mein, try/except:
  inme se kuch fail ho to bhi order kabhi nahi rukta.
"""
import logging
import re
from datetime import timedelta
from decimal import Decimal
from types import SimpleNamespace

from django.db import IntegrityError, transaction
from django.http import JsonResponse
from django.utils.timezone import now

from ..models import (CompanyInfo, CustomerAddress, CustomerOrderKey, CustomerProfile, Inventory, SaleOrder,
                      SaleOrderItem, Warehouse)
from . import coupons as coupon_engine
from . import store_orders
from .payment_options import get_payment_options
from .views_coupons import _throttled
from .views_customer_api import _data, _err, _s, customer_api, is_order_verified, order_otp_required
from .views_customer_cart import MAX_QTY, ZERO, _get_cart, _int, _locked_cart, _money, build_cart
from .views_customer_home import _f
from .views_customer_portal import calculate_cart_data, get_client_ip
from .views_stores import CURRENCY

logger = logging.getLogger(__name__)

KEY_RE = re.compile(r'^[A-Za-z0-9_-]{8,64}$')
DUPLICATE_WINDOW = timedelta(seconds=30)      # web place_order jaisa
VALID_DELIVERY = ('standard', 'express', 'pickup')


class _Fail(Exception):
    """transaction rollback karke yeh jawab lautao."""

    def __init__(self, response):
        super().__init__('checkout failed')
        self.response = response


# ---------------------------------------------------------------- chhote helpers

def _plain(label):
    """'🚚 Standard Delivery' -> 'Standard Delivery' (shuru ke emoji / nishan hata do)."""
    return re.sub(r'^[^\w]+', '', label or '').strip()


def _address_json(a):
    if a is None:
        return None
    parts = [a.address_line_1, a.address_line_2 or '', a.city]
    return {
        'id': a.pk, 'type': a.address_type, 'full_name': a.full_name, 'phone': a.phone,
        'address_line_1': a.address_line_1, 'address_line_2': a.address_line_2 or '', 'city': a.city,
        'postal_code': a.postal_code or '', 'landmark': a.landmark or '', 'is_default': bool(a.is_default),
        'full_address': ', '.join(p for p in parts if p),
    }


def _address_text(a):
    """customer.address jaisa text: 'line 1, city[, postal]'."""
    text = f'{a.address_line_1}, {a.city}'
    return text + (f', {a.postal_code}' if a.postal_code else '')


def _pick_address(customer, raw_id):
    """(address, error_response). raw_id khali ho to default (ya pehla) address. Doosre ka / ghalat id -> 404."""
    if raw_id in (None, ''):
        addr = (CustomerAddress.objects.filter(customer=customer, is_default=True).first()
                or CustomerAddress.objects.filter(customer=customer).first())
        return addr, None
    pk = _int(raw_id)
    addr = CustomerAddress.objects.filter(pk=pk, customer=customer).first() if pk else None
    if addr is None:
        return None, _err('Yeh address nahi mila', 404, code='address_not_found')
    return addr, None


def _delivery_customer(customer, addr):
    """calculate_delivery_charges sirf `customer.address` se shehar dekhta hai; chune hue address ka shehar lagao."""
    if addr is None:
        return customer
    return SimpleNamespace(address=_address_text(addr))


def _payment_methods():
    methods, numbers = get_payment_options()
    out = []
    for value, label, desc in methods:
        row = {'value': value, 'label': _plain(label), 'description': desc}
        if value in numbers:
            row['number'] = numbers[value]
        out.append(row)
    return out


def _live_calc_cart(new_items, payload):
    """build_cart ki new_items mein se wo lines jo ab bhi live hain (web session cart jaisa dict)."""
    bad = {ln['product_id'] for ln in payload['items'] if ln.get('issue') == 'unavailable'}
    calc = {}
    for key, it in new_items.items():
        pid = _int(it.get('product_id'))
        if pid in bad:
            continue
        calc[key] = {'product_id': pid, 'name': it.get('name'), 'price': it.get('price'),
                     'quantity': min(_int(it.get('quantity'), 1), MAX_QTY), 'vendor_id': it.get('vendor_id') or 0}
    return calc


def _coupon_json(res, code):
    """CouponResult -> json. res None = coupon nahi lagaya."""
    if res is None:
        return {'code': '', 'ok': False, 'applied': False, 'error': '', 'title': '', 'saving': 0.0,
                'discount': 0.0, 'free_delivery': False}
    if not res.ok:
        return {'code': coupon_engine.normalize_code(code), 'ok': False, 'applied': False, 'error': res.message,
                'title': '', 'saving': 0.0, 'discount': 0.0, 'free_delivery': False}
    return {'code': res.coupon.code, 'ok': True, 'applied': True, 'error': '',
            'title': res.coupon.title or res.coupon.short_label, 'message': res.message,
            'saving': _f(res.total_saving), 'discount': _f(res.discount), 'free_delivery': bool(res.free_delivery)}


def _compute(profile, delivery_type, coupon_code, addr, cart_row=None):
    """Checkout ka poora hisaab. Kuch save nahi karta. dict lautata hai (view + place dono yahi use karte hain)."""
    customer = profile.customer
    cart_row = cart_row or _get_cart(customer)
    payload, new_items = build_cart(cart_row.items, customer)
    calc = _live_calc_cart(new_items, payload)

    dcust = _delivery_customer(customer, addr)
    data = calculate_cart_data(calc, customer=dcust, delivery_type='standard') if calc else None
    options = []
    selected = 'standard'
    if data:
        options = data['delivery_options']
        types = [o['type'] for o in options]
        selected = delivery_type if delivery_type in types else 'standard'
        if selected != 'standard':
            data = calculate_cart_data(calc, customer=dcust, delivery_type=selected)

    subtotal = _money(data['subtotal']) if data else ZERO
    delivery = _money(data['delivery_charges']) if data else ZERO
    res = None
    if data and coupon_code:
        res = coupon_engine.evaluate(coupon_code, customer, calc, subtotal, delivery)
    ok = bool(res and res.ok)
    discount = _money(res.discount) if ok else ZERO
    waived = _money(res.delivery_waived) if ok else ZERO
    total = max(ZERO, subtotal + delivery - (discount + waived))

    return {
        'payload': payload, 'new_items': new_items, 'calc': calc, 'data': data, 'options': options,
        'delivery_type': selected, 'subtotal': subtotal, 'delivery': delivery, 'coupon_res': res,
        'coupon_code': coupon_code, 'discount': discount, 'waived': waived, 'total': total,
        'delivery_fee_final': ZERO if (ok and res.free_delivery) else delivery,
    }


def _bill(c):
    return {
        'subtotal': _f(c['subtotal']), 'delivery_fee': _f(c['delivery']),
        'discount': _f(c['discount']), 'delivery_waived': _f(c['waived']),
        'total': _f(c['total']), 'currency': CURRENCY,
        'delivery_is_free': bool(c['calc']) and c['delivery_fee_final'] <= 0,
    }


def _delivery_json(c):
    data = c['data']
    time_text = ''
    if data and data.get('delivery_info'):
        time_text = data['delivery_info'].get('time_estimate') or ''
    return {
        'selected': c['delivery_type'],
        'time_text': time_text,
        'options': [{'type': o['type'], 'label': _plain(o['label']), 'charges': _f(o['charges']),
                     'time': o['time'], 'is_free': bool(o['is_free']),
                     'is_default': o['type'] == c['delivery_type']} for o in c['options']],
    }


def _can_place(profile, c, addr):
    """(ok, message): checkout ka button chalega ya nahi."""
    payload = c['payload']
    if not c['calc']:
        return False, 'Cart khali hai'
    if not payload['can_checkout']:
        return False, payload['checkout_message'] or 'Cart mein masla hai'
    res = c['coupon_res']
    if res is not None and not res.ok:
        return False, f'Coupon: {res.message}'
    if addr is None and c['delivery_type'] != 'pickup':
        return False, 'Pehle delivery address add karein'
    return True, ''


def _summary(profile, c, addr, addresses):
    ok, message = _can_place(profile, c, addr)
    verified = is_order_verified(profile)
    methods = _payment_methods()
    return {
        'cart': c['payload'],
        'can_place': ok,
        'message': message,
        'addresses': [_address_json(a) for a in addresses],
        'address': _address_json(addr),
        'delivery': _delivery_json(c),
        'payment': {'methods': methods, 'default': methods[0]['value'] if methods else 'cod'},
        'coupon': _coupon_json(c['coupon_res'], c['coupon_code']),
        'bill': _bill(c),
        'otp': {'required': bool(order_otp_required(profile)), 'verified': bool(verified)},
        'store': c['payload']['store'],
        'currency': CURRENCY,
    }


def _addresses(customer):
    return list(CustomerAddress.objects.filter(customer=customer).order_by('-is_default', '-created_at')[:20])


def _order_json(order):
    """Place hone ke baad / duplicate par wahi shakal."""
    prof = store_orders.get_store_profile(order.vendor_id) if order.vendor_id else None
    items = list(order.items.select_related('product'))
    subtotal = sum(((i.price or ZERO) * Decimal(str(i.qty or 0)) for i in items), ZERO) if items else ZERO
    total = store_orders.order_payable_total(order)
    eta = ''
    if prof:
        eta = f'{prof.delivery_time_min}-{prof.delivery_time_max} min'
    return {
        'id': order.pk, 'order_no': order.order_no, 'status': order.status,
        'subtotal': _f(subtotal), 'delivery_fee': _f(order.delivery_fee), 'discount': _f(order.discount_value),
        'total': _f(total), 'currency': CURRENCY, 'payment_method': order.payment_method or 'cod',
        'coupon_code': order.coupon_code or '', 'items_count': sum(int(i.qty) for i in items),
        'store': {'id': prof.pk, 'name': prof.business_name} if prof else None,
        'eta': eta, 'created_at': order.created_at.isoformat() if order.created_at else None,
    }


# ---------------------------------------------------------------- GET checkout/

@customer_api(['GET'])
def api_checkout(request, profile):
    customer = profile.customer
    addr, bad = _pick_address(customer, request.GET.get('address_id'))
    if bad:
        return bad
    dt = request.GET.get('delivery_type') or 'standard'
    if dt not in VALID_DELIVERY:
        dt = 'standard'
    code = coupon_engine.normalize_code(request.GET.get('coupon'))
    c = _compute(profile, dt, code, addr)
    return JsonResponse({'ok': True, 'checkout': _summary(profile, c, addr, _addresses(customer))})


# ---------------------------------------------------------------- POST coupon/apply/ , coupon/remove/

def _coupon_inputs(profile, d):
    customer = profile.customer
    addr, bad = _pick_address(customer, d.get('address_id'))
    if bad:
        return None, None, bad
    dt = _s(d, 'delivery_type', 20) or 'standard'
    if dt not in VALID_DELIVERY:
        dt = 'standard'
    return addr, dt, None


@customer_api(['POST'])
def api_coupon_apply(request, profile):
    d = _data(request)
    if _throttled(profile.user_id):
        return _err('Bohat zyada koshishein. Kuch minute baad dobara try karein.', 429, code='rate_limited')
    code = coupon_engine.normalize_code(_s(d, 'code', 60))
    if not code:
        return _err('Coupon code likhein', code='coupon_invalid')
    addr, dt, bad = _coupon_inputs(profile, d)
    if bad:
        return bad
    c = _compute(profile, dt, code, addr)
    if not c['calc']:
        return _err('Cart khali hai', 409, code='empty_cart')
    res = c['coupon_res']
    if res is None or not res.ok:
        return _err(res.message if res else 'Coupon nahi lag saka', code='coupon_invalid')
    return JsonResponse({'ok': True, 'message': res.message, 'coupon': _coupon_json(res, code),
                         'bill': _bill(c)})


@customer_api(['POST'])
def api_coupon_remove(request, profile):
    d = _data(request)
    addr, dt, bad = _coupon_inputs(profile, d)
    if bad:
        return bad
    c = _compute(profile, dt, '', addr)
    return JsonResponse({'ok': True, 'message': 'Coupon hata diya', 'coupon': _coupon_json(None, ''),
                         'bill': _bill(c)})


# ---------------------------------------------------------------- POST orders/place/

def _after_commit(order_id, customer_id, final_total, payment_method):
    """Order ban jaane ke baad ke kaam. Koi fail ho to bhi order theek rehta hai."""
    def run():
        try:
            order = (SaleOrder.objects.select_related('customer', 'vendor').filter(pk=order_id).first())
            if order is None:
                return
            customer = order.customer
            try:
                store_orders.notify_vendor_new_order(order)
            except Exception:
                logger.exception('customer api: vendor notify failed (order %s)', order.order_no)
            try:
                store_orders.notify_admins(
                    f'📱 New App Order - {customer.name}',
                    (f'Order #{order.order_no}\nAmount: Rs. {final_total:,.2f}\n'
                     f'Phone: {customer.contact_number}\nItems: {order.items.count()}'),
                    link=f'/orders/sale/{order.id}/', kind='sale', email=False)
            except Exception:
                logger.exception('customer api: admin notify failed (order %s)', order.order_no)
            try:
                if customer.email:
                    from ..utils.email_helper import send_customer_order_email
                    summary = [{'name': getattr(i.product, 'name', '?'), 'qty': i.qty, 'price': float(i.price),
                                'total': float(i.price * Decimal(str(i.qty or 0)))} for i in order.items.select_related('product')]
                    send_customer_order_email(
                        recipient_email=customer.email, order_no=order.order_no, customer_name=customer.name,
                        order_summary=summary, total_amount=float(final_total), payment_method=payment_method,
                        address=customer.address or 'N/A')
            except Exception:
                logger.exception('customer api: customer email failed (order %s)', order.order_no)
        except Exception:
            logger.exception('customer api: after-order hooks failed (order %s)', order_id)

    transaction.on_commit(run)


@customer_api(['POST'])
def api_place_order(request, profile):
    d = _data(request)
    customer = profile.customer

    key = _s(d, 'idempotency_key', 80)
    if not KEY_RE.match(key):
        return _err('Order ki key sahi nahi (8-64 haroof/ginti)', code='bad_key')

    dt = _s(d, 'delivery_type', 20) or 'standard'
    if dt not in VALID_DELIVERY:
        dt = 'standard'
    code = coupon_engine.normalize_code(_s(d, 'coupon', 60))

    methods = _payment_methods()
    allowed = [m['value'] for m in methods]
    payment = _s(d, 'payment_method', 20) or 'cod'
    if payment not in allowed:
        return _err('Yeh payment tareeqa abhi available nahi', code='bad_payment')

    expected = None
    if d.get('expected_total') not in (None, ''):
        try:
            expected = Decimal(str(d.get('expected_total'))).quantize(Decimal('0.01'))
        except Exception:
            return _err('expected_total sahi nahi', code='bad_total')

    try:
        with transaction.atomic():
            # 1) customer ki row lock: ek customer ke do order ek saath nahi chal sakte
            locked_profile = CustomerProfile.objects.select_for_update().get(pk=profile.pk)
            customer = locked_profile.customer

            # 2) wahi key dobara -> pehla order wapas (double tap / retry)
            prev = CustomerOrderKey.objects.select_related('order').filter(customer=customer, key=key).first()
            if prev is not None:
                if prev.order_id is None:
                    raise _Fail(_err('Yeh order ab nahi mil raha. Dobara order karein.', 409, code='key_used'))
                return JsonResponse({'ok': True, 'duplicate': True, 'message': 'Yeh order pehle hi ho chuka hai.',
                                     'order': _order_json(prev.order)})

            # 3) OTP (web wala rule)
            if not is_order_verified(locked_profile):
                raise _Fail(_err('Pehle OTP verify karein', 403, code='otp_required'))

            # 4) address
            addr, bad = _pick_address(customer, d.get('address_id'))
            if bad:
                raise _Fail(bad)
            if addr is None and dt != 'pickup':
                raise _Fail(_err('Pehle delivery address add karein', 400, code='no_address'))

            # 5) cart (row lock) + hisaab
            cart_row = _locked_cart(customer)
            c = _compute(locked_profile, dt, code, addr, cart_row=cart_row)
            if not c['calc']:
                raise _Fail(_err('Cart khali hai', 409, code='empty_cart'))
            payload = c['payload']
            if not payload['can_checkout']:
                raise _Fail(_err(payload['checkout_message'] or 'Cart mein masla hai', 409, code='cart_invalid',
                                 cart=payload))
            calc = c['calc']
            subtotal = c['subtotal']
            store_error = store_orders.validate_cart_for_order(calc, subtotal)
            if store_error:
                raise _Fail(_err(store_error, 409, code='cart_invalid', cart=payload))

            res = c['coupon_res']
            if code and (res is None or not res.ok):
                raise _Fail(_err(f"Coupon: {res.message if res else 'nahi lag saka'}", 409, code='coupon_invalid'))

            if expected is not None and abs(expected - c['total']) >= Decimal('0.01'):
                raise _Fail(_err('Qeemat badal gayi hai. Naya total dekh kar dobara order karein.', 409,
                                 code='price_changed', checkout=_summary(locked_profile, c, addr, _addresses(customer))))

            # 6) stock (web jaisa: warehouse ka stock) - rows lock
            warehouse = Warehouse.objects.first()
            if warehouse is None:
                raise _Fail(_err('Abhi order nahi ho sakta. Thori der baad try karein.', 503, code='no_warehouse'))
            pids = sorted({_int(it['product_id']) for it in calc.values()})
            stock_map = {inv.product_id: inv.stock for inv in
                         Inventory.objects.select_for_update().filter(product_id__in=pids, warehouse=warehouse)
                         .order_by('product_id')}
            for it in calc.values():
                have = stock_map.get(_int(it['product_id']), 0) or 0
                if have < it['quantity']:
                    raise _Fail(_err(f"{it['name']} ka stock kam hai (bacha: {int(have)}). Cart theek karein.", 409,
                                     code='out_of_stock', product_id=_int(it['product_id']), available=int(have)))

            # 7) web wali 30 second ki hifazat (alag key se bhi ek hi waqt ka double order na bane)
            recent = SaleOrder.objects.filter(customer=customer, status='pending',
                                              created_at__gte=now() - DUPLICATE_WINDOW).first()
            if recent is not None:
                raise _Fail(_err(f'Aap ka order #{recent.order_no} abhi abhi ho chuka hai.', 409,
                                 code='duplicate_recent', order=_order_json(recent)))

            # 8) order banao (web place_order jaisi fields)
            fields = store_orders.store_order_fields(calc, c['data'], payment)
            if res is not None and res.ok and res.free_delivery:
                fields['delivery_fee'] = ZERO
            paid_delivery = fields.get('delivery_fee', c['delivery'])
            eta = (c['data'].get('delivery_info') or {}).get('time_estimate') or ''
            note_addr = f"Address: {addr.full_name}, {addr.phone}, {_address_text(addr)}" if addr else 'Store pickup'
            order = SaleOrder.objects.create(
                **fields, customer=customer, warehouse=warehouse, order_date=now(), status='pending',
                notes=(f"📱 APP ORDER\nPayment: {payment}\nDelivery: {c['delivery_type']}\n"
                       f"Delivery Charge: Rs. {paid_delivery}\nTime: {eta}\n{note_addr}"
                       + (f"\nCoupon {res.coupon.code}: -Rs. {res.total_saving}" if res is not None and res.ok else '')),
                discount_value=res.discount if (res is not None and res.ok) else ZERO,
                advance_payment=paid_delivery,
                created_by=locked_profile.user,
                client_ip=get_client_ip(request) or None,
            )
            for it in calc.values():
                SaleOrderItem.objects.create(order=order, product_id=_int(it['product_id']),
                                             qty=it['quantity'], price=Decimal(str(it['price'])))

            # 9) coupon ka istemal (limit lock ke sath)
            coupon_discount = ZERO
            if res is not None and res.ok:
                applied, coupon_discount, paid_delivery = coupon_engine.apply_to_new_order(
                    res, order, customer, c['delivery'])
                if not applied:
                    order.advance_payment = paid_delivery
                    order.save(update_fields=['advance_payment'])
            final_total = subtotal - coupon_discount + paid_delivery

            # 10) delivery address customer.address / default (web update_delivery_address jaisa)
            if addr is not None:
                customer.address = _address_text(addr)
                customer.save(update_fields=['address'])
                if not addr.is_default:
                    addr.is_default = True
                    addr.save()

            # 11) key + cart saaf + customer ka order record
            try:
                with transaction.atomic():
                    CustomerOrderKey.objects.create(customer=customer, key=key, order=order)
            except IntegrityError:
                raise _Fail(_err('Yeh order pehle hi ho chuka hai.', 409, code='key_used'))
            cart_row.items = {}
            cart_row.save(update_fields=['items', 'updated_at'])
            locked_profile.record_successful_order()

            _after_commit(order.pk, customer.pk, final_total, payment)
            store_orders.email_new_order(order, request)
    except _Fail as f:
        return f.response

    order = SaleOrder.objects.get(pk=order.pk)
    return JsonResponse({'ok': True, 'duplicate': False, 'message': 'Aap ka order mil gaya!',
                         'order': _order_json(order)}, status=201)
