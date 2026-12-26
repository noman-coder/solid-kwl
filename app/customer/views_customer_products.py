"""
Customer Android app JSON API - Phase C6: Products (search, list, detail, suggest).

Endpoints (all under `api/customer/...`, guests can see them too):
    GET products/        ?q=&category=&master=&store=&sort=&price_min=&price_max=&in_stock=1&area=&page=
    GET products/<id>/   full product page (images, price + offer, stock, store, related products)
    GET search/suggest/  ?q=   lightweight suggestions while typing (products / stores / categories)

No new logic was written; this reuses the web code:
    views_customer_portal : find_typo_correction (misspellings), get_product_final_price, _alias_product_ids
    offers                : overlay (offer % in memory), active_offer_map
    views_customer_home   : resolve_area, _product_json (price + old price), _with_stock, _live_stores_qs
    views_customer_stores : _store_product_json (can_add, stock), _card_json helpers
    views_stores          : store_serves_area, _live_products
    views_reviews         : store_rating_map
    RecentlyViewed        : record for a logged-in customer (like the web track_view, max 20)

Rules:
- Only a product that is `is_active` + `approval_status='approved'` + has a vendor whose store is approved.
  An inactive / rejected / pending product never appears (not in the list, and 404 in detail).
- If an area is chosen, only products of stores that deliver to that area (list). In detail, a product outside the area
  still opens but with `serves_area=false` + `can_add=false` + a message.
- Out of stock: `in_stock=false`, `can_add=false`. Closed store: `store_open=false`, `can_add=false`.
- Misspelling: if nothing is found, find_typo_correction runs; if the corrected word finds products, `did_you_mean` + `typo_corrected` are set.
- Same price as on the web: batch price, product discount and offer (two discounts are not added, the larger one wins).
- Privacy: store coordinates are never returned. The real stock quantity is shown only when low (low_stock).
- No migration.
"""
from app.img_optimize import cdn_url
import logging
from decimal import Decimal

from django.core.cache import cache
from django.db.models import Case, Count, IntegerField, OuterRef, Q, Subquery, Sum, Value, When
from django.db.models.functions import Coalesce
from django.http import JsonResponse

from ..models import Category, Product, RecentlyViewed, VendorProfile
from . import offers as vendor_offers
from .thumbs import thumb_url
from .views_customer_api import _err, customer_api_optional
from .views_customer_home import (STATUS_TEXT, _closed_message, _customer_location, _f, _iso, _live_stores_qs,
                                  _product_json, _with_stock, resolve_area)
from .views_customer_portal import _alias_product_ids, find_typo_correction, get_product_final_price
from .views_customer_stores import _int_param, _page_number
from .views_reviews import store_rating_map
from .views_stores import CURRENCY, store_reaches

logger = logging.getLogger(__name__)

PAGE_SIZE = 24                  # one page of products (same as web)
PRICE_POOL = 600                # when filtering / sorting by price, this many products are checked in Python (exact final price)
RELATED_LIMIT = 8
SUGGEST_PRODUCTS = 6
SUGGEST_STORES = 3
SUGGEST_CATEGORIES = 3
MIN_SUGGEST_CHARS = 2
RECENT_KEEP = 20                # RecentlyViewed: same as web
SEARCH_LOG_SECONDS = 30         # the same term is not logged again before this

SORTS = {
    'relevance': 'Best match',
    'newest': 'Newest first',
    'popular': 'Most viewed',
    'price_low': 'Price: low to high',
    'price_high': 'Price: high to low',
    'name': 'Name (A-Z)',
}


# ---------------------------------------------------------------- chhote helpers

def _decimal_param(request, key):
    """?price_min=100 -> Decimal. Invalid / negative / too large -> None."""
    raw = (request.GET.get(key) or '').strip()
    if not raw:
        return None
    try:
        v = Decimal(raw)
    except Exception:
        return None
    if not v.is_finite() or v < 0 or v > Decimal('100000000'):
        return None
    return v


def _live_catalog():
    """Products visible to customers: active + approved + the vendor's store approved."""
    store_vendors = VendorProfile.objects.filter(is_approved=True).values('vendor')
    return Product.objects.filter(is_active=True, approval_status='approved', vendor__isnull=False,
                                  vendor__in=store_vendors)


