"""
JSON API for the Customer Android app - Phase C8-A: Checkout, coupon, place order.

Endpoints (all under `api/customer/...`, login required):
    GET  checkout/?delivery_type=&coupon=&address_id=
                         addresses, delivery options, payment options, coupon, bill, OTP status
    POST coupon/apply/   {code, delivery_type?, address_id?}   validate a coupon (throttle: 10 attempts / 10 minutes)
    POST coupon/remove/  {delivery_type?, address_id?}          return the bill without the coupon
    POST orders/place/   {idempotency_key, address_id, delivery_type, payment_method, coupon?, expected_total?}

No new logic was written; the web logic is reused:
    views_customer_cart   : build_cart (price / stock / store rules / can_checkout), CustomerCart
    views_customer_portal : calculate_cart_data (subtotal / delivery / store rules), calculate_delivery_charges
    store_orders          : validate_cart_for_order, store_order_fields, notify_vendor_new_order, email_new_order,
                            notify_admins, order_payable_total
    coupons               : evaluate (rules), apply_to_new_order (redeem, with limit lock)
    payment_options       : get_payment_options (COD + JazzCash / EasyPaisa when a number is set)
    views_customer_api    : is_order_verified (the web OTP rule: trusted customers are exempt)

The only differences (the app has no session):
- Instead of a session, the coupon is sent with each request as a `coupon` code (nothing is saved on the server).
- Protection against double orders: `idempotency_key` (CustomerOrderKey, migration 0068). If the same key comes
  again, no new order is created and the first order is returned (`duplicate: true`).
- Delivery address: the address the customer picked (`address_id`, their own only). As on web, the order has no
  separate address column; vendor / rider read `customer.address`. So the picked address becomes customer.address and
  the default address (like web `update_delivery_address`), and it is also written to the order notes.

Rules:
- Everything is scoped to profile.customer only (cart, address, key). Someone else's address -> 404.
- Money / stock / order: transaction.atomic; the customer's profile row + cart row + Inventory rows use select_for_update.
  This lock ensures that two phones / two taps at once create only one order.
- Send `expected_total` and the order is not created if the price changed (409 `price_changed` + the new bill).
- Responses carry `Cache-Control: no-store`. Post-order work (vendor notification, email, admin alert) runs in
  on_commit inside try/except: if any of it fails, the order is never blocked.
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
from .play_integrity import integrity_required
from .views_customer_api import _data, _err, _s, customer_api, is_order_verified, order_otp_required
from .views_customer_cart import MAX_QTY, ZERO, _get_cart, _int, _locked_cart, _money, build_cart
from .views_customer_home import _f
from .views_customer_portal import calculate_cart_data, get_client_ip
from .views_stores import CURRENCY

logger = logging.getLogger(__name__)

KEY_RE = re.compile(r'^[A-Za-z0-9_-]{8,64}$')
DUPLICATE_WINDOW = timedelta(seconds=30)      # same as web place_order
VALID_DELIVERY = ('standard', 'express', 'pickup')


class _Fail(Exception):
    """Roll back the transaction and return this response."""

    def __init__(self, response):
        super().__init__('checkout failed')
        self.response = response


# ---------------------------------------------------------------- small helpers

def _plain(label):
    """'🚚 Standard Delivery' -> 'Standard Delivery' (strip leading emoji / symbols)."""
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
    """Text in the customer.address format: 'line 1, city[, postal]'."""
    text = f'{a.address_line_1}, {a.city}'
    return text + (f', {a.postal_code}' if a.postal_code else '')


def _pick_address(customer, raw_id):
    """(address, error_response). If raw_id is empty, the default (or first) address. Someone else's / invalid id -> 404."""
    if raw_id in (None, ''):
        addr = (CustomerAddress.objects.filter(customer=customer, is_default=True).first()
                or CustomerAddress.objects.filter(customer=customer).first())
        return addr, None
    pk = _int(raw_id)
    addr = CustomerAddress.objects.filter(pk=pk, customer=customer).first() if pk else None
    if addr is None:
        return None, _err('Address not found', 404, code='address_not_found')
    return addr, None


