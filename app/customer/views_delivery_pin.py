"""
Delivery PIN on / off Termux se (pin_enable / pin_disable / pin_status).

    GET  api/system/delivery-pin/                    header: X-Pin-Token
    POST api/system/delivery-pin/  form: state=on|off

Token DELIVERY_PIN_TOKEN (GitHub Secret) se aata hai. Set na ho ya 32 harf se chhota ho to endpoint band.
Ye token sirf yahi ek switch badal sakta hai.
"""
import hmac
import logging
import os

from django.http import JsonResponse
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_http_methods

from . import delivery_pin
from .views_customer_api import _rate_hit, get_client_ip

logger = logging.getLogger(__name__)


def _answer(status, **data):
    resp = JsonResponse(data, status=status)
    resp['Cache-Control'] = 'no-store'
    return resp


@csrf_exempt
@require_http_methods(['GET', 'POST'])
def api_delivery_pin(request):
    secret = os.environ.get('DELIVERY_PIN_TOKEN', '').strip()
    if len(secret) < 32:
        return _answer(503, ok=False, error='DELIVERY_PIN_TOKEN server par set nahi (kam az kam 32 harf).')
    ip = get_client_ip(request) or ''
    if _rate_hit(f'delivery_pin_api:{ip}', 10, 600):
        return _answer(429, ok=False, error='Bohot zyada requests. 10 minute baad koshish karein.')
    sent = request.META.get('HTTP_X_PIN_TOKEN', '').strip()
    if not hmac.compare_digest(sent.encode(), secret.encode()):
        logger.warning('Delivery PIN API: ghalat token, ip=%s', ip)
        return _answer(403, ok=False, error='Ghalat token.')
    if request.method == 'POST':
        state = request.POST.get('state', '')
        if state not in ('on', 'off'):
            return _answer(400, ok=False, error='state on ya off hona chahiye')
        delivery_pin.set_enabled(state == 'on')
        logger.warning('Delivery PIN %s kiya gaya (token API), ip=%s', state, ip)
    return _answer(200, ok=True, enabled=delivery_pin.is_enabled())