def _serving_vendor_ids(area, loc=None):
    """Vendor ids of stores that deliver to `area` (None if area is empty = no limit)."""
    if not area and not loc:
        return None
    return [st.vendor_id for st in _live_stores_qs() if store_reaches(st, area, loc)]


def _search_q(text):
    """Web-style search: name, serial, barcode, description, category, brand and admin aliases."""
    return (Q(name__icontains=text) | Q(serial_no__icontains=text) | Q(barcode__icontains=text) |
            Q(description__icontains=text) | Q(category__name__icontains=text) | Q(brand__name__icontains=text) |
            Q(id__in=_alias_product_ids(text)))


def _relevance(qs, text):
    """Names that start with the term first, then names that contain it, then the rest."""
    return qs.annotate(rel_rank=Case(
        When(name__iexact=text, then=Value(0)),
        When(name__istartswith=text, then=Value(1)),
        When(name__icontains=text, then=Value(2)),
        default=Value(3), output_field=IntegerField())).order_by('rel_rank', 'name', 'id')


def _popular(qs):
    """Most viewed first: Traffic Analytics product views (recent raw + older daily summary)."""
    from ..models import ShopTrafficDaily, ShopTrafficEvent
    raw = (ShopTrafficEvent.objects.filter(product=OuterRef('pk'), event_type='product')
           .order_by().values('product').annotate(c=Count('id')).values('c'))
    old = (ShopTrafficDaily.objects.filter(product=OuterRef('pk'), kind='product')
           .order_by().values('product').annotate(v=Sum('views')).values('v'))
    return qs.annotate(
        pop_views=Coalesce(Subquery(raw, output_field=IntegerField()), Value(0))
        + Coalesce(Subquery(old, output_field=IntegerField()), Value(0))
    ).order_by('-pop_views', '-id')


def _log_app_view(request, profile, product):
    """Record of a product being opened in the app (like the web log_product_view), so app views also count in 'most viewed'.
    Does not create a session; the same product within 10 minutes counts as one view. Never causes a problem."""
    try:
        from app.shop_traffic import _device, _local_now, is_bot
        if is_bot(request):
            return
        who = f'app-c{profile.pk}' if profile is not None else 'app-guest'
        if not cache.add(f'cust_pv:{who}:{product.pk}', 1, 600):
            return
        from app.models import ShopTrafficEvent
        day, hour = _local_now()
        ShopTrafficEvent.objects.create(
            event_type='product', day=day, hour=hour, session_key=who, product=product,
            product_name=(product.name or '')[:200], path=request.path[:255], device=_device(request))
    except Exception:
        logger.warning('customer products: view log error', exc_info=True)


def _filtered(request, area, text, category_id, master_id, store_id, in_stock, loc=None):
    """Queryset of products with all filters applied (before sort / page)."""
    qs = _live_catalog()
    vendors = _serving_vendor_ids(area, loc)
    if vendors is not None:
        qs = qs.filter(vendor_id__in=vendors)
    if store_id:
        qs = qs.filter(vendor__portal_profile__pk=store_id)
    if category_id:
        qs = qs.filter(category_id=category_id)
    elif master_id:
        qs = qs.filter(category__master_id=master_id)
    if text:
        qs = qs.filter(_search_q(text))
    qs = _with_stock(qs).select_related('category', 'brand', 'unit', 'vendor__portal_profile')
    if in_stock:
        qs = qs.filter(total_stock__gt=0)
    return qs


def _log_search(request, profile, text, count, corrected):
    """Record of the search term for Traffic Analytics (like the web log_search), but without creating a session. Never causes a problem."""
    try:
        from app.models import ShopSearchLog
        from app.shop_traffic import _device, _local_now, is_bot, normalize_keyword
        norm = normalize_keyword(text)
        if not norm or is_bot(request):
            return
        who = f'app-c{profile.pk}' if profile is not None else 'app-guest'
        if not cache.add(f'cust_search_log:{who}:{norm}', 1, SEARCH_LOG_SECONDS):
            return
        day, hour = _local_now()
        ShopSearchLog.objects.create(
            keyword=text[:100], keyword_norm=norm, results_count=int(count or 0), corrected_to=(corrected or '')[:100],
            day=day, hour=hour, session_key=who, device=_device(request))
    except Exception:
        logger.warning('customer products: search log error', exc_info=True)


