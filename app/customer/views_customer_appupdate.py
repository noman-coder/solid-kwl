"""
Customer Android app - "new version available" check.

    GET api/customer/app-version/?build=21     (guests too; no login needed)

Answer:  {ok, latest_code, latest_version, min_code, message, store_url}

The app compares `latest_code` with its own build number (the number after + in pubspec.yaml). If the server's number is
bigger, the app shows the "New version available - Update now / Later" window. If its own build is below `min_code`, the
window cannot be closed (forced update).

No new table / migration: the values live in the existing System Settings (Admin -> System Settings), keys:
    customer_app_latest_code      e.g. 22          (build number that is LIVE on Google Play)
    customer_app_latest_version   e.g. 1.0.5
    customer_app_min_code         e.g. 0           (builds below this must update; 0 = nobody is forced)
    customer_app_update_message   optional short text shown in the window
    customer_app_store_url        optional; empty = the app's default Google Play page

Easiest way to set them:   python manage.py set_customer_app_version 22 1.0.5
Nothing set (or latest_code 0) = the app shows nothing.
"""
import hmac
import os
import re

from django.http import JsonResponse
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_POST

from ..models import SystemSetting
from .views_customer_api import _rate_hit, customer_api_optional, get_client_ip

KEY_CODE = 'customer_app_latest_code'
KEY_VERSION = 'customer_app_latest_version'
KEY_MIN = 'customer_app_min_code'
KEY_MESSAGE = 'customer_app_update_message'
KEY_URL = 'customer_app_store_url'


def _int(value):
    try:
        return max(0, int(str(value).strip()))
    except (TypeError, ValueError):
        return 0


@customer_api_optional(['GET'])
def api_app_version(request, profile):
    get = SystemSetting.get_value
    url = str(get(KEY_URL, '') or '').strip()
    if not url.lower().startswith('https://'):
        url = ''  # only a normal https link is ever sent to the app
    resp = JsonResponse({
        'ok': True,
        'latest_code': _int(get(KEY_CODE, '0')),
        'latest_version': str(get(KEY_VERSION, '') or '').strip()[:20],
        'min_code': _int(get(KEY_MIN, '0')),
        'message': str(get(KEY_MESSAGE, '') or '').strip()[:200],
        'store_url': url,
    })
    resp['Cache-Control'] = 'no-store'
    return resp


# ---------------------------------------------------------------- set (Termux / script)
#
#   POST api/customer/app-version/set/     header: X-Update-Token: <APP_VERSION_TOKEN>
#        form: code=34  version=1.2.12
#
# The token comes from the APP_VERSION_TOKEN environment variable (GitHub Secret). Unset or shorter than 24
# characters = this endpoint is switched off. min_code / message are never changed here (no forced update).

def _answer(status, **data):
    resp = JsonResponse(data, status=status)
    resp['Cache-Control'] = 'no-store'
    return resp


@csrf_exempt
@require_POST
def api_set_app_version(request):
    secret = os.environ.get('APP_VERSION_TOKEN', '').strip()
    if len(secret) < 24:
        return _answer(503, ok=False, error='APP_VERSION_TOKEN is not set on the server (min 24 characters).')
    if _rate_hit(f'app_version_set:{get_client_ip(request) or ""}', 10, 600):
        return _answer(429, ok=False, error='Too many requests. Try again after 10 minutes.')
    sent = request.META.get('HTTP_X_UPDATE_TOKEN', '').strip()
    if not hmac.compare_digest(sent.encode(), secret.encode()):
        return _answer(403, ok=False, error='Wrong token.')

    code = request.POST.get('code', '').strip()
    version = request.POST.get('version', '').strip()
    if not re.fullmatch(r'[1-9][0-9]{0,8}', code):
        return _answer(400, ok=False, error='code must be a number, e.g. 34')
    if not re.fullmatch(r'[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}', version):
        return _answer(400, ok=False, error='version must look like 1.2.12')

    for key, value, note in (
        (KEY_CODE, code, 'Customer app: newest build number that is live on Google Play'),
        (KEY_VERSION, version, 'Customer app: newest version name, e.g. 1.0.5'),
    ):
        SystemSetting.objects.update_or_create(
            setting_key=key, defaults={'setting_value': value, 'description': note})
    return _answer(200, ok=True, latest_code=int(code), latest_version=version)
