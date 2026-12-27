"""Admin push app: login (superuser + ADMIN_APP_KEY) aur FCM token register / remove."""
import json
import os

from django.contrib.auth import authenticate
from django.contrib.auth.models import User
from django.core import signing
from django.core.cache import cache
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_GET, require_POST

from ..models import AdminNotification, AdminPushToken
from .views_customer_auth import get_client_ip

SALT = 'admin-push-v1'


def _body(request):
    try:
        return dict(json.loads(request.body or '{}'))
    except (ValueError, TypeError):
        return {}


@csrf_exempt
@require_POST
def login(request):
    d, key = _body(request), os.environ.get('ADMIN_APP_KEY', '')
    lock = f'admin_app_fail:{get_client_ip(request)}'
    if cache.get(lock, 0) >= 5:
        return JsonResponse({'error': '10 minute baad try karein'}, status=429)
    u = authenticate(request, username=d.get('username'), password=d.get('password'))
    if not (key and d.get('key') == key and u and u.is_superuser):
        cache.set(lock, cache.get(lock, 0) + 1, 600)
        return JsonResponse({'error': 'Login ghalat hai'}, status=401)
    return JsonResponse({'token': signing.dumps([u.pk, u.password[-12:]], salt=SALT)})


def _user(request):
    try:
        pk, pv = signing.loads(request.headers.get('Authorization', '')[7:], salt=SALT, max_age=365 * 86400)
        user = User.objects.get(pk=pk, is_superuser=True, is_active=True)
        return user if user.password[-12:] == pv else None
    except Exception:
        return None


@require_GET
def history(request):
    user = _user(request)
    if not user:
        return JsonResponse({'error': 'Dobara login karein'}, status=401)
    rows = [{'title': n.title, 'body': n.body,
             'time': timezone.localtime(n.created_at).strftime('%d-%m-%Y %I:%M %p')}
            for n in AdminNotification.objects.filter(user=user)[:200]]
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