def _track_view(profile, product):
    """Recently viewed of the logged-in customer (like the web RecentlyViewed.track_view: remove the old entry and put it on top, max 20)."""
    try:
        customer = profile.customer
        RecentlyViewed.objects.filter(customer=customer, session_key=None, product=product).delete()
        RecentlyViewed.objects.create(customer=customer, product=product)
        for old in RecentlyViewed.objects.filter(customer=customer)[RECENT_KEEP:]:
            old.delete()
    except Exception:
        logger.warning('customer products: recently viewed error', exc_info=True)


def _card(p):
    """Product card for list / grid: the Home card + category, stock and whether it can be added."""
    vp = getattr(p.vendor, 'portal_profile', None)
    j = _product_json(p, vp)
    stock = int(getattr(p, 'total_stock', 0) or 0)
    j.update({
        'category_id': p.category_id,
        'category_name': p.category.name if p.category_id and p.category else '',
        'brand': p.brand.name if getattr(p, 'brand_id', None) and p.brand else '',
        'stock': stock,
        'can_add': bool(j['store_open'] and stock > 0),
    })
    return j


# ---------------------------------------------------------------- GET products/

@customer_api_optional(['GET'])
def api_products(request, profile):
    """Product list / search: filters, sort, misspelling handling, paging."""
    area, source = resolve_area(request, profile)
    text = ' '.join(request.GET.get('q', '').split())[:100]
    category_id = _int_param(request, 'category')
    master_id = _int_param(request, 'master')
    store_id = _int_param(request, 'store')
    in_stock = request.GET.get('in_stock') == '1'
    price_min = _decimal_param(request, 'price_min')
    price_max = _decimal_param(request, 'price_max')
    if price_min is not None and price_max is not None and price_min > price_max:
        price_min, price_max = price_max, price_min

    try:
        size = max(1, min(int(request.GET.get('per_page') or PAGE_SIZE), 60))
    except (TypeError, ValueError):
        size = PAGE_SIZE

    sort = request.GET.get('sort') or ('relevance' if text else 'newest')
    if sort not in SORTS or (sort == 'relevance' and not text):
        sort = 'relevance' if text else 'newest'

    loc = _customer_location(request, profile)
    qs = _filtered(request, area, text, category_id, master_id, store_id, in_stock, loc)

    # Misspelling: if nothing is found, use the same web find_typo_correction
    searched = text
    did_you_mean = ''
    if text and len(text) >= 3 and not qs.exists():
        try:
            corrected, original = find_typo_correction(text)
        except Exception:
            logger.warning('customer products: typo correction error', exc_info=True)
            corrected, original = text, None
        if original and corrected and corrected.lower() != text.lower():
            fixed = _filtered(request, area, corrected, category_id, master_id, store_id, in_stock, loc)
            if fixed.exists():
                qs, searched, did_you_mean = fixed, corrected, corrected

    if searched:
        ordered = {
            'relevance': lambda q: _relevance(q, searched),
            'popular': _popular,
            'newest': lambda q: q.order_by('-id'),
            'price_low': lambda q: q.order_by('price', 'id'),
            'price_high': lambda q: q.order_by('-price', 'id'),
            'name': lambda q: q.order_by('name', 'id'),
        }
    else:
        ordered = {
            'popular': _popular,
            'newest': lambda q: q.order_by('-id'),
            'price_low': lambda q: q.order_by('price', 'id'),
            'price_high': lambda q: q.order_by('-price', 'id'),
            'name': lambda q: q.order_by('name', 'id'),
        }
    qs = ordered.get(sort, ordered['newest'])(qs)

    page = _page_number(request)
    start = (page - 1) * size

    if price_min is not None or price_max is not None or sort in ('price_low', 'price_high'):
        # On the final price (batch + discount + offer): in Python, so filtering / sorting uses the displayed price.
        pool = list(qs[:PRICE_POOL])
        vendor_offers.overlay(pool)
        priced = [(get_product_final_price(p), p) for p in pool]
        if price_min is not None:
            priced = [t for t in priced if t[0] >= price_min]
        if price_max is not None:
            priced = [t for t in priced if t[0] <= price_max]
        if sort == 'price_low':
            priced.sort(key=lambda t: (t[0], t[1].pk))
        elif sort == 'price_high':
            priced.sort(key=lambda t: (-t[0], t[1].pk))
        total = len(priced)
        items = [p for _price, p in priced[start:start + size]]
    else:
        total = qs.count()
        items = list(qs[start:start + size])
        vendor_offers.overlay(items)

    cards = [_card(p) for p in items]
    if page == 1 and text:
        _log_search(request, profile, text, total, did_you_mean)

    base = _live_catalog()
    vendors = _serving_vendor_ids(area, loc)
    if vendors is not None:
        base = base.filter(vendor_id__in=vendors)
    categories = list(Category.objects.filter(products__in=base).distinct().order_by('name').values('id', 'name')[:80])

    return JsonResponse({
        'ok': True,
        'area': area,
        'area_source': source,
        'q': text,
        'searched_q': searched,
        'did_you_mean': did_you_mean,
        'typo_corrected': bool(did_you_mean),
        'sort': sort,
        'sorts': [{'key': k, 'label': v} for k, v in SORTS.items() if k != 'relevance' or searched],
        'filters': {'category': category_id, 'master': master_id, 'store': store_id, 'in_stock': in_stock,
                    'price_min': _f(price_min) if price_min is not None else None,
                    'price_max': _f(price_max) if price_max is not None else None},
        'categories': categories,
        'products': cards,
        'page': page,
        'page_size': size,
        'total': total,
        'has_more': start + size < total,
        'currency': CURRENCY,
        'logged_in': profile is not None,
    })