def _delivery_customer(customer, addr):
    """calculate_delivery_charges reads the city only from `customer.address`; use the picked address's city."""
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
    """The lines from build_cart's new_items that are still live (web-session-cart-style dict)."""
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
    """CouponResult -> json. res None = no coupon applied."""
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
    """The full checkout calculation. Saves nothing. Returns a dict (used by both the view and place)."""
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
    """(ok, message): whether the checkout button will work."""
    payload = c['payload']
    if not c['calc']:
        return False, 'Your cart is empty'
    if not payload['can_checkout']:
        return False, payload['checkout_message'] or 'There is a problem with your cart'
    res = c['coupon_res']
    if res is not None and not res.ok:
        return False, f'Coupon: {res.message}'
    if addr is None and c['delivery_type'] != 'pickup':
        return False, 'Please add a delivery address first'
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
    """The same shape after placing / on a duplicate."""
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
        return _err('Too many attempts. Please try again in a few minutes.', 429, code='rate_limited')
    code = coupon_engine.normalize_code(_s(d, 'code', 60))
    if not code:
        return _err('Enter a coupon code', code='coupon_invalid')
    addr, dt, bad = _coupon_inputs(profile, d)
    if bad:
        return bad
    c = _compute(profile, dt, code, addr)
    if not c['calc']:
        return _err('Your cart is empty', 409, code='empty_cart')
    res = c['coupon_res']
    if res is None or not res.ok:
        return _err(res.message if res else 'Coupon could not be applied', code='coupon_invalid')
    return JsonResponse({'ok': True, 'message': res.message, 'coupon': _coupon_json(res, code),
                         'bill': _bill(c)})


@customer_api(['POST'])
def api_coupon_remove(request, profile):
    d = _data(request)
    addr, dt, bad = _coupon_inputs(profile, d)
    if bad:
        return bad
    c = _compute(profile, dt, '', addr)
    return JsonResponse({'ok': True, 'message': 'Coupon removed', 'coupon': _coupon_json(None, ''),
                         'bill': _bill(c)})


# ---------------------------------------------------------------- POST orders/place/

def _after_commit(order_id, customer_id, final_total, payment_method):
    """Work after the order is created. If any step fails, the order stays intact."""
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


