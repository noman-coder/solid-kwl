"""
Customer Android app ki JSON API - Phase C14: Reviews + ratings.

Endpoints (sab `api/customer/...`):
    GET  orders/<id>/rate/        login. Rating ka form kis halat mein hai: kis ko rate kar sakte hain (store / rider),
                                  ya agar de chuke hain to apni rating (+ vendor ka jawab).
    POST orders/<id>/rate/        login. {vendor_rating?, vendor_comment?, rider_rating?, rider_comment?}
                                  Sirf delivered order, sirf ek dafa, kam az kam ek rating.
    GET  stores/<id>/reviews/     ?page=   guest bhi. Store ki rating (average + 5..1 bars) aur reviews, vendor ka jawab ke sath.

Logic naya nahi likha, web ka hi reuse hai (views_reviews):
    REVIEWABLE (delivered / invoiced), rating_summary, store_reviews ke bars, _reviewer_name (privacy: 'Hadi A.'),
    notify_review (store ko push + inbox, rider ko khabar - web aur app dono yahi chalate hain).

Rules:
- Sirf apna order (`customer=profile.customer`); doosre ka order -> 404, us par rating nahi.
- Rating sirf delivered / invoiced order par. Ek order par ek hi rating (OrderReview.sale_order OneToOne): dobara bhejne par
  409 `already_rated` (double tap par bhi ek hi row). Rider ko rating tab jab order ki delivery 'delivered' ho aur rider ho.
- Stars 1 se 5 (bool / float / ghalat -> rad). Comment 300 harf tak, faltu spaces hatte hain.
- Store reviews mein sirf approved store; naam chhupa hua ('Hadi A.'), phone / address kabhi nahi. Vendor ka jawab (`reply`) dikhta hai.
- Koi migration nahi (maujooda OrderReview 0047 / 0056).
"""
import logging

from django.db import IntegrityError, transaction
from django.db.models import Count
from django.http import JsonResponse

from ..models import DeliveryInfo, OrderReview, SaleOrder, VendorProfile
from .views_customer_api import _data, _err, customer_api, customer_api_optional
from .views_customer_home import _iso
from .views_customer_stores import _page_number
from .views_reviews import REVIEWABLE, _reviewer_name, notify_review, rating_summary

logger = logging.getLogger(__name__)

REVIEW_PAGE_SIZE = 15
MAX_COMMENT = 300


# ---------------------------------------------------------------- chhote helpers

def _stars(v):
    """Body ke stars: sirf 1..5 ka poora number (bool, 4.5, 'abc' -> None)."""
    if isinstance(v, bool):
        return None
    if isinstance(v, float):
        if not v.is_integer():
            return None
        v = int(v)
    try:
        n = int(str(v).strip())
    except (TypeError, ValueError):
        return None
    return n if 1 <= n <= 5 else None


def _comment(d, key):
    v = d.get(key)
    return ' '.join(v.split())[:MAX_COMMENT] if isinstance(v, str) else ''


def _delivered_rider(order):
    di = (DeliveryInfo.objects.filter(sale_order=order, status='delivered', rider__isnull=False)
          .select_related('rider').first())
    return di.rider if di else None


def _my_review_json(rv):
    return {
        'vendor_rating': rv.vendor_rating,
        'vendor_comment': rv.vendor_comment,
        'rider_rating': rv.rider_rating,
        'rider_comment': rv.rider_comment,
        'reply': rv.vendor_reply,
        'replied_at': _iso(rv.vendor_replied_at),
        'created_at': _iso(rv.created_at),
    }


def _form_json(order, review, rider):
    """Rating form ki halat: kis ko rate kar sakte hain, ya pehle di hui rating."""
    from . import store_orders
    store_name = store_orders.store_name(order.vendor_id) if order.vendor_id else ''
    delivered = order.status in REVIEWABLE
    can_rate = delivered and review is None and (bool(order.vendor_id) or rider is not None)
    if review is not None:
        message = 'Aap is order ki rating de chuke hain.'
    elif not delivered:
        message = 'Rating sirf deliver hone ke baad de sakte hain.'
    elif not can_rate:
        message = 'Is order par rating nahi di ja sakti.'
    else:
        message = ''
    return {
        'ok': True,
        'order_id': order.pk,
        'order_no': order.order_no,
        'can_rate': can_rate,
        'rated': review is not None,
        'message': message,
        'store': {'name': store_name} if order.vendor_id else None,
        'rider': {'name': rider.name} if rider is not None else None,
        'review': _my_review_json(review) if review is not None else None,
    }


