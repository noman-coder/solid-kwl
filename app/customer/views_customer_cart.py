"""
JSON API for the Customer Android app - Phase C7: Cart.

Endpoints (all under `api/customer/...`):
    GET  cart/           the logged-in customer's cart (with fresh prices / stock)
    GET  cart/count/     item count only (for the tab badge, very light)
    POST cart/add/       {product_id, quantity=1, area?, replace_cart?}
    POST cart/update/    {product_id, quantity}      (quantity 0 = remove)
    POST cart/remove/    {product_id}
    POST cart/clear/     empty the whole cart
    POST cart/ack/       "price changed" alert has been seen
    POST cart/merge/     {items: [{product_id, quantity}]}  add the guest's local cart to the server cart after login
    POST cart/preview/   {items: [...]}  guest cart (no login): returns prices / total / warnings, nothing is saved

No new logic was written; the web logic is reused:
    views_customer_portal : calculate_cart_data (subtotal / delivery / total / store rules), get_product_final_price
    store_orders          : cart_store_id (one store at a time), cart_store_rules (fee, min order, open/closed),
                            validate_cart_for_order (the message shown before checkout)
    offers                : overlay (offer price)
    views_customer_home   : _product_json (name, image, price, old price, store), _with_stock
    views_customer_products: _live_catalog (live products only)

Rules:
- The cart lives in a new table, CustomerCart (the web cart lives in the session; the app has no session).
  The format is the same as the web cart.
- A customer sees / changes only their own cart (profile.customer). Never someone else's cart.
- One store at a time (same as web). Adding items from another store returns 409 `cart_conflict`;
  `replace_cart=true` clears the old cart.
- Stock is checked on every add / update (when the quantity goes up). Same limit as web: max 1000 per item.
- If a price changes (batch / discount / offer), the cart is returned at the new price, and the item gets
  `price_changed` + `price_was` (until the customer calls `cart/ack/` or changes the quantity).
  The total is always at the new price.
- Closed / removed / rejected product: the line comes back with an `issue` (it is not added to the total), and the
  customer can remove it themselves.
  `can_checkout` is true only when there is no issue, the store is open and the minimum order is met
  (Phase C8 builds on this).
- Cart changes (add / update / remove / merge) run on the cart row with select_for_update + transaction.atomic
  (two phones / two taps must not undo each other's work).
- Migration 0066: only the new CustomerCart table (additive).
"""
from app.img_optimize import cdn_url
import logging
from decimal import Decimal

from django.db import transaction
from django.http import JsonResponse

from ..models import CustomerCart
from . import offers as vendor_offers
from . import store_orders
from .views_customer_api import _data, _err, customer_api, customer_api_optional
from .views_customer_home import _clean_area, _customer_location, _f, _product_json, _with_stock, resolve_area
from .views_customer_portal import calculate_cart_data, get_product_final_price
from .views_customer_products import _live_catalog
from .views_stores import CURRENCY, store_reaches

logger = logging.getLogger(__name__)

MAX_QTY = 1000            # same limit as web add_to_cart
MAX_LINES = 100           # max distinct items in one cart (protects against misuse)
ZERO = Decimal('0.00')
CENT = Decimal('0.01')

ISSUE_TEXT = {
    'unavailable': 'This product is no longer available. Please remove it.',
    'out_of_stock': 'This item is out of stock.',
    'store_closed': 'This store is currently closed.',
}


# ---------------------------------------------------------------- small helpers

def _money(v):
    try:
        return Decimal(str(v)).quantize(CENT)
    except Exception:
        return ZERO


def _int(v, default=None):
    """Real integers only (not bool / float string / empty). Returns default if invalid."""
    if isinstance(v, bool):
        return default
    try:
        if isinstance(v, float):
            return int(v) if v == int(v) else default
        return int(str(v).strip())
    except (TypeError, ValueError):
        return default


def _load_products(ids):
    """{product_id: Product} - live only (active + approved + store approved), with stock + offer."""
    ids = [i for i in ids if i]
    if not ids:
        return {}
    qs = _with_stock(_live_catalog().filter(pk__in=ids)).select_related(
        'category', 'brand', 'unit', 'vendor__portal_profile')
    products = [p for p in qs if getattr(p.vendor, 'portal_profile', None) is not None]
    vendor_offers.overlay(products)
    return {p.pk: p for p in products}