@integrity_required
@customer_api(['POST'])
def api_place_order(request, profile):
    d = _data(request)
    customer = profile.customer

    key = _s(d, 'idempotency_key', 80)
    if not KEY_RE.match(key):
        return _err('Invalid order key (8-64 letters/digits)', code='bad_key')

    dt = _s(d, 'delivery_type', 20) or 'standard'
    if dt not in VALID_DELIVERY:
        dt = 'standard'
    code = coupon_engine.normalize_code(_s(d, 'coupon', 60))

    methods = _payment_methods()
    allowed = [m['value'] for m in methods]
    payment = _s(d, 'payment_method', 20) or 'cod'
    if payment not in allowed:
        return _err('This payment method is not available right now', code='bad_payment')

    expected = None
    if d.get('expected_total') not in (None, ''):
        try:
            expected = Decimal(str(d.get('expected_total'))).quantize(Decimal('0.01'))
        except Exception:
            return _err('Invalid expected_total', code='bad_total')

    try:
        with transaction.atomic():
            # 1) lock the customer's row: one customer cannot run two orders at once
            locked_profile = CustomerProfile.objects.select_for_update().get(pk=profile.pk)
            customer = locked_profile.customer

            # 2) same key again -> return the first order (double tap / retry)
            prev = CustomerOrderKey.objects.select_related('order').filter(customer=customer, key=key).first()
            if prev is not None:
                if prev.order_id is None:
                    raise _Fail(_err('This order could not be found. Please place the order again.', 409, code='key_used'))
                return JsonResponse({'ok': True, 'duplicate': True, 'message': 'This order has already been placed.',
                                     'order': _order_json(prev.order)})

            # 3) OTP (the web rule)
            if not is_order_verified(locked_profile):
                raise _Fail(_err('Please verify your OTP first', 403, code='otp_required'))

            # 4) address
            addr, bad = _pick_address(customer, d.get('address_id'))
            if bad:
                raise _Fail(bad)
            if addr is None and dt != 'pickup':
                raise _Fail(_err('Please add a delivery address first', 400, code='no_address'))

            # 5) cart (row lock) + calculation
            cart_row = _locked_cart(customer)
            c = _compute(locked_profile, dt, code, addr, cart_row=cart_row)
            if not c['calc']:
                raise _Fail(_err('Your cart is empty', 409, code='empty_cart'))
            payload = c['payload']
            if not payload['can_checkout']:
                raise _Fail(_err(payload['checkout_message'] or 'There is a problem with your cart', 409, code='cart_invalid',
                                 cart=payload))
            calc = c['calc']
            subtotal = c['subtotal']
            store_error = store_orders.validate_cart_for_order(calc, subtotal)
            if store_error:
                raise _Fail(_err(store_error, 409, code='cart_invalid', cart=payload))

            res = c['coupon_res']
            if code and (res is None or not res.ok):
                raise _Fail(_err(f"Coupon: {res.message if res else 'could not be applied'}", 409, code='coupon_invalid'))

            if expected is not None and abs(expected - c['total']) >= Decimal('0.01'):
                raise _Fail(_err('The price has changed. Please review the new total and order again.', 409,
                                 code='price_changed', checkout=_summary(locked_profile, c, addr, _addresses(customer))))

            # 6) stock (same as web: warehouse stock) - lock the rows
            warehouse = Warehouse.objects.first()
            if warehouse is None:
                raise _Fail(_err('Orders cannot be placed right now. Please try again shortly.', 503, code='no_warehouse'))
            pids = sorted({_int(it['product_id']) for it in calc.values()})
            stock_map = {inv.product_id: inv.stock for inv in
                         Inventory.objects.select_for_update().filter(product_id__in=pids, warehouse=warehouse)
                         .order_by('product_id')}
            for it in calc.values():
                have = stock_map.get(_int(it['product_id']), 0) or 0
                if have < it['quantity']:
                    raise _Fail(_err(f"Not enough stock for {it['name']} (left: {int(have)}). Please update your cart.", 409,
                                     code='out_of_stock', product_id=_int(it['product_id']), available=int(have)))

            # 7) the web's 30-second protection (no double order at the same time, even with a different key)
            recent = SaleOrder.objects.filter(customer=customer, status='pending',
                                              created_at__gte=now() - DUPLICATE_WINDOW).first()
            if recent is not None:
                raise _Fail(_err(f'Your order #{recent.order_no} was just placed.', 409,
                                 code='duplicate_recent', order=_order_json(recent)))

            # 8) create the order (same fields as web place_order)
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

            # 9) redeem the coupon (with limit lock)
            coupon_discount = ZERO
            if res is not None and res.ok:
                applied, coupon_discount, paid_delivery = coupon_engine.apply_to_new_order(
                    res, order, customer, c['delivery'])
                if not applied:
                    order.advance_payment = paid_delivery
                    order.save(update_fields=['advance_payment'])
            final_total = subtotal - coupon_discount + paid_delivery

            # 10) delivery address -> customer.address / default (like web update_delivery_address)
            if addr is not None:
                customer.address = _address_text(addr)
                customer.save(update_fields=['address'])
                if not addr.is_default:
                    addr.is_default = True
                    addr.save()

            # 11) key + clear cart + customer's order record
            try:
                with transaction.atomic():
                    CustomerOrderKey.objects.create(customer=customer, key=key, order=order)
            except IntegrityError:
                raise _Fail(_err('This order has already been placed.', 409, code='key_used'))
            cart_row.items = {}
            cart_row.save(update_fields=['items', 'updated_at'])
            locked_profile.record_successful_order()

            _after_commit(order.pk, customer.pk, final_total, payment)
            store_orders.email_new_order(order, request)
    except _Fail as f:
        return f.response

    order = SaleOrder.objects.get(pk=order.pk)
    return JsonResponse({'ok': True, 'duplicate': False, 'message': 'Your order has been received!',
                         'order': _order_json(order)}, status=201)
