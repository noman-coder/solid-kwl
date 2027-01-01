"""
PUSH notifications to the Customer app (Firebase Cloud Messaging) - even when the app is closed / the screen is locked.

The FCM sender is the one from `rider_push.py` (service account, access token, dead-token detection): it is not
written again here (vendor_push.py does the same). This file has only the customer part: who to send to
(CustomerPushToken), what to write, and when (when the order status changes).

Setup: the same server secret `FCM_SERVICE_ACCOUNT_JSON` (the one used by rider / vendor push) - nothing separate.
If the Customer app has its own Firebase project, its service-account JSON becomes this same secret
(one server can use the key of only one project). Without the secret the server does not crash; it logs once
and skips the push.

Rule: push never blocks the order work.
  - Every public function is inside try/except (an error is only logged).
  - Order events are sent after the transaction commit (`transaction.on_commit`) and in a background thread.
  - The same event saved again with save() does not push again (cache dedupe).

Where the hook is: `customer_push_signals.py` (however the SaleOrder / DeliveryInfo status changes -
vendor app, vendor portal, admin, rider app - the signal catches it; no change in the old views).

Channels (the customer app creates channels with these names in C11):
  order_updates -> 'Order updates' (high importance)
  offers        -> 'Offers' (separate, the customer can turn it off)

Phase C16: with every notify_customer / order event there is also an entry in the app INBOX (CustomerNotification), even if
the push cannot be sent (no FCM config / token). Customer preferences (CustomerNotificationPrefs): if 'order_updates' is off,
no order push is sent (the inbox entry still stays - order history); if 'offers' is off, neither the offer push nor the
inbox entry is created. An inbox error never blocks the push (try/except).

The message `data` always has 'type' (so on tap the app knows where to open) and order events also have
'order_id' + 'order_no' (tap -> Order Detail):
  order_accepted | order_rejected | order_cancelled | order_ready | rider_assigned | order_on_the_way |
  order_delivered | offer | test
"""
import logging
import threading

from django.core.cache import cache
from django.db import transaction

from . import rider_push

logger = logging.getLogger(__name__)

ORDER_CHANNEL = 'order_updates'
OFFERS_CHANNEL = 'offers'
TTL_ORDER = '21600s'           # an order notice waits for the phone for 6 hours (an old status notice is useless)
TTL_OFFER = '86400s'           # offer: 1 day
DEDUPE_SECONDS = 24 * 3600     # one event per order once a day

_warned = {'cfg': False}


# ---------------------------------------------------------------- config / tokens

def is_configured():
    """Is FCM_SERVICE_ACCOUNT_JSON set correctly? If not, push is silently off (logged once)."""
    ok = rider_push._service_account() is not None
    if not ok and not _warned['cfg']:
        _warned['cfg'] = True
        logger.info('Customer push is off: FCM_SERVICE_ACCOUNT_JSON is not set.')
    return ok


def _customer_id(customer):
    """Customer, CustomerProfile or a plain customer id - all three work."""
    if customer is None:
        return None
    if hasattr(customer, 'customer_id'):         # CustomerProfile
        return customer.customer_id
    return getattr(customer, 'pk', customer)


def tokens_for(customer):
    """FCM tokens of all of this customer's phones (not for disabled / deleted accounts)."""
    from .models import CustomerPushToken
    cid = _customer_id(customer)
    if not cid:
        return []
    return list(CustomerPushToken.objects
                .filter(customer_id=cid)
                .exclude(customer__portal_profile__user__is_active=False)
                .values_list('token', flat=True))


# ---------------------------------------------------------------- inbox + preferences (Phase C16)

INBOX_KEEP = 100               # at most this many entries in one customer's inbox (old ones are removed automatically)


def prefs_for(customer):
    """(order_updates, offers) - if there is no row or it cannot be read, both are True (turning alerts off is the customer's explicit choice)."""
    try:
        from .models import CustomerNotificationPrefs
        cid = _customer_id(customer)
        row = CustomerNotificationPrefs.objects.filter(customer_id=cid).first() if cid else None
        if row is None:
            return True, True
        return bool(row.order_updates), bool(row.offers)
    except Exception:
        logger.exception('customer_push: error reading prefs')
        return True, True


