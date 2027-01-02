"""Admin push app: login (app admin + ADMIN_APP_KEY) aur FCM token register / remove."""
import json
import os

from django.contrib.auth import authenticate
from django.contrib.auth.models import User
from django.core import signing
from django.core.cache import cache
from django.db import transaction
from django.db.models import Count, Q
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_GET, require_POST

from .. import admin_access
from ..admin_push_signals import alert_feature, find_order, order_details
from ..models import AdminNotification, AdminPushToken, DeliveryInfo, LoginAttempt, Product, RiderProfile, SaleOrder, VendorProfile
from . import delivery_pin, rider_cash_service, store_orders
from . import parchi
from .views_rider_portal import TRACK_STATUSES, _assign, rider_balances
from .views_customer_auth import get_client_ip

SALT = 'admin-push-v1'


def _body(request):
    try:
        return dict(json.loads(request.body or '{}'))
    except (ValueError, TypeError):
        return {}


def _log_login(request, user, ok, reason='Admin app'):
    LoginAttempt.objects.create(user=user, username=user.username, ip_address=get_client_ip(request) or '0.0.0.0',
                                user_agent=request.META.get('HTTP_USER_AGENT', '')[:255],
                                is_success=ok, failure_reason=reason)


@csrf_exempt
@require_POST
def login(request):
    d, key = _body(request), os.environ.get('ADMIN_APP_KEY', '')
    lock = f'admin_app_fail:{get_client_ip(request)}'
    if cache.get(lock, 0) >= 5:
        return JsonResponse({'error': '10 minute baad try karein'}, status=429)
    u = authenticate(request, username=d.get('username'), password=d.get('password'))
    if not (key and d.get('key') == key and u and admin_access.is_app_admin(u)):
        cache.set(lock, cache.get(lock, 0) + 1, 600)
        if u:   # ghalat password Django signal khud likhta hai; yeh sahi password, ghalat key / ijazat
            _log_login(request, u, False, 'Admin app: key ghalat ya ijazat nahi')
        return JsonResponse({'error': 'Login ghalat hai'}, status=401)
    _log_login(request, u, True)
    return JsonResponse({'token': signing.dumps([u.pk, u.password[-12:]], salt=SALT)})


def _user(request):
    try:
        pk, pv = signing.loads(request.headers.get('Authorization', '')[7:], salt=SALT, max_age=365 * 86400)
        user = User.objects.get(pk=pk, is_active=True)
        return user if user.password[-12:] == pv and admin_access.is_app_admin(user) else None
    except Exception:
        return None


def _gate(request, feature):
    """(user, None) agar ijazat hai, warna (None, error). GET = show, baqi = allow."""
    user = _user(request)
    if not user:
        return None, JsonResponse({'error': 'Dobara login karein'}, status=401)
    if not admin_access.can(user, feature, write=request.method != 'GET'):
        return None, JsonResponse({'error': 'Aap ko is ki ijazat nahi'}, status=403)
    return user, None


@require_GET
def history(request):
    user, denied = _gate(request, 'alerts')
    if denied:
        return denied
    perms = admin_access.permissions(user)
    rows = [{'title': n.title, 'body': n.body, 'order_id': getattr(find_order(f'{n.title} {n.body}'), 'pk', None),
             'time': timezone.localtime(n.created_at).strftime('%d-%m-%Y %I:%M %p')}
            for n in AdminNotification.objects.filter(user=user)[:100]
            if perms.get(alert_feature(n.title, find_order(f'{n.title} {n.body}')), {}).get('show')]
    resp = JsonResponse({'rows': rows})
    resp['Cache-Control'] = 'no-store'
    return resp


@csrf_exempt
@require_POST
def push_token(request):
    user = _user(request)
    if not user:
        return JsonResponse({'error': 'Dobara login karein'}, status=401)
    d = _body(request)
    token = str(d.get('token', ''))[:255]
    if token and d.get('remove'):
        AdminPushToken.objects.filter(token=token, user=user).delete()
    elif token:
        AdminPushToken.objects.update_or_create(token=token, defaults={'user': user})
    return JsonResponse({'ok': True})