def _stock_of(p):
    return int(getattr(p, 'total_stock', 0) or 0)


def _is_open(p):
    vp = getattr(p.vendor, 'portal_profile', None)
    return bool(vp and vp.is_open_now)


def _item_for(p, qty):
    """One cart entry (session-style)."""
    return {
        'product_id': p.pk,
        'name': p.name,
        'price': float(get_product_final_price(p)),
        'quantity': qty,
        'image': cdn_url(p.image.url, 300) if p.image else None,
        'vendor_id': p.vendor_id or 0,
    }


def _get_cart(customer):
    cart, _created = CustomerCart.objects.get_or_create(customer=customer)
    return cart


def _clean_items(raw):
    """Dict of the cart saved on the server: only well-formed entries."""
    out = {}
    if not isinstance(raw, dict):
        return out
    for key, it in raw.items():
        if not isinstance(it, dict):
            continue
        pid = _int(it.get('product_id'))
        qty = _int(it.get('quantity'))
        if not pid or not qty or qty < 1:
            continue
        out[str(pid)] = it
    return out


# ---------------------------------------------------------------- cart response (fresh price / stock)

def build_cart(items, customer=None):
    """(payload, new_items). `items` is a web-session-style dict. Prices are recalculated (same as web).

    new_items: items with the fresh price / name / `price_was` applied (the caller may save them).
    Phase C8 checkout reuses this (payload['can_checkout'], payload['checkout_message']).
    """
    items = _clean_items(items)
    products = _load_products([_int(it.get('product_id')) for it in items.values()])

    new_items = {}
    lines = []
    calc_cart = {}
    count = 0
    price_changed = False
    has_issues = False

    for key, it in items.items():
        pid = _int(it.get('product_id'))
        qty = min(_int(it.get('quantity'), 1), MAX_QTY)
        p = products.get(pid)
        stored_price = _money(it.get('price') or 0)
        count += qty

        if p is None:
            # removed / inactive / rejected / store not approved: show it but do not add it to the total
            new_items[key] = dict(it)
            lines.append({
                'product_id': pid, 'name': it.get('name') or 'Product', 'image': it.get('image'), 'unit': '',
                'price': _f(stored_price), 'old_price': None, 'discount_percent': None, 'quantity': qty,
                'line_total': _f(stored_price * qty), 'stock': 0, 'max_qty': 0, 'store_id': None,
                'store_name': '', 'issue': 'unavailable', 'issue_message': ISSUE_TEXT['unavailable'],
                'price_changed': False, 'price_was': None,
            })
            has_issues = True
            continue

        vp = p.vendor.portal_profile
        card = _product_json(p, vp)
        final = _money(get_product_final_price(p))
        stock = _stock_of(p)

        ni = dict(it)
        ni.update({'name': p.name, 'price': float(final), 'image': cdn_url(p.image.url, 300) if p.image else None,
                   'vendor_id': p.vendor_id or 0})
        was = it.get('price_was')
        if abs(final - stored_price) >= CENT and stored_price > 0:
            ni['price_was'] = float(stored_price)       # price just changed: alert
            was = ni['price_was']
        new_items[key] = ni

        issue = ''
        issue_msg = ''
        if not _is_open(p):
            issue, issue_msg = 'store_closed', card.get('closed_message') or ISSUE_TEXT['store_closed']
        elif stock <= 0:
            issue, issue_msg = 'out_of_stock', ISSUE_TEXT['out_of_stock']
        elif qty > stock:
            issue, issue_msg = 'low_stock', f'Only {stock} left. Please reduce the quantity.'
        if issue:
            has_issues = True
        changed = bool(was)
        price_changed = price_changed or changed

        lines.append({
            'product_id': p.pk, 'name': p.name, 'image': card['image'], 'unit': card['unit'],
            'price': _f(final), 'old_price': card['old_price'], 'discount_percent': card['discount_percent'],
            'quantity': qty, 'line_total': _f(final * qty), 'stock': stock, 'max_qty': min(stock, MAX_QTY),
            'store_id': vp.pk, 'store_name': vp.business_name,
            'issue': issue, 'issue_message': issue_msg,
            'price_changed': changed, 'price_was': _f(was) if changed else None,
        })
        calc_cart[key] = {'product_id': p.pk, 'name': p.name, 'price': float(final), 'quantity': qty,
                          'vendor_id': p.vendor_id or 0}

    data = calculate_cart_data(calc_cart, customer=customer)
    subtotal = _money(data['subtotal'])
    delivery = _money(data['delivery_charges'])
    total = _money(data['total_amount'])
    rules = data.get('store')

    store = None
    min_order = ZERO
    min_ok = True
    short_by = ZERO
    if rules and rules.get('is_vendor_store'):
        prof = rules['profile']
        min_order = _money(rules['min_order'])
        min_ok = bool(rules['min_ok'])
        short_by = _money(rules['short_by'])
        store = {
            'id': prof.pk, 'name': prof.business_name, 'is_open': bool(rules['is_open']),
            'closed_message': rules['closed_message'], 'delivery_time': rules['time_text'],
            'delivery_fee': _f(rules['delivery_fee']),
        }

    free = data.get('free_delivery_progress')
    free_json = None
    if free:
        free_json = {'threshold': _f(free['threshold']), 'remaining': _f(free['remaining']),
                     'percent': max(0, min(100, int(free['percent']))), 'unlocked': bool(free['unlocked'])}

    message = ''
    if calc_cart:
        message = store_orders.validate_cart_for_order(calc_cart, subtotal) or ''
    notices = []
    issue_notice = 'Some items cannot be ordered right now. Please fix or remove them.'
    if price_changed:
        notices.append('The price of some items has changed. Please check the new total.')
    if has_issues:
        notices.append(issue_notice)
    can_checkout = bool(calc_cart) and not has_issues and not message
    if has_issues and not message:
        message = issue_notice

    payload = {
        'items': lines,
        'count': count,
        'lines': len(lines),
        'subtotal': _f(subtotal),
        'delivery_fee': _f(delivery),
        'delivery_is_free': bool(calc_cart) and delivery <= 0,
        'delivery_time': store['delivery_time'] if store else '',
        'total': _f(total),
        'store': store,
        'min_order': _f(min_order),
        'min_ok': min_ok,
        'short_by': _f(short_by),
        'free_delivery': free_json,
        'price_changed': price_changed,
        'has_issues': has_issues,
        'can_checkout': can_checkout,
        'checkout_message': message,
        'notices': notices,
        'currency': CURRENCY,
    }
    return payload, new_items


