"""
Customer Android app JSON API - Phase C10: Live tracking + chat.

Endpoints (all under `api/customer/...`, login required):
    GET  orders/{id}/track/                latest rider location, ETA, store / home markers
    GET  orders/{id}/chat/?after_id=       messages of this order's chat (after_id=0: the last 50)
    POST orders/{id}/chat/send/            {message}
    GET  chat/unread/?order=               unread message count (with order=, only that order's chat)

No new logic was written; this reuses the web code:
    views_customer_portal : order_live_location (the rider is shown only when DeliveryInfo is picked_up / in_transit,
                            a location older than 2 minutes is `stale`), chat_send_message / chat_get_messages /
                            chat_unread_count (ChatConversation / ChatMessage, AI reply when no admin is online,
                            Notification to the admin)
    geo                   : haversine_km (distance)

Differences / things to note:
- The existing chat is customer <-> SUPPORT (admin panel + AI); there is no table / panel for chat with the store or rider.
  So the app has "Chat with support", and talking to the store / rider is done with the call button. Each order has its own
  conversation (`subject` = "Order #<no>") so the admin knows which order is being discussed. No new table / migration.
- Privacy: own order only (another customer's -> 404 JSON). The rider's location and phone are shown only while the order is in progress
  and the rider is on the way; for delivered / cancelled orders `active: false` and no location.
- If the chat is closed (by the admin), the next message starts a new conversation.
- Rate limit: 10 messages / minute (like the web). Messages up to 2000 characters.
- Notification to the admin; the AI / auto reply runs inside try/except (the message is saved even if it fails).
"""
import logging

from django.db import transaction
from django.utils.timezone import now

from ..models import AdminPresence, ChatConversation, ChatMessage, ChatTypingStatus
from .geo import haversine_km
from .views_customer_api import _data, _err, _rate_hit, _s, customer_api
from .views_customer_cart import _int
from .views_customer_orders import (ACTIVE_STATUSES, DELIVERY_ACTIVE, _delivery_of, _mine, _not_found, _ok,
                                    chat_subject)

logger = logging.getLogger(__name__)

STALE_SECONDS = 120            # like the web: a location older than 2 minutes = "location stopped"
DEFAULT_SPEED_KMH = 20.0       # used when the rider has no speed
MIN_MOVING_MPS = 1.5           # below this speed the default speed is used (a stopped rider)
CHAT_PAGE = 50
CHAT_MAX_LEN = 2000
CHAT_RATE_PER_MIN = 10


# ---------------------------------------------------------------- GET orders/{id}/track/

def _pt(lat, lng):
    if lat is None or lng is None:
        return None
    return {'lat': float(lat), 'lng': float(lng)}


@customer_api(['GET'])
def api_order_track(request, profile, pk):
    order = _mine(profile, pk)
    if order is None:
        return _not_found()

    di = _delivery_of(order)
    live = (order.status in ACTIVE_STATUSES and di is not None and di.status in ('picked_up', 'in_transit')
            and getattr(di, 'rider', None) is not None)
    if not live:
        # delivered / cancelled / rider not on the way yet: no location (the app hides the map)
        return _ok({'active': False, 'status': order.status, 'rider': None, 'pos': None, 'store': None,
                    'dest': None, 'eta_min': None, 'distance_km': None, 'stale': False, 'age_sec': None})

    rider = di.rider
    loc = getattr(rider, 'live_location', None)
    vp = None
    if order.vendor_id:
        from ..models import VendorProfile
        vp = VendorProfile.objects.filter(vendor_id=order.vendor_id).first()

    pos = _pt(loc.latitude, loc.longitude) if loc else None
    dest = _pt(profile.latitude, profile.longitude)
    age = None
    stale = True
    if loc:
        age = max(0, int((now() - loc.updated_at).total_seconds()))
        stale = age > STALE_SECONDS

    distance = eta = None
    if pos and dest:
        distance = round(haversine_km(pos['lat'], pos['lng'], dest['lat'], dest['lng']), 1)
        mps = loc.speed_mps or 0
        kmh = mps * 3.6 if mps >= MIN_MOVING_MPS else DEFAULT_SPEED_KMH
        eta = max(1, int(round(distance / max(kmh, 5.0) * 60)))

    return _ok({
        'active': True,
        'status': order.status,
        'rider': {'name': rider.name, 'phone': rider.phone or '', 'vehicle': rider.vehicle or ''},
        'pos': pos,
        'heading': loc.heading if loc else None,
        'age_sec': age,
        'stale': stale,
        'store': (dict(_pt(vp.latitude, vp.longitude) or {}, name=vp.business_name) if vp and _pt(vp.latitude, vp.longitude) else None),
        'dest': dest,
        'distance_km': distance,
        'eta_min': eta,
        'refresh_sec': 12,
    })


# ---------------------------------------------------------------- chat helpers

def _conversation(customer, order, create=False):
    """The newest conversation of this order (even a closed one). create=True: create a new one if none is active."""
    subject = chat_subject(order)
    conv = (ChatConversation.objects.filter(customer=customer, subject=subject).order_by('-id').first())
    if create and (conv is None or conv.status != 'active'):
        conv = ChatConversation.objects.create(customer=customer, status='active', subject=subject,
                                               guest_name=customer.name)
    return conv


