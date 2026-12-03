"""
Customer Android app ki JSON API - Phase C16: Notification inbox, preferences, support (madad).

Endpoints (sab `api/customer/...`):
    GET  notifications/?page=&unread=1   inbox (nayi pehle, 20 / page). `unread=1` = sirf na-parhi. Jawab mein `unread_count` bhi.   LOGIN
    GET  notifications/unread/           sirf na-parhi ginti (bell ke badge ke liye, halka)                                           LOGIN
    POST notifications/read/             {id} ya {ids: [..]} parha hua nishan lagao (apni hi entries; doosre ki id chup-chap nazar-andaz)  LOGIN
    POST notifications/read-all/         sab parhi hui                                                                                 LOGIN
    GET/POST notifications/prefs/        {order_updates, offers} (true/false). POST mein jo bheja wahi badalta hai.                    LOGIN
    GET  support/?order=<id>             madad: WhatsApp link, phone, email, FAQ. Guest bhi dekh sakta hai. Login customer `order`
                                         de to us (apne) order ka pehle se likha WhatsApp message (support_text).

Inbox ki entries server khud banata hai: `customer_push.notify_customer` / `notify_order_event` (C2) push ke saath inbox mein
bhi likhte hain (FCM na ho / token na ho tab bhi). Yahan sirf parhna / nishan lagana hai.

Rules:
- Sirf apni inbox: har query `customer=profile.customer` se bandhi hai; doosre ki entry kabhi nahi dikhti / badalti.
- Inbox ki entry mein order sirf tab jab wo isi customer ka ho (record_inbox ye check karta hai).
- Prefs ka asar push par: order_updates band -> order ki push nahi (inbox mein entry rehti hai); offers band -> offer ki push
  aur inbox entry dono nahi (customer_push.notify_customer).
- WhatsApp link maujooda `whatsapp_link.py` se (CompanyInfo.contact_number); number na ho to `whatsapp_available=false`.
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
    ('Order kaise karein?',
     'Store ya product chunein, cart mein dalein, phir Cart se checkout karein: pata, delivery aur payment chun kar '
     '"Order karein" dabayein.'),
    ('Order kahan tak pahuncha, kaise dekhein?',
     'Orders tab mein apna order kholein. Rider raste mein ho to live map aur chat wahin milta hai.'),
    ('Order cancel kaise karein?',
     'Orders tab mein order kholein aur "Cancel" dabayein. Cancel sirf tab hota hai jab tak order ka status '
     'cancel hone ki ijazat de; warna store se rabta karein.'),
    ('Payment kaise hogi?',
     'Checkout par jo payment ke tareeqe dikhte hain wahi chalte hain (aam taur par Cash on Delivery).'),
    ('Delivery charges kitne hain?',
     'Har store ke charges alag ho sakte hain. Cart aur checkout par bill mein delivery charges saaf likhe hote hain, '
     'aur free delivery ki hadd bhi.'),
    ('Coupon kaise lagayein?',
     'Checkout par coupon code likhein ya "Mere coupons" se chunein. Min order aur expiry ki shart coupon par likhi hoti hai.'),
    ('Notification nahi aa rahi',
     'Account > Settings mein "Order updates" on hon, phone ki Settings mein is app ki notification ijazat on ho, '
     'aur battery saver app ko band na kare. "Notification madad" screen mein poori tafseel hai.'),
    ('Password bhool gaya',
     'Login screen par "Password bhool gaye" dabayein; 6-digit code WhatsApp ya email par aayega.'),
    ('Account kaise hataun?',
     'Account tab > "Account hatayein". Koi order chal raha ho to pehle wo mukammal hona chahiye.'),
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
    """Inbox ka ek page. `unread_count` hamesha poori inbox ka (filter ka nahi)."""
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
    """{id} ya {ids: [..]}: apni na-parhi entries parhi hui. Ghalat / doosre ki id chup-chap nazar-andaz."""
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
        return _err('Kaun si notification? id bhejein.', code='bad_id')
    CustomerNotification.objects.filter(customer=profile.customer, pk__in=ids, is_read=False).update(is_read=True)
    return JsonResponse({'ok': True, 'unread': _unread(profile.customer)})


@customer_api(['POST'])
def api_notifications_read_all(request, profile):
    CustomerNotification.objects.filter(customer=profile.customer, is_read=False).update(is_read=True)
    return JsonResponse({'ok': True, 'unread': 0})


# ---------------------------------------------------------------- preferences

@customer_api(['GET', 'POST'])
def api_notification_prefs(request, profile):
    """GET: abhi ki pasand. POST: {order_updates?, offers?} (sirf true / false); jo bheja wahi badalta hai."""
    customer = profile.customer
    if request.method == 'GET':
        return JsonResponse({'ok': True, 'prefs': _prefs_json(customer)})
    d = _data(request)
    changes = {}
    for key in ('order_updates', 'offers'):
        if key in d:
            if not isinstance(d.get(key), bool):
                return _err('Sirf on / off (true / false) bhejein.', code='bad_value')
            changes[key] = d[key]
    if changes:
        CustomerNotificationPrefs.objects.update_or_create(customer=customer, defaults=changes)
    return JsonResponse({'ok': True, 'prefs': _prefs_json(customer)})


# ---------------------------------------------------------------- support

@customer_api_optional(['GET'])
def api_support(request, profile):
    """Madad: WhatsApp, phone, email, FAQ. Guest ke liye bhi (login ya order ke baghair)."""
    company = None
    try:
        company = CompanyInfo.objects.first()
    except Exception:
        logger.exception('support: CompanyInfo nahi parh saka')
    wa_url = build_whatsapp_link(company) if company else ''
    order_wa_url = ''
    order_no = ''
    if profile is not None and company is not None:
        try:
            oid = int(request.GET.get('order', ''))
        except (TypeError, ValueError):
            oid = None
        if oid:
            order = SaleOrder.objects.filter(pk=oid, customer=profile.customer).first()   # sirf apna order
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
