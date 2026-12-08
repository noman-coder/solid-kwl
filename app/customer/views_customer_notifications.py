"""
Customer Android app JSON API - Phase C16: Notification inbox, preferences, support (help).

Endpoints (all under `api/customer/...`):
    GET  notifications/?page=&unread=1   inbox (newest first, 20 / page). `unread=1` = unread only. The response also has `unread_count`.   LOGIN
    GET  notifications/unread/           unread count only (for the bell badge, lightweight)                                           LOGIN
    POST notifications/read/             {id} or {ids: [..]} mark as read (own entries only; other people's ids are silently ignored)  LOGIN
    POST notifications/read-all/         mark all as read                                                                              LOGIN
    GET/POST notifications/prefs/        {order_updates, offers} (true/false). POST changes only what was sent.                        LOGIN
    GET  support/?order=<id>             help: WhatsApp link, phone, email, FAQ. Guests can see it too. If a logged-in customer passes
                                         `order`, the response has a prefilled WhatsApp message for that (own) order (support_text).

Inbox entries are created by the server itself: `customer_push.notify_customer` / `notify_order_event` (C2) write to the
inbox together with the push (even without FCM / a token). This module only reads / marks them.

Rules:
- Own inbox only: every query is bound to `customer=profile.customer`; another customer's entry is never shown or changed.
- An inbox entry links an order only if it belongs to this customer (record_inbox checks this).
- Effect of prefs on push: order_updates off -> no order push (the inbox entry stays); offers off -> no offer push
  and no inbox entry (customer_push.notify_customer).
- The WhatsApp link comes from the existing `whatsapp_link.py` (CompanyInfo.contact_number); with no number, `whatsapp_available=false`.
- Migration 0069 (CustomerNotification, CustomerNotificationPrefs).
"""
import logging

from django.http import JsonResponse

from ..models import CompanyInfo, CustomerNotification, CustomerNotificationPrefs, SaleOrder
from .views_customer_api import _data, _err, customer_api, customer_api_optional
from .views_customer_home import _iso
from .views_customer_stores import _page_number
from .whatsapp_link import build_whatsapp_link, support_text, whatsapp_number

logger = logging.getLogger(__name__)

PAGE_SIZE = 20
MAX_READ_IDS = 100

FAQ = [
    ('How do I place an order?',
     'Choose a store or product, add it to your cart, then check out from the Cart: choose your address, delivery and '
     'payment method and tap "Place order".'),
    ('How do I track my order?',
     'Open your order in the Orders tab. When the rider is on the way, the live map and chat are right there.'),
    ('How do I cancel an order?',
     'Open the order in the Orders tab and tap "Cancel order". You can cancel only while the order status still '
     'allows it; otherwise please contact the store.'),
    ('How will I pay?',
     'You can use the payment methods shown at checkout (usually Cash on Delivery).'),
    ('How much is delivery?',
     'Each store can have different charges. Delivery charges are shown clearly in the bill on the Cart and checkout, '
     'along with the free delivery limit.'),
    ('How do I use a coupon?',
     'Enter a coupon code at checkout or choose one from "My coupons". The minimum order and expiry terms are shown on the coupon.'),
    ('I am not getting notifications',
     'Make sure "Order updates" is on in Account > Settings, notifications are allowed for this app in your phone\'s Settings, '
     'and battery saver is not stopping the app. The "Notification help" screen has full details.'),
    ('I forgot my password',
     'On the login screen tap "Forgot password?"; a 6-digit code will arrive on WhatsApp or by email.'),
    ('How do I delete my account?',
     'Go to the Account tab > "Delete account". If an order is in progress, it must be completed first.'),
]


def _item(n):
    return {
        'id': n.pk,
        'kind': n.kind,
        'title': n.title,
        'body': n.body,
        'order_id': n.order_id,
        'order_no': n.order_no or '',
        'is_read': bool(n.is_read),
        'created_at': _iso(n.created_at),
    }


def _unread(customer):
    return CustomerNotification.objects.filter(customer=customer, is_read=False).count()


def _prefs_json(customer):
    row = CustomerNotificationPrefs.objects.filter(customer=customer).first()
    return {'order_updates': True if row is None else bool(row.order_updates),
            'offers': True if row is None else bool(row.offers)}