def _msg_json(m):
    mine = m.sender_type == 'customer'
    return {
        'id': m.pk,
        'mine': mine,
        'sender': 'customer' if mine else ('support' if m.sender_type == 'admin' else 'bot'),
        'text': m.message,
        'time': m.created_at.isoformat() if m.created_at else None,
        'read': bool(m.is_read),
    }


# ---------------------------------------------------------------- GET orders/{id}/chat/

@customer_api(['GET'])
def api_order_chat(request, profile, pk):
    order = _mine(profile, pk)
    if order is None:
        return _not_found()
    after_id = _int(request.GET.get('after_id'), 0)
    if after_id is None or after_id < 0:
        after_id = 0

    conv = _conversation(profile.customer, order)
    if conv is None:
        return _ok({'conversation_id': None, 'status': 'none', 'messages': [], 'has_more': False,
                    'is_support_typing': False, 'unread': 0})

    if after_id == 0:
        rows = list(conv.messages.order_by('-id')[:CHAT_PAGE + 1])
        has_more = len(rows) > CHAT_PAGE
        rows = list(reversed(rows[:CHAT_PAGE]))
    else:
        rows = list(conv.messages.filter(id__gt=after_id).order_by('id')[:CHAT_PAGE + 1])
        has_more = len(rows) > CHAT_PAGE
        rows = rows[:CHAT_PAGE]

    # support / bot messages that were just shown: mark as read
    unread_ids = [m.pk for m in rows if m.sender_type in ('admin', 'system') and not m.is_read]
    if unread_ids:
        ChatMessage.objects.filter(pk__in=unread_ids).update(is_read=True, read_at=now())
    if conv.customer_unread_count and not has_more:
        ChatConversation.objects.filter(pk=conv.pk).update(customer_unread_count=0)

    typing = ChatTypingStatus.objects.filter(conversation=conv).first()
    return _ok({
        'conversation_id': conv.pk,
        'status': conv.status,
        'messages': [_msg_json(m) for m in rows],
        'has_more': has_more,
        'is_support_typing': bool(typing and typing.is_admin_typing and (now() - typing.updated_at).total_seconds() < 15),
    })


# ---------------------------------------------------------------- POST orders/{id}/chat/send/

def _notify_admins(conv, order, customer, text):
    try:
        from django.contrib.auth.models import User
        from ..models import Notification
        for admin in User.objects.filter(is_staff=True, is_active=True):
            try:
                Notification.send(user=admin, title=f'💬 New Chat: {customer.name} ({chat_subject(order)})',
                                  message=text[:150], notification_type='info', category='system',
                                  link=f'/admin-chat/{conv.pk}/')
            except Exception:
                logger.exception('Chat: admin notification error')
    except Exception:
        logger.exception('Chat: admin notify error')


def _auto_reply(conv, profile, text):
    """Like the web: if no admin is online, an AI reply (or an offline message). Never blocks the message."""
    try:
        if AdminPresence.is_any_admin_live(seconds=60):
            return
    except Exception:
        logger.exception('Chat: admin presence error')
        return
    reply = ''
    try:
        from ..ai.chatbot_engine import CustomerChatbot
        reply = CustomerChatbot(user=profile.user).get_response(text) or ''
    except Exception:
        logger.exception('Chat: AI reply error')
    if not reply:
        reply = ('Thank you! We have received your message. Our team is offline right now; we usually reply '
                 'within 1 hour.')
    try:
        ChatMessage.objects.create(conversation=conv, sender_type='system', message=reply)
        ChatConversation.objects.filter(pk=conv.pk).update(
            last_message_at=now(), last_message_preview=reply[:100],
            customer_unread_count=conv.customer_unread_count + 1)
    except Exception:
        logger.exception('Chat: auto reply save error')


@customer_api(['POST'])
def api_order_chat_send(request, profile, pk):
    order = _mine(profile, pk)
    if order is None:
        return _not_found()
    text = _s(_data(request), 'message', CHAT_MAX_LEN + 1)
    if not text:
        return _err('The message is empty.', 400, code='empty')
    if len(text) > CHAT_MAX_LEN:
        return _err(f'The message is too long (maximum {CHAT_MAX_LEN} characters).', 400, code='too_long')
    if _rate_hit(f'customer_chat_rl:{profile.pk}', CHAT_RATE_PER_MIN, 60):
        return _err('Too many messages. Please wait a minute and try again.', 429, code='rate_limited')

    customer = profile.customer
    with transaction.atomic():
        conv = _conversation(customer, order, create=True)
        conv = ChatConversation.objects.select_for_update().get(pk=conv.pk)
        msg = ChatMessage.objects.create(conversation=conv, sender_type='customer', sender=profile.user, message=text)
        conv.last_message_at = now()
        conv.last_message_preview = text[:100]
        conv.admin_unread_count += 1
        conv.save(update_fields=['last_message_at', 'last_message_preview', 'admin_unread_count'])

    _notify_admins(conv, order, customer, text)
    _auto_reply(conv, profile, text)
    return _ok({'message': _msg_json(msg), 'conversation_id': conv.pk})


# ---------------------------------------------------------------- GET chat/unread/

@customer_api(['GET'])
def api_chat_unread(request, profile):
    qs = ChatMessage.objects.filter(conversation__customer=profile.customer, sender_type__in=('admin', 'system'),
                                    is_read=False)
    raw = request.GET.get('order')
    if raw not in (None, ''):
        order = _mine(profile, _int(raw))
        if order is None:
            return _not_found()
        qs = qs.filter(conversation__subject=chat_subject(order))
    return _ok({'unread': qs.count()})