# ---------------------------------------------------------------- GET products/<id>/

def _gallery(p):
    """Product images. There is only one photo for now: (small, full). Empty list if there is no photo."""
    full = None
    try:
        full = cdn_url(p.image.url, 800) if p.image else None
    except ValueError:
        full = None
    if not full:
        return []
    return [{'thumb': thumb_url(p.image) or full, 'full': full}]


def _store_box(vp, rating):
    """Small store card on the product page (no coordinates)."""
    st = vp.status_label
    return {
        'id': vp.pk,
        'name': vp.business_name,
        'logo': thumb_url(vp.logo),
        'city': vp.city or '',
        'status': st,
        'status_text': STATUS_TEXT.get(st, ''),
        'is_open': st != 'closed',
        'closed_message': _closed_message(vp) if st == 'closed' else '',
        'rating': rating['avg'] if rating else None,
        'rating_count': rating['count'] if rating else 0,
        'delivery_fee': _f(vp.delivery_fee),
        'free_delivery': (vp.delivery_fee or 0) == 0,
        'min_order': _f(vp.min_order_amount),
        'delivery_time_min': vp.delivery_time_min,
        'delivery_time_max': vp.delivery_time_max,
    }


def _related(product, area, vendors):
    """Related: live products of the same category / brand (excluding itself), this store's first."""
    cond = Q()
    if product.category_id:
        cond |= Q(category_id=product.category_id)
    if product.brand_id:
        cond |= Q(brand_id=product.brand_id)
    if not cond:
        return []
    qs = _live_catalog().filter(cond).exclude(pk=product.pk)
    if vendors is not None:
        qs = qs.filter(vendor_id__in=vendors)
    qs = _with_stock(qs).select_related('category', 'brand', 'unit', 'vendor__portal_profile')
    qs = qs.annotate(same_store=Case(When(vendor_id=product.vendor_id, then=Value(0)), default=Value(1),
                                output_field=IntegerField())).order_by('same_store', '-id')
    items = list(qs[:RELATED_LIMIT])
    vendor_offers.overlay(items)
    return [_card(p) for p in items]


