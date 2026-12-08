"""
JSON API for the Customer Android app - Phase C12: Wishlist (favorite products) + Favorite stores.

Endpoints (all under `api/customer/...`, login required; guests get 401 `code=auth` and the app shows the login prompt):
    GET  wishlist/            ?ids_only=1      list of favorite products (or ids only: to fill the hearts)
    POST wishlist/            {product_id, saved?}    tap the heart: toggles if `saved` is missing; true/false sets it directly (safe to resend)
    GET  favorites/stores/    ?ids_only=1&lat=&lng=   list of favorite stores (or ids only)
    POST favorites/stores/    {store_id, saved?}      store heart: same principle

No new logic was written; the web logic is reused:
    ShopWishlist / FavoriteStore       : the same tables (migration 0055 / 0056), synced with the web wishlist
    views_customer_tools.MAX_WISHLIST  : 200 (same limit as web)
    views_extras.MAX_FAVORITE_STORES   : 100 (same limit as web)
    views_customer_products._card      : product card (price + offer, stock, `can_add`)
    views_customer_stores._card_json   : store card (rating, fee, status, tags)

Rules:
- Own data only: every query uses `customer=profile.customer`. Another customer's wishlist / favorites are never shown.
- Lists show only "live" things: an inactive / rejected product or a store that is no longer approved is not listed
  (but the customer's record is kept; it shows again once it is live). Removing a heart (saved=false) always works.
- A new heart is allowed only on a live product / approved store. When the limit is reached, a clear message (`code=limit`).
- Check-and-write runs inside `transaction.atomic` + `select_for_update` on the customer row, so two simultaneous taps
  cannot break the limit or create a duplicate row (the table also has unique_together).
- Out-of-stock: `in_stock=false`, `can_add=false` (badge in the app). Closed store: `store_open=false`.
- Privacy: a store's coordinates are never returned, only e.g. "2.3 km".
- No migration (existing tables).
"""
import logging

from django.db import IntegrityError, transaction
from django.http import JsonResponse

from ..models import Customer, FavoriteStore, ShopWishlist, VendorProfile
from . import offers as vendor_offers
from .geo import attach_distances
from .views_customer_api import _data, _err, customer_api
from .views_customer_home import _customer_location, _iso, _with_stock
from .views_customer_products import _card, _live_catalog
from .views_customer_stores import _card_extras, _card_json, _prepare
from .views_customer_tools import MAX_WISHLIST
from .views_extras import MAX_FAVORITE_STORES

logger = logging.getLogger(__name__)


# ---------------------------------------------------------------- small helpers

def _flag(request, key):
    return request.GET.get(key) == '1'


def _int(v):
    """Body value as an int (None for bool / invalid / float-string)."""
    if isinstance(v, bool):
        return None
    try:
        return int(str(v).strip())
    except (TypeError, ValueError):
        return None


def _saved_param(body):
    """The body's `saved`: None (toggle) / True / False. None if it cannot be understood."""
    if 'saved' not in body:
        return None
    v = body.get('saved')
    if isinstance(v, bool):
        return v
    text = str(v).strip().lower()
    if text in ('1', 'true', 'yes'):
        return True
    if text in ('0', 'false', 'no'):
        return False
    return None


def _lock_customer(profile):
    """Lock the customer row (so this customer's simultaneous taps run one after another). Call only inside a transaction."""
    return Customer.objects.select_for_update().get(pk=profile.customer_id)


def _live_wishlist_rows(customer):
    """(rows, products_by_id): only the rows whose product is live now, newest first."""
    rows = list(ShopWishlist.objects.filter(customer=customer).order_by('-created_at', '-id')[:MAX_WISHLIST])
    ids = [r.product_id for r in rows]
    if not ids:
        return [], {}
    products = list(_with_stock(_live_catalog().filter(pk__in=ids))
                    .select_related('category', 'brand', 'unit', 'vendor__portal_profile'))
    vendor_offers.overlay(products)
    by_id = {p.pk: p for p in products}
    return [r for r in rows if r.product_id in by_id], by_id


# ---------------------------------------------------------------- wishlist

def _item_json(row, product):
    j = _card(product)
    j['max_qty'] = j['stock'] if j['stock'] > 0 else 0
    j['saved_at'] = _iso(row.created_at)
    return j


