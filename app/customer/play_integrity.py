"""
Play Integrity: sirf asli Play Store wali, unmodified Customer app server se baat kar sake.

Flow:
  1. App  -> POST /api/customer/integrity/nonce/        server naya nonce deta hai (5 minute, sirf ek dafa chalta hai)
  2. App  -> Google se token leti hai (is nonce ke saath)
  3. App  -> sensitive API (login / register / password reset / order place) ke saath bhejti hai:
               X-Integrity-Nonce: <nonce>      X-Integrity-Token: <token>
  4. Server token Google (decodeIntegrityToken) se kholta hai aur verdict check karta hai.

Mode (environment variable PLAY_INTEGRITY_MODE):
  off      (default) - kuch check nahi (abhi jaisa hi chalta hai)
  monitor  - check hota hai, sirf log mein likhta hai, request KABHI nahi rokta  <- pehle yeh chalayein
  enforce  - verdict ghalat ho to 403 {code: 'integrity'}

Zaroori settings (GitHub Secrets / .env):
  PLAY_INTEGRITY_MODE                       off | monitor | enforce
  PLAY_INTEGRITY_PACKAGE                    default com.khanewal.customer.app
  PLAY_INTEGRITY_SERVICE_ACCOUNT_JSON       service account JSON (ya base64). Na ho to FCM_SERVICE_ACCOUNT_JSON istemal hota hai.
  PLAY_INTEGRITY_NTFY_TOPIC                 (optional) ntfy topic: har check ka natija (verdicts) wahan bhej deta hai
                                            (token / IP nahi bhejta). Khali = kuch nahi bhejta.
Koi migration nahi. Naya pip package nahi (google-auth + requests pehle se hain).
"""
import json
import logging
import os
import secrets
import time
from functools import wraps

from django.core.cache import cache
from django.http import JsonResponse
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_http_methods

logger = logging.getLogger(__name__)

NONCE_TTL = 5 * 60
TOKEN_MAX_AGE_MS = 10 * 60 * 1000
SCOPE = 'https://www.googleapis.com/auth/playintegrity'
_creds = {}


def mode():
    m = (os.environ.get('PLAY_INTEGRITY_MODE') or 'off').strip().lower()
    return m if m in ('off', 'monitor', 'enforce') else 'off'


def package_name():
    return (os.environ.get('PLAY_INTEGRITY_PACKAGE') or 'com.khanewal.customer.app').strip()


def _service_account_info():
    raw = (os.environ.get('PLAY_INTEGRITY_SERVICE_ACCOUNT_JSON') or '').strip()
    if raw:
        try:
            if not raw.startswith('{'):
                import base64
                raw = base64.b64decode(raw).decode('utf-8')
            info = json.loads(raw)
            if info.get('type') == 'service_account':
                return info
        except Exception:
            logger.exception('PLAY_INTEGRITY_SERVICE_ACCOUNT_JSON parh nahi saka.')
        return None
    try:
        from .. import rider_push
        return rider_push._service_account()
    except Exception:
        return None


def _session():
    """Google authorized session (service account). None = credentials nahi mile."""
    if 'session' in _creds:
        return _creds['session']
    sess = None
    info = _service_account_info()
    if info:
        try:
            from google.auth.transport.requests import AuthorizedSession
            from google.oauth2 import service_account
            c = service_account.Credentials.from_service_account_info(info, scopes=[SCOPE])
            sess = AuthorizedSession(c)
        except Exception:
            logger.exception('Play Integrity credentials ban nahi sakin.')
    _creds['session'] = sess
    return sess


def _client_ip(request):
    return (request.META.get('HTTP_X_FORWARDED_FOR', '').split(',')[0].strip()
            or request.META.get('REMOTE_ADDR', '') or '')


def issue_nonce():
    n = secrets.token_urlsafe(32)          # URL-safe base64 jaisa, 43 characters
    cache.set(f'pi_nonce:{n}', 1, NONCE_TTL)
    return n


def _consume_nonce(n):
    """Nonce sirf ek dafa. True = sahi aur ab istemal ho gaya."""
    if not n or len(n) > 200:
        return False
    key = f'pi_nonce:{n}'
    if cache.get(key) is None:
        return False
    cache.delete(key)
    return True


def _nonce_bytes(n):
    """Nonce ko bytes mein badalta hai (url-safe / standard base64, padding ho ya na ho, sab chalta hai)."""
    import base64
    t = (n or '').strip().replace('+', '-').replace('/', '_').rstrip('=')
    try:
        return base64.urlsafe_b64decode(t + '=' * (-len(t) % 4))
    except Exception:
        return None


def _nonce_equal(sent, got):
    """Google nonce ko apne andaaz mein (padding / -_ / +/) wapas deta hai, isliye seedha == galat hota hai."""
    if not sent or not got:
        return False
    if sent == got:
        return True
    a, b = _nonce_bytes(sent), _nonce_bytes(got)
    return a is not None and a == b