def _can_assign(o, di):
    return o.status == 'ready' and not (di and di.status in ('picked_up', 'in_transit', 'delivered'))


def _order_json(o):
    di = DeliveryInfo.objects.filter(sale_order=o).select_related('rider').first()
    riders = [{'id': r.pk, 'name': f'{r.name} ({"online" if r.is_online else "offline"})'}
              for r in RiderProfile.objects.filter(is_active=True).order_by('-is_online', 'name')] if _can_assign(o, di) else []
    acts = [a for a, (frm, _) in store_orders.ACTIONS.items() if o.vendor_id and o.status in frm]
    text = order_details(o)
    if di and di.rider:
        text += f'\nRider: {di.rider.name} - {di.rider.phone} ({di.status})'
    return JsonResponse({'text': text, 'riders': riders, 'rider': di.rider.phone if di and di.rider else '', 'actions': acts,
                         'customer': o.customer.contact_number or '',
                         'store': (o.vendor.contact_number or '') if o.vendor else ''})


@csrf_exempt
def delivery_pin_setting(request):
    """GET: on hai ya off. POST {enabled: true/false}: badlein. Sirf main admin."""
    user = _user(request)
    if not user:
        return JsonResponse({'error': 'Dobara login karein'}, status=401)
    if not admin_access.is_main(user):
        return JsonResponse({'error': 'Ye setting sirf main admin ke liye hai'}, status=403)
    if request.method == 'POST':
        value = _body(request).get('enabled')
        if not isinstance(value, bool):
            return JsonResponse({'error': 'enabled true ya false bhejein'}, status=400)
        delivery_pin.set_enabled(value, user)
    return JsonResponse({'enabled': delivery_pin.is_enabled()})


@csrf_exempt
def parchi_setting(request):
    """GET: on hai ya off. POST {enabled: true/false}: badlein. Sirf main admin."""
    user = _user(request)
    if not user:
        return JsonResponse({'error': 'Dobara login karein'}, status=401)
    if not admin_access.is_main(user):
        return JsonResponse({'error': 'Ye setting sirf main admin ke liye hai'}, status=403)
    if request.method == 'POST':
        value = _body(request).get('enabled')
        if not isinstance(value, bool):
            return JsonResponse({'error': 'enabled true ya false bhejein'}, status=400)
        parchi.set_enabled(value, user)
    return JsonResponse({'enabled': parchi.is_enabled()})


@csrf_exempt
def order(request, pk, action=''):
    user, denied = _gate(request, 'orders')
    if denied:
        return denied
    o = SaleOrder.objects.select_related('customer', 'vendor').filter(pk=pk).first()
    if not o:
        return JsonResponse({'error': 'Order nahi mila'}, status=404)
    if action == 'assign':
        rider = RiderProfile.objects.filter(pk=str(_body(request).get('reason', '')) or 0, is_active=True).first()
        if request.method != 'POST' or not rider:
            return JsonResponse({'error': 'Rider maujood nahi ya band hai'}, status=400)
        with transaction.atomic():
            o = SaleOrder.objects.select_for_update().get(pk=pk)
            di, _ = DeliveryInfo.objects.select_for_update().get_or_create(sale_order=o)
            if not _can_assign(o, di):
                return JsonResponse({'error': 'Rider sirf Ready order par, pickup se pehle'}, status=400)
            _assign(o, di, rider, user)
            store_orders._notify(rider.user, f'🏍️ Naya order #{o.order_no}', 'Aap ko order diya gaya hai.', '/shop/rider/', 'info')
    elif action:
        if request.method != 'POST' or not o.vendor_id or action not in store_orders.ACTIONS:
            return JsonResponse({'error': 'Yeh action nahi ho sakta'}, status=400)
        try:
            store_orders.apply_vendor_action(o, action, user=user, reason_code='other',
                                             reason_note=str(_body(request).get('reason', '')), skip_pin=True)
        except store_orders.OrderActionError as e:
            return JsonResponse({'error': str(e)}, status=400)
        o.refresh_from_db()
    return _order_json(o)


def _image(request, product):
    try:
        return request.build_absolute_uri(product.image.url) if product.image else ''
    except ValueError:
        return ''