def _reply(payload, message='', status=200, **extra):
    out = {'ok': True, 'cart': payload}
    if message:
        out['message'] = message
    out.update(extra)
    return JsonResponse(out, status=status)


def _synced(customer):
    """Load the cart; if a price changed, save the new price (with a row lock) and return a fresh payload."""
    cart = _get_cart(customer)
    payload, new_items = build_cart(cart.items, customer)
    if new_items != _clean_items(cart.items):
        with transaction.atomic():
            cart = CustomerCart.objects.select_for_update().get(pk=cart.pk)
            payload, new_items = build_cart(cart.items, customer)
            cart.items = new_items
            cart.save(update_fields=['items', 'updated_at'])
    return payload


def _locked_cart(customer):
    """Call inside transaction.atomic: locks this customer's cart row."""
    cart = _get_cart(customer)
    return CustomerCart.objects.select_for_update().get(pk=cart.pk)


def _save(cart, items, customer):
    payload, new_items = build_cart(items, customer)
    cart.items = new_items
    cart.save(update_fields=['items', 'updated_at'])
    return payload


def _area_for(request, profile, body):
    """Area: use the body's 'area' if present (empty = all), otherwise the C4 resolve_area (default address)."""
    if isinstance(body, dict) and 'area' in body:
        return _clean_area(body.get('area'))
    if hasattr(body, 'get') and body.get('area') is not None:
        return _clean_area(body.get('area'))
    area, _src = resolve_area(request, profile)
    return area


def _read_qty_items(raw):
    """Body `items` list -> [(product_id, qty)] (duplicates summed, within limits). Returns None if malformed."""
    if not isinstance(raw, list) or len(raw) > MAX_LINES * 2:
        return None
    merged = {}
    for r in raw:
        if not isinstance(r, dict):
            continue
        pid = _int(r.get('product_id'))
        qty = _int(r.get('quantity', 1))
        if not pid or pid < 1 or qty is None or qty < 1:
            continue
        merged[pid] = min(merged.get(pid, 0) + qty, MAX_QTY)
    return list(merged.items())[:MAX_LINES]