def _verify_core(token, nonce, info):
    """(ok, reason). Token Google se khol kar verdict dekhta hai. info mein verdicts bharta jata hai (ntfy ke liye)."""
    if not token or not nonce:
        return False, 'token_missing'
    if not _consume_nonce(nonce):
        return False, 'nonce_bad_or_used'
    sess = _session()
    if sess is None:
        return False, 'server_not_configured'
    pkg = package_name()
    try:
        r = sess.post(f'https://playintegrity.googleapis.com/v1/{pkg}:decodeIntegrityToken',
                      json={'integrity_token': token}, timeout=8)
    except Exception:
        logger.exception('Play Integrity decode request fail.')
        return False, 'google_unreachable'
    if r.status_code != 200:
        logger.warning('Play Integrity decode HTTP %s: %s', r.status_code, r.text[:200])
        info['google_error'] = (r.text or '')[:300]
        return False, f'decode_http_{r.status_code}'
    p = (r.json() or {}).get('tokenPayloadExternal') or {}
    req = p.get('requestDetails') or {}
    app = p.get('appIntegrity') or {}
    dev = p.get('deviceIntegrity') or {}
    acc = p.get('accountDetails') or {}
    info.update({
        'app': app.get('appRecognitionVerdict'),
        'device': ','.join(dev.get('deviceRecognitionVerdict') or []) or '(khali)',
        'licence': acc.get('appLicensingVerdict'),
        'package': req.get('requestPackageName'),
        'version': app.get('versionCode'),
        'cert': ','.join(app.get('certificateSha256Digest') or [])[:64],
    })
    if not _nonce_equal(nonce, req.get('nonce')):
        # nonce ek dafa istemal ho chuka hai, isliye log karna mehfooz hai (diagnosis ke liye)
        info['nonce_sent'] = nonce
        info['nonce_got'] = req.get('nonce')
        return False, 'nonce_mismatch'
    if req.get('requestPackageName') != pkg:
        return False, 'package_mismatch'
    try:
        age = int(time.time() * 1000) - int(req.get('timestampMillis') or 0)
    except (TypeError, ValueError):
        age = TOKEN_MAX_AGE_MS + 1
    if age > TOKEN_MAX_AGE_MS or age < -60_000:
        return False, 'token_old'
    if app.get('appRecognitionVerdict') != 'PLAY_RECOGNIZED':
        return False, 'app_' + str(app.get('appRecognitionVerdict'))
    if 'MEETS_DEVICE_INTEGRITY' not in (dev.get('deviceRecognitionVerdict') or []):
        return False, 'device_not_ok'
    if acc.get('appLicensingVerdict') != 'LICENSED':
        return False, 'licence_' + str(acc.get('appLicensingVerdict'))
    return True, 'ok'


def _ntfy(title, text, priority='default', tags=''):
    """ntfy par natija bhejta hai (background thread, request ko kabhi nahi rokta, galti chupa leta hai)."""
    topic = (os.environ.get('PLAY_INTEGRITY_NTFY_TOPIC') or '').strip()
    if not topic:
        return

    def _send():
        try:
            import requests
            requests.post('https://ntfy.sh/' + topic, data=text.encode('utf-8'), timeout=6,
                          headers={'Title': title, 'Priority': priority, 'Tags': tags})
        except Exception:
            pass
    import threading
    threading.Thread(target=_send, daemon=True).start()


def _report(ok, reason, info):
    lines = [f"mode={mode()}", f"reason={reason}"]
    for k in ('app', 'device', 'licence', 'package', 'version', 'cert', 'google_error', 'nonce_sent', 'nonce_got'):
        if info.get(k) not in (None, ''):
            lines.append(f"{k}={info[k]}")
    _ntfy('Play Integrity ' + ('OK' if ok else 'FAIL'), '\n'.join(lines),
          priority='default' if ok else 'high', tags='white_check_mark' if ok else 'x')


def verify(token, nonce):
    """(ok, reason). Natija (verdicts) PLAY_INTEGRITY_NTFY_TOPIC par bhi jata hai."""
    info = {}
    try:
        ok, reason = _verify_core(token, nonce, info)
    except Exception:
        logger.exception('Play Integrity verify crash.')
        ok, reason = False, 'server_error'
    _report(ok, reason, info)
    return ok, reason


def integrity_required(view):
    """Sensitive endpoint par lagayein (sab se upar wala decorator)."""
    @wraps(view)
    def wrapper(request, *a, **kw):
        m = mode()
        if m == 'off':
            return view(request, *a, **kw)
        ok, reason = verify(request.META.get('HTTP_X_INTEGRITY_TOKEN', ''),
                            request.META.get('HTTP_X_INTEGRITY_NONCE', ''))
        if not ok:
            logger.warning('PLAY_INTEGRITY %s path=%s reason=%s ip=%s', m.upper(), request.path, reason,
                           _client_ip(request))
            if m == 'enforce':
                msg = 'This app must be the genuine version installed from Google Play.'
                resp = JsonResponse({'ok': False, 'error': msg, 'message': msg, 'code': 'integrity'}, status=403)
                resp['Cache-Control'] = 'no-store'
                return resp
        return view(request, *a, **kw)
    return wrapper


@csrf_exempt
@require_http_methods(['POST'])
def api_integrity_nonce(request):
    """Naya nonce. Guest ke liye bhi (login se pehle chahiye). IP par hadd: 30 / 5 minute."""
    key = f'pi_nonce_rl:{_client_ip(request)}'
    cache.add(key, 0, 300)
    try:
        n = cache.incr(key)
    except ValueError:
        cache.set(key, 1, 300)
        n = 1
    if n > 30:
        resp = JsonResponse({'ok': False, 'error': 'Too many requests', 'message': 'Too many requests',
                             'code': 'rate_limited'}, status=429)
        resp['Retry-After'] = '300'
        return resp
    resp = JsonResponse({'ok': True, 'nonce': issue_nonce(), 'mode': mode()})
    resp['Cache-Control'] = 'no-store'
    return resp