@customer_api_optional(['GET'])
def api_product_detail(request, profile, pk):
    """Full page of one product. If it is not live (inactive / rejected / store not approved) or not found: 404 (JSON)."""
    product = (_with_stock(_live_catalog().filter(pk=pk))
               .select_related('category', 'brand', 'unit', 'vendor__portal_profile').first())
    if product is None:
        return _err('Product not found.', 404, code='not_found')
    vp = getattr(product.vendor, 'portal_profile', None)
    if vp is None:
        return _err('Product not found.', 404, code='not_found')

    area, _src = resolve_area(request, profile)
    loc = _customer_location(request, profile)
    vendors = _serving_vendor_ids(area, loc)
    vendor_offers.overlay([product])
    if profile is not None:
        _track_view(profile, product)
    _log_app_view(request, profile, product)

    j = _card(product)
    stock = int(getattr(product, 'total_stock', 0) or 0)
    serves = store_reaches(vp, area, loc)
    offer_pct = getattr(product, 'offer_percent', None)
    offer_ends = None
    if offer_pct:
        try:
            offer_ends = vendor_offers.live_offers_qs().filter(product=product).order_by('ends_at') \
                .values_list('ends_at', flat=True).first()
        except Exception:
            offer_ends = None
    try:
        threshold = float(product.low_stock_threshold or 0)
    except (TypeError, ValueError):
        threshold = 0
    low = 0 < stock <= max(threshold, 0)
    rating = store_rating_map().get(vp.vendor_id)

    j.update({
        'description': (product.description or '').strip(),
        'images': _gallery(product),
        'serves_area': serves,
        'area_message': '' if serves else f'{vp.business_name} does not deliver to your location.',
        'can_add': bool(j['store_open'] and stock > 0 and serves),
        'max_qty': stock if stock > 0 else 0,
        'low_stock': low,
        'stock_text': ('Only %d left' % stock) if low else ('In stock' if stock > 0 else 'Currently unavailable'),
        'has_offer': bool(offer_pct),
        'offer_percent': _f(offer_pct, 0) if offer_pct else None,
        'offer_ends_at': _iso(offer_ends),
        'store': _store_box(vp, rating),
        'related': _related(product, area, vendors),
        'currency': CURRENCY,
        'share_path': f'/shop/product/{product.pk}/',
        'share_text': f'{product.name} - order from {vp.business_name}',
    })
    return JsonResponse({'ok': True, 'product': j, 'logged_in': profile is not None})


# ---------------------------------------------------------------- GET search/suggest/

@customer_api_optional(['GET'])
def api_suggest(request, profile):
    """Lightweight suggestions while typing: products, stores, categories. Small response, few queries."""
    text = ' '.join(request.GET.get('q', '').split())[:60]
    out = {'ok': True, 'q': text, 'products': [], 'stores': [], 'categories': [], 'did_you_mean': ''}
    if len(text) < MIN_SUGGEST_CHARS:
        return JsonResponse(out)

    area, _src = resolve_area(request, profile)
    loc = _customer_location(request, profile)
    vendors = _serving_vendor_ids(area, loc)
    base = _live_catalog()
    if vendors is not None:
        base = base.filter(vendor_id__in=vendors)

    def run(term):
        prods = list(_relevance(base.filter(Q(name__icontains=term) | Q(id__in=_alias_product_ids(term))), term)
                     .select_related('unit', 'vendor__portal_profile')[:SUGGEST_PRODUCTS])
        stores = list(_live_stores_qs().filter(business_name__icontains=term).order_by('business_name')[:SUGGEST_STORES * 3])
        if area or loc:
            stores = [s for s in stores if store_reaches(s, area, loc)]
        stores = stores[:SUGGEST_STORES]
        cats = list(Category.objects.filter(name__icontains=term, products__in=base).distinct()
                    .order_by('name').values('id', 'name')[:SUGGEST_CATEGORIES])
        return prods, stores, cats

    prods, stores, cats = run(text)
    if not (prods or stores or cats) and len(text) >= 3:
        try:
            corrected, original = find_typo_correction(text)
        except Exception:
            corrected, original = text, None
        if original and corrected and corrected.lower() != text.lower():
            prods, stores, cats = run(corrected)
            if prods or stores or cats:
                out['did_you_mean'] = corrected

    out['products'] = [{'id': p.pk, 'name': p.name, 'image': thumb_url(p.image),
                        'unit': p.unit.name if p.unit_id and p.unit else '',
                        'store_name': p.vendor.portal_profile.business_name
                        if getattr(p.vendor, 'portal_profile', None) else ''} for p in prods]
    out['stores'] = [{'id': s.pk, 'name': s.business_name, 'logo': thumb_url(s.logo), 'city': s.city or ''}
                     for s in stores]
    out['categories'] = cats
    return JsonResponse(out)
