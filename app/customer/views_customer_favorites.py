"""
Customer Android app ki JSON API - Phase C12: Wishlist (pasandida products) + Favorite stores.

Endpoints (sab `api/customer/...`, login zaroori; guest ko 401 `code=auth`, app login ka prompt dikhati hai):
    GET  wishlist/            ?ids_only=1      pasandida products ki list (ya sirf ids: dil bharne ke liye)
    POST wishlist/            {product_id, saved?}    dil dabao: saved na ho to toggle; true/false se seedha set (dobara bhejna safe)
    GET  favorites/stores/    ?ids_only=1&lat=&lng=   pasandida stores ki list (ya sirf ids)
    POST favorites/stores/    {store_id, saved?}      store ka dil: wahi usool

Logic naya nahi likha, web ka hi reuse hai:
    ShopWishlist / FavoriteStore       : wahi tables (migration 0055 / 0056), web ke wishlist se sync
    views_customer_tools.MAX_WISHLIST  : 200 (web jitni hadd)
    views_extras.MAX_FAVORITE_STORES   : 100 (web jitni hadd)
    views_customer_products._card      : product card (qeemat + offer, stock, `can_add`)
    views_customer_stores._card_json   : store card (rating, fee, status, tags)

Rules:
- Sirf apna data: har query `customer=profile.customer`. Doosre customer ki wishlist / favorites kabhi nahi dikhti.
- List mein sirf "live" cheezen: inactive / rejected product ya approved na rehne wala store list mein nahi aata
  (magar customer ka record rehta hai; wapas live ho to dobara dikhta hai). Dil khali karna (saved=false) hamesha chalta hai.
- Naya dil sirf live product / approved store par. Hadd poori ho to saaf paigham (`code=limit`).
- Check-aur-likhna `transaction.atomic` + customer row `select_for_update` mein, taake do saath taps par hadd na tootay
  aur duplicate row na bane (table par unique_together bhi hai).
- Khatam stock: `in_stock=false`, `can_add=false` (app mein badge). Band store: `store_open=false`.
- Privacy: store ki coordinates kabhi wapas nahi aati, sirf "2.3 km".
- Koi migration nahi (maujooda tables).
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


# ---------------------------------------------------------------- chhote helpers

def _flag(request, key):
    return request.GET.get(key) == '1'


def _int(v):
    """Body ki value int mein (bool / ghalat / float-string par None)."""
    if isinstance(v, bool):
        return None
    try:
        return int(str(v).strip())
    except (TypeError, ValueError):
        return None


def _saved_param(body):
    """Body ka `saved`: None (toggle) / True / False. Samajh na aaye to None."""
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
    """Customer ki row lock (isi customer ke do saath taps line se chalein). Transaction ke andar hi bulayen."""
    return Customer.objects.select_for_update().get(pk=profile.customer_id)


def _live_wishlist_rows(customer):
    """(rows, products_by_id): sirf wo rows jin ka product abhi live ho, naye pehle."""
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
    """GET: pasandida products. POST: dil dabao (toggle ya saved=true/false)."""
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
            'hidden_count': max(hidden, 0),     # ab live nahi (band / hata diye gaye) - dikhaye nahi jate
            'limit': MAX_WISHLIST,
        })

    body = _data(request)
    pid = _int(body.get('product_id'))
    if not pid or pid < 1:
        return _err('Product theek nahi.', 400, code='bad_product')
    want = _saved_param(body)

    with transaction.atomic():
        _lock_customer(profile)
        existing = ShopWishlist.objects.filter(customer=customer, product_id=pid)
        has = existing.exists()
        target = (not has) if want is None else want
        if target and not has:
            product = _live_catalog().filter(pk=pid).first()
            if product is None:
                return _err('Yeh product nahi mila.', 404, code='not_found')
            if ShopWishlist.objects.filter(customer=customer).count() >= MAX_WISHLIST:
                return _err(f'Pasandida mein {MAX_WISHLIST} se zyada products nahi ho sakte.', 409, code='limit')
            try:
                with transaction.atomic():
                    ShopWishlist.objects.create(customer=customer, product=product)
            except IntegrityError:
                pass                                        # kisi aur ne abhi bana diya: wahi natija
        elif not target and has:
            existing.delete()
        count = ShopWishlist.objects.filter(customer=customer).count()
    return JsonResponse({
        'ok': True,
        'product_id': pid,
        'saved': bool(target),
        'count': count,
        'message': 'Pasandida mein shamil.' if target else 'Pasandida se hata diya.',
    })


# ---------------------------------------------------------------- favorite stores

def _live_favorite_rows(customer):
    return list(FavoriteStore.objects.filter(customer=customer, store__is_approved=True)
                .select_related('store', 'store__vendor', 'store__store_category')
                .order_by('-created_at', '-id')[:MAX_FAVORITE_STORES])


@customer_api(['GET', 'POST'])
def api_favorite_stores(request, profile):
    """GET: pasandida stores. POST: store ka dil (toggle ya saved=true/false)."""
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
        return _err('Store theek nahi.', 400, code='bad_store')
    want = _saved_param(body)

    with transaction.atomic():
        _lock_customer(profile)
        existing = FavoriteStore.objects.filter(customer=customer, store_id=sid)
        has = existing.exists()
        target = (not has) if want is None else want
        if target and not has:
            store = VendorProfile.objects.filter(pk=sid, is_approved=True).first()
            if store is None:
                return _err('Yeh store nahi mila.', 404, code='not_found')
            if FavoriteStore.objects.filter(customer=customer).count() >= MAX_FAVORITE_STORES:
                return _err(f'{MAX_FAVORITE_STORES} se zyada pasandida stores nahi ho sakte.', 409, code='limit')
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
        'message': 'Pasandida stores mein shamil.' if target else 'Pasandida stores se hata diya.',
    })