@csrf_exempt
def approvals(request, kind='', pk=0, action=''):
    _, denied = _gate(request, 'approvals')
    if denied:
        return denied
    if not action:
        rows = [{'kind': 'vendor', 'id': v.pk, 'image': '', 'title': f'Vendor: {v.business_name}',
                 'sub': f'{v.vendor.name} | {v.vendor.contact_number} | {v.city or "-"}'}
                for v in VendorProfile.objects.select_related('vendor')
                .filter(is_approved=False, user__is_active=True).order_by('-pk')[:100]]
        rows += [{'kind': 'product', 'id': p.pk, 'image': _image(request, p), 'title': p.name,
                  'sub': f'Rs {p.price} | {p.vendor.name}\n{(p.description or "")[:200]}'}
                 for p in Product.objects.select_related('vendor')
                 .filter(vendor__isnull=False, approval_status='pending').order_by('-pk')[:100]]
        return JsonResponse({'rows': rows})
    if request.method != 'POST' or action not in ('approve', 'reject'):
        return JsonResponse({'error': 'Ghalat action'}, status=400)
    ok = action == 'approve'
    if kind == 'vendor':
        v = VendorProfile.objects.select_related('user').filter(pk=pk, is_approved=False).first()
        if not v or not v.user or v.user.is_staff:
            return JsonResponse({'error': 'Pehle hi ho chuka, refresh karein'}, status=400)
        if ok:
            v.is_approved, v.approved_at = True, timezone.now()
            v.save(update_fields=['is_approved', 'approved_at'])
        else:   # reject = login band (Django admin se wapas khul sakta hai)
            v.user.is_active = False
            v.user.save(update_fields=['is_active'])
            Product.objects.filter(vendor_id=v.vendor_id).update(is_active=False)
    else:
        reason = str(_body(request).get('reason', '')).strip()[:200]
        n = Product.objects.filter(pk=pk, vendor__isnull=False, approval_status='pending').update(
            approval_status='approved' if ok else 'rejected', is_active=ok,
            rejection_reason='' if ok else (reason or 'Admin ne reject kiya'))
        if not n:
            return JsonResponse({'error': 'Pehle hi ho chuka, refresh karein'}, status=400)
    return JsonResponse({'ok': True})


@csrf_exempt
def riders(request, kind='', pk=0, action=''):
    user, denied = _gate(request, 'riders')
    if denied:
        return denied
    if not action:
        out = []
        qs = RiderProfile.objects.annotate(
            busy=Count('deliveries', filter=Q(deliveries__status__in=TRACK_STATUSES))).order_by('-is_active', '-is_online', 'name')
        for r in qs:
            b = rider_balances(r)
            state = ('Online' if r.is_online else 'Offline') if r.is_active else 'Blocked'
            out.append({'id': r.pk, 'name': r.name, 'phone': r.phone, 'active': r.is_active,
                        'sub': f'{state} | {r.vehicle or "-"} | chalu orders: {r.busy}\n'
                               f'Deliveries: {b["deliveries"]} | Cash paas: Rs {b["cash_in_hand"]:,.0f} | Kamai baqi: Rs {b["due"]:,.0f}'})
        cash = [{'id': h.pk, 'title': f'{h.rider.name}: Rs {h.amount:,.0f}', 'sub': h.note or ''}
                for h in rider_cash_service.pending_for_admin()]
        return JsonResponse({'riders': out, 'cash': cash})
    if request.method != 'POST':
        return JsonResponse({'error': 'Ghalat action'}, status=400)
    if kind == 'rider' and action in ('block', 'unblock'):
        data = {'is_active': action == 'unblock'}
        if action == 'block':
            data['is_online'] = False
        RiderProfile.objects.filter(pk=pk).update(**data)
    elif kind == 'cash' and action in ('confirm', 'reject'):
        try:
            if action == 'confirm':
                rider_cash_service.confirm_handover(pk, user)
            else:
                rider_cash_service.reject_handover(pk, user, str(_body(request).get('reason', '')))
        except rider_cash_service.HandoverError as e:
            return JsonResponse({'error': str(e)}, status=400)
    else:
        return JsonResponse({'error': 'Ghalat action'}, status=400)
    return JsonResponse({'ok': True})