def record_inbox(customer, title, body, data=None, channel=ORDER_CHANNEL):
    """Entry in the app inbox. Never raises; returns the entry's id if created, otherwise None."""
    try:
        from .models import CustomerNotification, SaleOrder
        cid = _customer_id(customer)
        if not cid:
            return None
        data = data or {}
        kind = str(data.get('type') or ('offer' if channel == OFFERS_CHANNEL else 'info'))[:30]
        order_id = data.get('order_id')
        order_no = str(data.get('order_no') or '')[:40]
        try:
            order_id = int(order_id) if order_id else None
        except (TypeError, ValueError):
            order_id = None
        if order_id and not SaleOrder.objects.filter(pk=order_id, customer_id=cid).exists():
            order_id = None                 # do not link another customer's / a deleted order to the inbox
        row = CustomerNotification.objects.create(
            customer_id=cid, kind=kind, title=str(title or '')[:160], body=str(body or '')[:500],
            order_id=order_id, order_no=order_no)
        if CustomerNotification.objects.filter(customer_id=cid).count() > INBOX_KEEP:
            keep = list(CustomerNotification.objects.filter(customer_id=cid)
                        .order_by('-created_at', '-id').values_list('pk', flat=True)[:INBOX_KEEP])
            CustomerNotification.objects.filter(customer_id=cid).exclude(pk__in=keep).delete()
        return row.pk
    except Exception:
        logger.exception('could not create the customer inbox entry')
        return None


# ---------------------------------------------------------------- sending

def _deliver(tokens, title, body, data=None, tag=None, channel_id=None, ttl=None):
    """Blocking: send, and delete from the DB the tokens FCM reports as 'dead' (app uninstalled / token changed)."""
    res = rider_push.send_to_tokens(tokens, title, body, data=data, tag=tag, channel_id=channel_id, ttl=ttl)
    logger.info('Customer push: sent=%s failed=%s dead=%s', res['sent'], res['failed'], len(res['dead']))
    if res['dead']:
        from .models import CustomerPushToken
        CustomerPushToken.objects.filter(token__in=res['dead']).delete()
    return res


def push_async(tokens, title, body, data=None, tag=None, channel_id=None, ttl=None):
    """Send in a background thread (so it does not block the request / transaction)."""
    tokens = list(tokens or [])
    if not tokens or not is_configured():
        return

    def _run():
        try:
            _deliver(tokens, title, body, data, tag, channel_id, ttl)
        except Exception:
            logger.exception('Customer push thread failed')
        finally:
            from django.db import connection
            connection.close()

    threading.Thread(target=_run, name='customer-push', daemon=True).start()


def notify_customer(customer, title, body, data=None, *, channel=ORDER_CHANNEL, tag=None, ttl=None):
    """Push to all of this customer's phones (non-blocking) + an entry in the app inbox.
    Returns: how many phones were pushed (0 = nothing was sent; an inbox entry may still be created).

    `customer`: Customer / CustomerProfile / customer id. Never raises.
    `channel`: ORDER_CHANNEL (order status) ya OFFERS_CHANNEL (naya coupon / offer).
    If the customer turned that kind of alert off in prefs, no push is sent (offers off: no inbox entry either).
    """
    try:
        order_on, offers_on = prefs_for(customer)
        wanted = offers_on if channel == OFFERS_CHANNEL else order_on
        if channel == OFFERS_CHANNEL and not offers_on:
            return 0
        record_inbox(customer, title, body, data, channel)
        if not wanted:
            return 0
        if not is_configured():
            return 0
        tokens = tokens_for(customer)
        if not tokens:
            return 0
        push_async(tokens, title, body, data=data, tag=tag, channel_id=channel,
                   ttl=ttl or (TTL_OFFER if channel == OFFERS_CHANNEL else TTL_ORDER))
        return len(tokens)
    except Exception:
        logger.exception('notify_customer failed')
        return 0


