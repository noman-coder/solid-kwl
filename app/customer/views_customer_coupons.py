"""
Customer Android app ki JSON API - Phase C13: Coupons + Offers.

Endpoints (sab `api/customer/...`):
    GET coupons/   ?tab=available|used|expired &page= &for_cart=1      LOGIN zaroori (guest ko 401 code=auth)
                   available : abhi chalne wale coupons (min order, expiry, shart). for_cart=1 par har coupon par
                               "is cart par lagta hai ya nahi + wajah + bachat" (checkout ka coupon picker isi se).
                   used      : is customer ke apne istemal kiye coupons (kis order par, kitni bachat).
                   expired   : haal hi mein khatam (60 din) ya poora istemal ho chuke coupons (dikhane ke liye, lagte nahi).
    GET offers/    ?store=&area=&page=                                 guest bhi dekh sakta hai
                   chal rahe offers ke products (offer % + qeemat + khatam hone mein kitni der), store wise filter.

Logic naya nahi likha, maujooda hi reuse hai:
    coupons.available_for_customer / evaluate : coupon ke qaide (aur checkout / order place wahi chalate hain)
    offers.live_offers_qs / overlay           : chal rahe offers aur qeemat par offer (do discount jama nahi, bara wala)
    views_customer_products._card             : product card (qeemat, stock, `can_add`)
    views_customer_checkout._compute          : cart ka subtotal / delivery (for_cart ke liye)

Rules:
- Coupons sirf login customer ke liye; "used" mein sirf apna record (CouponRedemption.customer = is customer).
- Sirf approved store ke vendor coupons dikhte hain (store hat jaye to uska coupon bhi nahi). Shop wale coupons hamesha.
- Coupon ki `evaluate` wale qaide hi `usable` batate hain, is liye picker aur checkout ka natija kabhi alag nahi hota.
- Cancelled order ka coupon wapis mil jata hai (engine ki `live_redemptions` jaisa): used list mein `cancelled=true`.
- Offers: sirf live (chalu + waqt ke andar + product approved/active) aur approved store ke, us area ke jahan store deliver
  kare. Khatam stock `can_add=false`. Khatam hone ka waqt `ends_in_seconds` (server ke hisab se, phone ki ghari par nahi).
- Qeemat wahi jo web / product page par (offer overlay ke baad).
- Koi migration nahi.
"""
import logging
from datetime import timedelta

from django.db.models import Count, Q
from django.http import JsonResponse
from django.utils import timezone

from ..models import Coupon, CouponRedemption
from . import coupons as coupon_engine
from . import offers as vendor_offers
from .views_customer_api import customer_api, customer_api_optional
from .views_customer_checkout import _compute
from .views_customer_home import _f, _iso, _serves, _with_stock, resolve_area
from .views_customer_products import _card, _live_catalog
from .views_customer_stores import _int_param, _page_number

logger = logging.getLogger(__name__)

TABS = ('available', 'used', 'expired')
COUPON_PAGE_SIZE = 20
OFFER_PAGE_SIZE = 24
OFFER_POOL = 400                  # itne live offers se zyada Python mein nahi dekhte
EXPIRED_DAYS = 60                 # itne din purane expired coupons tak dikhate hain
EXPIRED_POOL = 100


# ---------------------------------------------------------------- coupon helpers

def _store_ok(c):
    """Vendor coupon ho to us ka store approved hona chahiye. Shop wala coupon hamesha theek."""
    if not c.vendor_id:
        return True
    vp = getattr(c.vendor, 'portal_profile', None)
    return bool(vp and vp.is_approved)


def _terms(c):
    """Coupon ki shartein Roman Urdu mein, chhoti chhoti lines."""
    out = []
    if c.min_order and c.min_order > 0:
        out.append(f'Kam az kam Rs. {c.min_order:,.0f} ka order')
    if c.discount_type == Coupon.TYPE_PERCENT and c.max_discount:
        out.append(f'Zyada se zyada Rs. {c.max_discount:,.0f} ki bachat')
    if c.first_order_only:
        out.append('Sirf pehle order par')
    if c.per_customer_limit:
        out.append('Ek dafa istemal ho sakta hai' if c.per_customer_limit == 1
                   else f'Har customer {c.per_customer_limit} dafa istemal kar sakta hai')
    if c.vendor_id:
        vp = getattr(c.vendor, 'portal_profile', None)
        out.append(f'Sirf {vp.business_name if vp else "is store"} ke order par')
    else:
        out.append('Har store ke order par')
    return out