# ---------------------------------------------------------------- inbox

@customer_api(['GET'])
def api_notifications(request, profile):
    """One page of the inbox. `unread_count` always covers the whole inbox (not the filter)."""
    customer = profile.customer
    qs = CustomerNotification.objects.filter(customer=customer)
    if request.GET.get('unread') == '1':
        qs = qs.filter(is_read=False)
    page = _page_number(request)
    start = (page - 1) * PAGE_SIZE
    rows = list(qs.order_by('-created_at', '-id')[start:start + PAGE_SIZE + 1])
    has_more = len(rows) > PAGE_SIZE
    rows = rows[:PAGE_SIZE]
    return JsonResponse({
        'ok': True,
        'items': [_item(n) for n in rows],
        'page': page,
        'has_more': has_more,
        'unread_count': _unread(customer),
    })


@customer_api(['GET'])
def api_notifications_unread(request, profile):
    return JsonResponse({'ok': True, 'unread': _unread(profile.customer)})


@customer_api(['POST'])
def api_notifications_read(request, profile):
    """{id} or {ids: [..]}: mark own unread entries as read. Wrong ids / other people's ids are silently ignored."""
    d = _data(request)
    raw = d.get('ids') if isinstance(d.get('ids'), list) else [d.get('id')]
    ids = []
    for v in raw[:MAX_READ_IDS]:
        if isinstance(v, bool):
            continue
        try:
            ids.append(int(v))
        except (TypeError, ValueError):
            continue
    if not ids:
        return _err('Which notification? Please send an id.', code='bad_id')
    CustomerNotification.objects.filter(customer=profile.customer, pk__in=ids, is_read=False).update(is_read=True)
    return JsonResponse({'ok': True, 'unread': _unread(profile.customer)})


@customer_api(['POST'])
def api_notifications_read_all(request, profile):
    CustomerNotification.objects.filter(customer=profile.customer, is_read=False).update(is_read=True)
    return JsonResponse({'ok': True, 'unread': 0})


# ---------------------------------------------------------------- preferences

@customer_api(['GET', 'POST'])
def api_notification_prefs(request, profile):
    """GET: current preferences. POST: {order_updates?, offers?} (true / false only); only what was sent is changed."""
    customer = profile.customer
    if request.method == 'GET':
        return JsonResponse({'ok': True, 'prefs': _prefs_json(customer)})
    d = _data(request)
    changes = {}
    for key in ('order_updates', 'offers'):
        if key in d:
            if not isinstance(d.get(key), bool):
                return _err('Please send only on / off (true / false).', code='bad_value')
            changes[key] = d[key]
    if changes:
        CustomerNotificationPrefs.objects.update_or_create(customer=customer, defaults=changes)
    return JsonResponse({'ok': True, 'prefs': _prefs_json(customer)})


# ---------------------------------------------------------------- support

@customer_api_optional(['GET'])
def api_support(request, profile):
    """Help: WhatsApp, phone, email, FAQ. Also for guests (no login or order needed)."""
    company = None
    try:
        company = CompanyInfo.objects.first()
    except Exception:
        logger.exception('support: could not read CompanyInfo')
    wa_url = build_whatsapp_link(company) if company else ''
    order_wa_url = ''
    order_no = ''
    if profile is not None and company is not None:
        try:
            oid = int(request.GET.get('order', ''))
        except (TypeError, ValueError):
            oid = None
        if oid:
            order = SaleOrder.objects.filter(pk=oid, customer=profile.customer).first()   # own order only
            if order is not None:
                order_no = order.order_no
                order_wa_url = build_whatsapp_link(company, support_text(order.order_no))
    return JsonResponse({
        'ok': True,
        'support': {
            'name': (getattr(company, 'name', '') or '') if company else '',
            'phone': (getattr(company, 'contact_number', '') or '') if company else '',
            'email': (getattr(company, 'email', '') or '') if company else '',
            'whatsapp_available': bool(whatsapp_number(company)) if company else False,
            'whatsapp_url': wa_url,
            'order_no': order_no,
            'order_whatsapp_url': order_wa_url,
            'faq': [{'q': q, 'a': a} for q, a in FAQ],
        },
    })