# ---------------------------------------------------------------- GET cart/

@customer_api(['GET'])
def api_cart(request, profile):
    return _reply(_synced(profile.customer))


@customer_api(['GET'])
def api_cart_count(request, profile):
    cart = _get_cart(profile.customer)
    items = _clean_items(cart.items)
    count = sum(min(_int(it.get('quantity'), 0), MAX_QTY) for it in items.values())
    return JsonResponse({'ok': True, 'count': count, 'lines': len(items)})


# ---------------------------------------------------------------- POST cart/add/

@customer_api(['POST'])
def api_cart_add(request, profile):
    body = _data(request)
    pid = _int(body.get('product_id'))
    if not pid or pid < 1:
        return _err('Invalid product.', 400, code='bad_product')
    qty = _int(body.get('quantity', 1))             # defaults to 1 if not sent; invalid (abc, 1.5) is an error
    if qty is None or qty < 1:
        return _err('Quantity must be at least 1.', 400, code='bad_qty')
    if qty > MAX_QTY:
        return _err(f'Quantity is too high (maximum {MAX_QTY}).', 400, code='bad_qty')
    replace = str(body.get('replace_cart', '')).lower() in ('1', 'true', 'yes')

    product = _load_products([pid]).get(pid)
    if product is None:
        return _err('Product not found.', 404, code='not_found')
    vp = product.vendor.portal_profile
    if not vp.is_open_now:
        return _err(f'{vp.business_name} is currently closed. Please order later.', 409, code='store_closed')
    area = _area_for(request, profile, body)
    loc = _customer_location(request, profile)
    if not store_reaches(vp, area, loc):
        return _err(f'{vp.business_name} does not deliver to your location.', 409, code='not_served')
    stock = _stock_of(product)
    if stock <= 0:
        return _err('This product is not available right now (out of stock).', 409, code='out_of_stock')

    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        items = _clean_items(cart.items)

        new_store = product.vendor_id or 0
        current = store_orders.cart_store_id(items)
        if items and current is not None and current != new_store:
            if not replace:
                cur_name, new_name = store_orders.store_name(current), store_orders.store_name(new_store)
                return _err(f'Your cart has items from "{cur_name}". Clear it and add items from "{new_name}" '
                            f'instead?', 409, code='cart_conflict', current_store=cur_name, new_store=new_name)
            items = {}

        key = str(pid)
        existing = _int(items.get(key, {}).get('quantity'), 0) if key in items else 0
        new_qty = existing + qty
        if new_qty > stock:
            left = max(stock - existing, 0)
            msg = (f'Only {stock} units available.' if not existing else
                   f'Only {stock} units available ({existing} already in your cart).')
            return _err(msg, 409, code='stock', max_qty=stock, in_cart=existing, can_add_more=left)
        if key not in items and len(items) >= MAX_LINES:
            return _err('Your cart cannot hold more distinct items.', 400, code='cart_full')

        items[key] = _item_for(product, new_qty)
        payload = _save(cart, items, profile.customer)
    return _reply(payload, f'{product.name} added to cart.', added={'product_id': pid, 'quantity': qty})


# ---------------------------------------------------------------- POST cart/update/ , remove/ , clear/ , ack/

@customer_api(['POST'])
def api_cart_update(request, profile):
    body = _data(request)
    pid = _int(body.get('product_id'))
    qty = _int(body.get('quantity'))
    if not pid or pid < 1:
        return _err('Invalid product.', 400, code='bad_product')
    if qty is None or qty < 0:
        return _err('Invalid quantity.', 400, code='bad_qty')
    if qty > MAX_QTY:
        return _err(f'Quantity is too high (maximum {MAX_QTY}).', 400, code='bad_qty')

    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        items = _clean_items(cart.items)
        key = str(pid)
        if key not in items:
            return _err('This item is not in your cart.', 404, code='not_in_cart')
        if qty == 0:
            del items[key]
            return _reply(_save(cart, items, profile.customer))
        current = _int(items[key].get('quantity'), 0)
        product = _load_products([pid]).get(pid)
        if qty > current:               # stock is checked only when increasing (decreasing is always allowed)
            if product is None:
                return _err('This product is no longer available. Please remove it.', 409, code='unavailable')
            stock = _stock_of(product)
            if qty > stock:
                return _err(f'Only {stock} units available.', 409, code='stock', max_qty=stock, in_cart=current)
        if product is not None:
            items[key] = _item_for(product, qty)        # fresh price, price_was cleared
        else:
            items[key]['quantity'] = qty
            items[key].pop('price_was', None)
        return _reply(_save(cart, items, profile.customer))