def _coupon_json(c):
    vp = getattr(c.vendor, 'portal_profile', None) if c.vendor_id else None
    return {
        'id': c.pk,
        'code': c.code,
        'title': c.title or c.short_label,
        'label': c.short_label,
        'discount_type': c.discount_type,
        'value': _f(c.value),
        'max_discount': _f(c.max_discount),
        'min_order': _f(c.min_order),
        'valid_from': _iso(c.valid_from),
        'valid_until': _iso(c.valid_until),
        'first_order_only': bool(c.first_order_only),
        'scope': 'store' if c.vendor_id else 'shop',
        'store_id': vp.pk if vp else None,
        'store_name': vp.business_name if vp else '',
        'terms': _terms(c),
    }


def _available_list(customer):
    return [c for c in coupon_engine.available_for_customer(customer) if _store_ok(c)]


def _expired_list():
    """Haal hi mein khatam (tareekh) ya poore istemal ho chuke coupons. Naye pehle."""
    now = timezone.now()
    since = now - timedelta(days=EXPIRED_DAYS)
    qs = (Coupon.objects.filter(is_active=True)
          .filter(Q(valid_from__isnull=True) | Q(valid_from__lte=now))
          .filter(Q(valid_until__gte=since, valid_until__lt=now) |
                  (Q(usage_limit__isnull=False) & (Q(valid_until__isnull=True) | Q(valid_until__gte=now))))
          .annotate(live_n=Count('redemptions', filter=~Q(redemptions__sale_order__status='cancelled')))
          .select_related('vendor', 'vendor__portal_profile')
          .order_by('-created_at')[:EXPIRED_POOL])
    out = []
    for c in qs:
        if not _store_ok(c):
            continue
        if c.valid_until and c.valid_until < now:
            out.append((c, 'expired'))
        elif c.usage_limit is not None and c.live_n >= c.usage_limit:
            out.append((c, 'used_up'))
    return out


def _used_qs(customer):
    return (CouponRedemption.objects.filter(customer=customer)
            .select_related('coupon', 'coupon__vendor', 'coupon__vendor__portal_profile', 'sale_order')
            .order_by('-created_at', '-id'))


def _page(rows, page, size):
    start = (page - 1) * size
    return rows[start:start + size], start + size < len(rows)


def _cart_view(profile):
    """for_cart: cart ka (calc, subtotal, delivery). Cart khali / kharab ho to (None, 0, 0)."""
    try:
        c = _compute(profile, 'standard', '', None)
    except Exception:
        logger.warning('customer coupons: cart compute error', exc_info=True)
        return None, 0, 0
    if not c['calc'] or not c['data']:
        return None, 0, 0
    return c['calc'], c['subtotal'], c['delivery']


# ---------------------------------------------------------------- GET coupons/

@customer_api(['GET'])
def api_coupons(request, profile):
    """Coupons ki list: available / used / expired. Login customer ke liye."""
    customer = profile.customer
    tab = request.GET.get('tab') or 'available'
    if tab not in TABS:
        tab = 'available'
    page = _page_number(request)

    available = _available_list(customer)
    used_qs = _used_qs(customer)
    expired = _expired_list()
    counts = {'available': len(available), 'used': used_qs.count(), 'expired': len(expired)}

    out = {'ok': True, 'tab': tab, 'counts': counts, 'page': page, 'page_size': COUPON_PAGE_SIZE}
    cart_checked = False

    if tab == 'available':
        calc, subtotal, delivery = (None, 0, 0)
        if request.GET.get('for_cart') == '1':
            calc, subtotal, delivery = _cart_view(profile)
            cart_checked = True
        rows = []
        for c in available:
            j = _coupon_json(c)
            if cart_checked:
                if calc is None:
                    j.update({'usable': None, 'reason': '', 'saving': 0.0})
                else:
                    res = coupon_engine.evaluate(c.code, customer, calc, subtotal, delivery)
                    j.update({'usable': bool(res.ok), 'reason': '' if res.ok else res.message,
                              'saving': _f(res.total_saving) if res.ok else 0.0})
            rows.append(j)
        if cart_checked and calc is not None:
            rows.sort(key=lambda j: (0 if j['usable'] else 1, -(j['saving'] or 0)))     # lagne wale + zyada bachat pehle
        chunk, more = _page(rows, page, COUPON_PAGE_SIZE)
        out.update({'items': chunk, 'has_more': more, 'total': len(rows),
                    'cart_checked': cart_checked, 'cart_empty': bool(cart_checked and calc is None)})
    elif tab == 'used':
        total = counts['used']
        start = (page - 1) * COUPON_PAGE_SIZE
        items = []
        for r in used_qs[start:start + COUPON_PAGE_SIZE]:
            j = _coupon_json(r.coupon)
            cancelled = r.sale_order.status == 'cancelled'
            j.update({
                'used_at': _iso(r.created_at),
                'order_id': r.sale_order_id,
                'order_no': r.sale_order.order_no,
                'saving': _f(r.discount_amount + r.delivery_waived),
                'cancelled': cancelled,
                'note': 'Order cancel hua, coupon wapis mil gaya.' if cancelled else '',
            })
            items.append(j)
        out.update({'items': items, 'has_more': start + COUPON_PAGE_SIZE < total, 'total': total})
    else:
        chunk, more = _page(expired, page, COUPON_PAGE_SIZE)
        items = []
        for c, reason in chunk:
            j = _coupon_json(c)
            j['reason'] = reason
            j['note'] = 'Yeh coupon expire ho chuka hai.' if reason == 'expired' else 'Yeh coupon poora istemal ho chuka hai.'
            items.append(j)
        out.update({'items': items, 'has_more': more, 'total': len(expired)})
    return JsonResponse(out)