def _on_commit(fn):
    """If a transaction is running, after commit; otherwise immediately. fn must have its own try/except."""
    transaction.on_commit(fn)


def _first_time(key, seconds=DEDUPE_SECONDS):
    """True = this is the first time (within this period). If the cache is broken, False: better to miss one alert than to spam."""
    try:
        return bool(cache.add(key, 1, seconds))
    except Exception:
        logger.exception('customer_push dedupe cache error')
        return False


# ---------------------------------------------------------------- order events

def _messages(event, order, store, extra):
    """(title, body) in English. `store` can be empty (the shop's own order)."""
    no = order.order_no
    shop = store or 'Store'
    if event == 'order_accepted':
        mins = getattr(order, 'prep_minutes', None)
        body = f'{shop} has accepted your order.'
        if mins:
            body += f' It will be ready in about {mins} minutes.'
        return f'✅ Order #{no} accepted', body
    if event == 'order_rejected':
        reason = (order.reject_reason or '').strip()
        body = f'{shop} could not accept this order.'
        if reason:
            body += f' Reason: {reason}'
        return f'❌ Order #{no} not accepted', body
    if event == 'order_cancelled':
        return f'❌ Order #{no} cancelled', 'Your order has been cancelled.'
    if event == 'order_ready':
        if extra.get('pickup'):
            return f'📦 Order #{no} is ready', f'Please pick up your order from {shop}.'
        return f'📦 Order #{no} is ready', f'{shop} has prepared your order. A rider will pick it up soon.'
    if event == 'rider_assigned':
        rider = extra.get('rider_name') or 'Rider'
        return '🏍️ Rider assigned', f'{rider} is on the way to pick up your Order #{no}.'
    if event == 'order_on_the_way':
        return '🛵 Order is on the way', f'Your Order #{no} is coming to you. Track it in the app.'
    if event == 'order_delivered':
        return f'🎉 Order #{no} delivered', 'Your order has been delivered. Thank you for shopping with us!'
    return None


def _pin_line(order, event):
    """Delivery PIN on ho to in notifications ke sath PIN ki line."""
    if event not in ('order_accepted', 'order_ready', 'order_on_the_way'):
        return ''
    from .customer import delivery_pin
    return delivery_pin.notify_line(order)


def notify_order_event(order_id, event, *, dedupe_extra=''):
    """Push to the order's customer for this event (after commit, once per event).

    event: order_accepted | order_rejected | order_cancelled | order_ready | rider_assigned |
           order_on_the_way | order_delivered
    The order is re-read from the DB (fresh data); even if the status has changed in the meantime, the message
    follows the event. Never raises.
    """
    def _go():
        try:
            from .models import DeliveryInfo, SaleOrder
            order = SaleOrder.objects.select_related('customer').filter(pk=order_id).first()
            if not order or not order.customer_id:
                return
            # NOTE (C16): an inbox entry must be created even without FCM config / a token - so there is no
            # is_configured() / tokens early return here; notify_customer decides about the push.
            if not _first_time(f'cpush:{order_id}:{event}:{dedupe_extra}'):
                return
            store = ''
            if order.vendor_id:
                from .customer.store_orders import store_name
                store = store_name(order.vendor_id) or ''
            extra = {}
            di = DeliveryInfo.objects.select_related('rider').filter(sale_order_id=order_id).first()
            if event == 'order_ready' and di and di.delivery_type == 'customer_pickup':
                extra['pickup'] = True
            if event == 'rider_assigned' and di and di.rider_id:
                extra['rider_name'] = (getattr(di.rider, 'name', '') or '').strip()
            msg = _messages(event, order, store, extra)
            if not msg:
                return
            title, body = msg
            body += _pin_line(order, event)
            notify_customer(
                order.customer_id, title, body,
                data={'type': event, 'order_id': order.pk, 'order_no': order.order_no},
                channel=ORDER_CHANNEL, tag=f'order-{order.pk}')
        except Exception:
            logger.exception('Customer push (%s) failed for order %s', event, order_id)

    try:
        _on_commit(_go)
    except Exception:
        logger.exception('Customer push (%s) could not be queued for order %s', event, order_id)
