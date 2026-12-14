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
from django.http import JsonResponse

from ..models import SystemSetting
from .views_customer_api import customer_api_optional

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