# ---------------------------------------------------------------- orders/<id>/rate/

@customer_api(['GET', 'POST'])
def api_order_rate(request, profile, pk):
    """GET: rating ka form / apni rating. POST: rating do (delivered order, ek dafa)."""
    order = SaleOrder.objects.filter(pk=pk, customer=profile.customer).first()
    if order is None:
        return _err('Yeh order nahi mila.', 404, code='not_found')
    review = OrderReview.objects.filter(sale_order=order).first()
    rider = _delivered_rider(order)

    if request.method == 'GET':
        return JsonResponse(_form_json(order, review, rider))

    if order.status not in REVIEWABLE:
        return _err('Rating sirf deliver hone ke baad de sakte hain.', 409, code='not_delivered')
    if review is not None:
        return _err('Aap is order ki rating de chuke hain.', 409, code='already_rated',
                    review=_my_review_json(review))

    d = _data(request)
    vendor_stars = _stars(d.get('vendor_rating')) if order.vendor_id else None
    rider_stars = _stars(d.get('rider_rating')) if rider is not None else None
    if not vendor_stars and not rider_stars:
        return _err('Kam az kam ek rating (stars) chunein.', 400, code='no_rating')
    vendor_comment = _comment(d, 'vendor_comment') if vendor_stars else ''
    rider_comment = _comment(d, 'rider_comment') if rider_stars else ''

    try:
        with transaction.atomic():
            review = OrderReview.objects.create(
                sale_order=order, vendor_id=order.vendor_id, rider=rider,
                vendor_rating=vendor_stars, vendor_comment=vendor_comment,
                rider_rating=rider_stars, rider_comment=rider_comment)
    except IntegrityError:
        existing = OrderReview.objects.filter(sale_order=order).first()
        return _err('Aap is order ki rating de chuke hain.', 409, code='already_rated',
                    review=_my_review_json(existing) if existing else None)

    notify_review(order, vendor_stars, vendor_comment, rider, rider_stars, rider_comment)
    out = _form_json(order, review, rider)
    out['message'] = 'Rating dene ka shukriya!'
    return JsonResponse(out)


# ---------------------------------------------------------------- stores/<id>/reviews/

@customer_api_optional(['GET'])
def api_store_reviews(request, profile, pk):
    """Store ki rating aur reviews (naye pehle), vendor ka jawab ke sath. Approved na ho / na mile to 404."""
    store = VendorProfile.objects.select_related('vendor').filter(pk=pk, is_approved=True).first()
    if store is None:
        return _err('Yeh store nahi mila.', 404, code='not_found')

    qs = OrderReview.objects.filter(vendor=store.vendor, vendor_rating__isnull=False)
    summary = rating_summary(qs, 'vendor_rating')
    counts = {r['vendor_rating']: r['n'] for r in qs.values('vendor_rating').annotate(n=Count('id'))}
    total = summary['count'] or 1
    bars = [{'stars': i, 'count': counts.get(i, 0), 'pct': round(counts.get(i, 0) * 100 / total)}
            for i in (5, 4, 3, 2, 1)]

    page = _page_number(request)
    start = (page - 1) * REVIEW_PAGE_SIZE
    rows = list(qs.select_related('sale_order__customer').order_by('-created_at', '-id')[start:start + REVIEW_PAGE_SIZE + 1])
    more = len(rows) > REVIEW_PAGE_SIZE
    items = [{
        'id': rv.pk,
        'stars': rv.vendor_rating,
        'comment': rv.vendor_comment,
        'name': _reviewer_name(rv.sale_order),
        'date': _iso(rv.created_at),
        'reply': rv.vendor_reply,
        'replied_at': _iso(rv.vendor_replied_at),
    } for rv in rows[:REVIEW_PAGE_SIZE]]

    return JsonResponse({
        'ok': True,
        'store_id': store.pk,
        'store_name': store.business_name,
        'rating': summary['avg'],
        'rating_count': summary['count'],
        'bars': bars,
        'items': items,
        'page': page,
        'page_size': REVIEW_PAGE_SIZE,
        'has_more': more,
    })