@customer_api(['GET', 'POST'])
def api_wishlist(request, profile):
    """GET: favorite products. POST: tap the heart (toggle or saved=true/false)."""
    customer = profile.customer
    if request.method == 'GET':
        rows, by_id = _live_wishlist_rows(customer)
        ids = [r.product_id for r in rows]
        if _flag(request, 'ids_only'):
            return JsonResponse({'ok': True, 'ids': ids, 'count': len(ids)})
        hidden = ShopWishlist.objects.filter(customer=customer).count() - len(rows)
        return JsonResponse({
            'ok': True,
            'items': [_item_json(r, by_id[r.product_id]) for r in rows],
            'ids': ids,
            'count': len(rows),
            'hidden_count': max(hidden, 0),     # no longer live (closed / removed) - not shown
            'limit': MAX_WISHLIST,
        })

    body = _data(request)
    pid = _int(body.get('product_id'))
    if not pid or pid < 1:
        return _err('Invalid product.', 400, code='bad_product')
    want = _saved_param(body)

    with transaction.atomic():
        _lock_customer(profile)
        existing = ShopWishlist.objects.filter(customer=customer, product_id=pid)
        has = existing.exists()
        target = (not has) if want is None else want
        if target and not has:
            product = _live_catalog().filter(pk=pid).first()
            if product is None:
                return _err('Product not found.', 404, code='not_found')
            if ShopWishlist.objects.filter(customer=customer).count() >= MAX_WISHLIST:
                return _err(f'Your favorites cannot hold more than {MAX_WISHLIST} products.', 409, code='limit')
            try:
                with transaction.atomic():
                    ShopWishlist.objects.create(customer=customer, product=product)
            except IntegrityError:
                pass                                        # someone else just created it: same outcome
        elif not target and has:
            existing.delete()
        count = ShopWishlist.objects.filter(customer=customer).count()
    return JsonResponse({
        'ok': True,
        'product_id': pid,
        'saved': bool(target),
        'count': count,
        'message': 'Added to favorites.' if target else 'Removed from favorites.',
    })


# ---------------------------------------------------------------- favorite stores

def _live_favorite_rows(customer):
    return list(FavoriteStore.objects.filter(customer=customer, store__is_approved=True)
                .select_related('store', 'store__vendor', 'store__store_category')
                .order_by('-created_at', '-id')[:MAX_FAVORITE_STORES])


@customer_api(['GET', 'POST'])
def api_favorite_stores(request, profile):
    """GET: favorite stores. POST: store heart (toggle or saved=true/false)."""
    customer = profile.customer
    if request.method == 'GET':
        rows = _live_favorite_rows(customer)
        ids = [r.store_id for r in rows]
        if _flag(request, 'ids_only'):
            return JsonResponse({'ok': True, 'ids': ids, 'count': len(ids)})
        stores = _prepare([r.store for r in rows])
        attach_distances(stores, _customer_location(request, profile))
        counts, tags = _card_extras(stores)
        out = []
        for st, row in zip(stores, rows):
            j = _card_json(st, counts, tags)
            j['saved_at'] = _iso(row.created_at)
            out.append(j)
        return JsonResponse({'ok': True, 'stores': out, 'ids': ids, 'count': len(out), 'limit': MAX_FAVORITE_STORES})

    body = _data(request)
    sid = _int(body.get('store_id'))
    if not sid or sid < 1:
        return _err('Invalid store.', 400, code='bad_store')
    want = _saved_param(body)

    with transaction.atomic():
        _lock_customer(profile)
        existing = FavoriteStore.objects.filter(customer=customer, store_id=sid)
        has = existing.exists()
        target = (not has) if want is None else want
        if target and not has:
            store = VendorProfile.objects.filter(pk=sid, is_approved=True).first()
            if store is None:
                return _err('Store not found.', 404, code='not_found')
            if FavoriteStore.objects.filter(customer=customer).count() >= MAX_FAVORITE_STORES:
                return _err(f'You cannot have more than {MAX_FAVORITE_STORES} favorite stores.', 409, code='limit')
            try:
                with transaction.atomic():
                    FavoriteStore.objects.create(customer=customer, store=store)
            except IntegrityError:
                pass
        elif not target and has:
            existing.delete()
        count = FavoriteStore.objects.filter(customer=customer).count()
    return JsonResponse({
        'ok': True,
        'store_id': sid,
        'saved': bool(target),
        'count': count,
        'message': 'Added to favorite stores.' if target else 'Removed from favorite stores.',
    })