@customer_api(['POST'])
def api_cart_remove(request, profile):
    body = _data(request)
    pid = _int(body.get('product_id'))
    if not pid or pid < 1:
        return _err('Invalid product.', 400, code='bad_product')
    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        items = _clean_items(cart.items)
        items.pop(str(pid), None)       # fine even if it is not there (no error on a repeated tap)
        return _reply(_save(cart, items, profile.customer))


@customer_api(['POST'])
def api_cart_clear(request, profile):
    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        return _reply(_save(cart, {}, profile.customer))


@customer_api(['POST'])
def api_cart_ack(request, profile):
    """The customer has seen the 'price changed' alert: clear price_was."""
    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        items = _clean_items(cart.items)
        for it in items.values():
            it.pop('price_was', None)
        return _reply(_save(cart, items, profile.customer))


# ---------------------------------------------------------------- POST cart/merge/

@customer_api(['POST'])
def api_cart_merge(request, profile):
    """Merge the guest's local cart into the server cart after login.

    - The store already in the server cart stays; guest items from another store are dropped (`skipped`).
    - If the same product is in both, the larger quantity wins (resending does not double it), capped at stock.
    - Out-of-stock / removed products are dropped (`skipped`).
    """
    body = _data(request)
    wanted = _read_qty_items(body.get('items'))
    if wanted is None:
        return _err('Invalid cart list.', 400, code='bad_items')

    products = _load_products([pid for pid, _q in wanted])
    skipped = []
    merged = 0
    with transaction.atomic():
        cart = _locked_cart(profile.customer)
        items = _clean_items(cart.items)
        store = store_orders.cart_store_id(items) if items else None
        for pid, qty in wanted:
            p = products.get(pid)
            if p is None:
                skipped.append({'product_id': pid, 'reason': 'unavailable'})
                continue
            stock = _stock_of(p)
            if stock <= 0:
                skipped.append({'product_id': pid, 'name': p.name, 'reason': 'out_of_stock'})
                continue
            vendor = p.vendor_id or 0
            if store is not None and store != vendor:
                skipped.append({'product_id': pid, 'name': p.name, 'reason': 'other_store'})
                continue
            key = str(pid)
            if key not in items and len(items) >= MAX_LINES:
                skipped.append({'product_id': pid, 'name': p.name, 'reason': 'cart_full'})
                continue
            have = _int(items.get(key, {}).get('quantity'), 0) if key in items else 0
            final_qty = min(max(have, qty), stock, MAX_QTY)
            items[key] = _item_for(p, final_qty)
            store = vendor
            merged += 1
        payload = _save(cart, items, profile.customer)

    msg = ''
    if skipped:
        msg = 'Some items could not be added to your cart (out of stock or from another store).'
    return _reply(payload, msg, merged=merged, skipped=skipped)


# ---------------------------------------------------------------- POST cart/preview/ (guests too)

@customer_api_optional(['POST'])
def api_cart_preview(request, profile):
    """Shows the guest's local cart: prices, total, warnings. Nothing is saved."""
    body = _data(request)
    wanted = _read_qty_items(body.get('items'))
    if wanted is None:
        return _err('Invalid cart list.', 400, code='bad_items')

    products = _load_products([pid for pid, _q in wanted])
    items = {}
    for pid, qty in wanted:
        p = products.get(pid)
        if p is None:
            items[str(pid)] = {'product_id': pid, 'name': 'Product', 'price': 0, 'quantity': qty, 'image': None,
                               'vendor_id': 0}
        else:
            items[str(pid)] = _item_for(p, qty)
    payload, _new = build_cart(items, profile.customer if profile is not None else None)
    return _reply(payload)
