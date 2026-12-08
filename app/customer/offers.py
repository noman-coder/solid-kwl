"""Vendor product offers (Phase V13-B): engine for time-limited discounts.

Rules:
  * The product's price / discount_percentage / original_price never change in the DB.
  * The offer is applied on top when shown to the customer: effect = max(product's own discount, offer %). Discounts do not stack.
  * An offer runs only if it is on, within start/end, and the product is approved/active. When it ends, the price reverts.
  * `overlay()` changes discount_percentage only in memory; `Product.save()` keeps the real value.
"""
from datetime import datetime, time, timedelta
from decimal import Decimal

from django.conf import settings
from django.utils import timezone

from ..models import ProductOffer
from ..vendor_commission import commission_percent, effective_price

HUNDRED = Decimal('100')
MAX_OFFER_PERCENT = Decimal('70')
MIN_OFFER_PERCENT = Decimal('1')
MAX_OFFER_DAYS = 90
MAX_VENDOR_OFFERS = 100


def live_offers_qs(now=None):
    """Currently live offers (switched on, within time, product approved + active)."""
    now = now or timezone.now()
    return ProductOffer.objects.filter(
        is_active=True, starts_at__lte=now, ends_at__gt=now,
        product__is_active=True, product__approval_status='approved')


def active_offer_map(product_ids, now=None):
    """{product_id: Decimal offer %} - the largest one if there are several."""
    ids = [int(i) for i in product_ids if i]
    if not ids:
        return {}
    out = {}
    for pid, pct in live_offers_qs(now).filter(product_id__in=ids).values_list('product_id', 'discount_percent'):
        pct = Decimal(pct)
        if pct > out.get(pid, Decimal('0')):
            out[pid] = pct
    return out


def effective_discount(product, offer_pct=None):
    """Discount % applied to the customer: max(product's own, offer)."""
    base = Decimal(product.discount_percentage or 0)
    if offer_pct is None:
        offer_pct = active_offer_map([product.pk]).get(product.pk)
    if offer_pct and Decimal(offer_pct) > base:
        return Decimal(offer_pct)
    return base


def overlay(products):
    """Apply offers to a product list in memory (not DB). Returns the same list. On failure it works without offers.

    Sets `offer_percent` (Decimal or None) and `has_offer` on each product. The page never breaks.
    """
    items = list(products or [])
    if not items:
        return items
    try:
        offer_map = active_offer_map([getattr(p, 'pk', None) for p in items])
    except Exception:
        offer_map = {}
    for p in items:
        p.offer_percent = None
        p.has_offer = False
        pct = offer_map.get(p.pk)
        if not pct:
            continue
        own = Decimal(p.discount_percentage or 0)
        if pct > own:
            p._offer_real_discount = own          # Product.save() restores this value
            p.discount_percentage = pct
            p.offer_percent = pct
            p.has_offer = True
    return items


# ---------------------------------------------------------------- vendor side (API) helpers

def local_day_start(d):
    """date -> local 00:00 of that day (aware datetime)."""
    return timezone.make_aware(datetime.combine(d, time.min), timezone.get_current_timezone())


def window_from_dates(start_date, end_date):
    """(start, end) dates -> (starts_at, ends_at): starts 00:00 that day, runs to the end of the end date (00:00 next day)."""
    return local_day_start(start_date), local_day_start(end_date + timedelta(days=1))


def base_price(product):
    """The product's original (pre-discount) rate."""
    op = Decimal(product.original_price or 0)
    return op if op > 0 else Decimal(product.price or 0)


def max_allowed_percent(profile, product):
    """Limit for the offer %. The vendor's share is fixed in the batch 'cost' (an offer does not change it),
    so an offer price below the vendor's share would make the shop's commission negative.
    `VENDOR_OFFER_CAP_TO_COMMISSION` (default True) applies this limit: 100 * (1 - (1-d)(1-c)). If off, only 70%."""
    if not getattr(settings, 'VENDOR_OFFER_CAP_TO_COMMISSION', True):
        return MAX_OFFER_PERCENT
    d = Decimal(product.discount_percentage or 0) / HUNDRED
    c = Decimal(commission_percent(profile)) / HUNDRED
    cap = (HUNDRED * (Decimal(1) - (Decimal(1) - d) * (Decimal(1) - c))).quantize(Decimal('0.01'))
    return max(Decimal('0'), min(cap, MAX_OFFER_PERCENT))


def prices(product, pct):
    """(regular_price, offer_price) - regular = after the current discount, offer = after max(discount, offer %)."""
    base = base_price(product)
    own = Decimal(product.discount_percentage or 0)
    return effective_price(base, own), effective_price(base, max(own, Decimal(pct)))


def offer_state(offer, now=None):
    """live | scheduled | ended | paused"""
    now = now or timezone.now()
    if offer.ends_at <= now:
        return 'ended'
    if not offer.is_active:
        return 'paused'
    if offer.starts_at > now:
        return 'scheduled'
    return 'live'