# ---------------------------------------------------------------- GET offers/

def _offer_rows(area):
    """[(product, store_profile, offer)] - har product ka sab se bara live offer, us area ke approved stores ka."""
    rows = (vendor_offers.live_offers_qs()
            .select_related('product', 'product__vendor__portal_profile')
            .order_by('-discount_percent', 'ends_at', '-id')[:OFFER_POOL])
    seen, out = set(), []
    for o in rows:
        p = o.product
        vp = getattr(p.vendor, 'portal_profile', None) if p.vendor_id else None
        if p.pk in seen or not vp or not _serves(vp, area):
            continue
        seen.add(p.pk)
        out.append((p, vp, o))
    return out


@customer_api_optional(['GET'])
def api_offers(request, profile):
    """Chal rahe offers ke products: store wise filter, page. Guest bhi dekh sakta hai."""
    area, source = resolve_area(request, profile)
    store_id = _int_param(request, 'store')
    page = _page_number(request)
    now = timezone.now()

    rows = _offer_rows(area)
    facets = {}
    for _p, vp, _o in rows:
        f = facets.setdefault(vp.pk, {'id': vp.pk, 'name': vp.business_name, 'count': 0})
        f['count'] += 1
    stores = sorted(facets.values(), key=lambda f: (-f['count'], f['name'].lower()))
    if store_id:
        rows = [r for r in rows if r[1].pk == store_id]

    live_ids = [p.pk for p, _vp, _o in rows]
    prods = {}
    if live_ids:
        qs = (_with_stock(_live_catalog().filter(pk__in=live_ids))
              .select_related('category', 'brand', 'unit', 'vendor__portal_profile'))
        prods = {p.pk: p for p in qs}
    ordered = [(prods[p.pk], o) for p, _vp, o in rows if p.pk in prods]
    # khula stock pehle, phir bara offer, phir jo jaldi khatam ho
    ordered.sort(key=lambda t: (0 if int(getattr(t[0], 'total_stock', 0) or 0) > 0 else 1,
                                -t[1].discount_percent, t[1].ends_at, t[0].pk))

    total = len(ordered)
    start = (page - 1) * OFFER_PAGE_SIZE
    chunk = ordered[start:start + OFFER_PAGE_SIZE]
    vendor_offers.overlay([p for p, _o in chunk])
    items = []
    for p, o in chunk:
        j = _card(p)
        j['offer_percent'] = _f(p.offer_percent, 0) if getattr(p, 'offer_percent', None) else _f(o.discount_percent, 0)
        j['offer_ends_at'] = _iso(o.ends_at)
        j['ends_in_seconds'] = max(0, int((o.ends_at - now).total_seconds()))
        j['max_qty'] = j['stock'] if j['stock'] > 0 else 0
        items.append(j)

    return JsonResponse({
        'ok': True,
        'area': area,
        'area_source': source,
        'store': store_id,
        'stores': stores,
        'items': items,
        'page': page,
        'page_size': OFFER_PAGE_SIZE,
        'total': total,
        'has_more': start + OFFER_PAGE_SIZE < total,
    })
