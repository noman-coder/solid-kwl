"""
JSON API for the Customer Android app (token login).

Phase C1: foundation - register / login / logout / me, phone OTP (send / verify), forgot + reset password.
          All other customer APIs (home, stores, cart, orders...) are built on the helpers in this file.
          No migration (only existing tables: Customer, CustomerProfile, CustomerAddress, CustomerOTP).
Phase C2: push token (FCM token register/refresh), push tokens removed on logout and password reset.
          New table CustomerPushToken (migration 0065, additive only). Sending is handled by app/customer_push.py.

The logic is the same as the web (views_customer_auth: customer_register / customer_login / send_order_otp /
verify_order_otp, views_password_reset + utils.password_reset), just returned as JSON. Differences:
- The API is stateless (no session), so the token is created with Django signing (salt 'customer-api-v1', 30 days).
  Changing the customer's password invalidates old tokens automatically.
- OTP verify does not auto-place an order here (the web does). After verification the server keeps an
  "order verified" flag in the cache for 30 minutes; checkout (Phase C8) checks it with `is_order_verified(profile)`.

Header:  Authorization: Bearer <token>
Error format is always:  {ok: false, error: '...', message: '...', code: '...'}   (message == error)

Rules:
- Every API returns only the data of that customer (profile.customer). Another customer's order/address/chat is never
  exposed (`owned_order_or_404` / `owned_address_or_404` are below; later phases should use them).
- Login lockout: 5 wrong attempts per phone + IP -> 10 minutes. A blocked (is_active=False) account gets a clear message.
- Passwords / tokens / OTPs are never logged.
"""
from app.img_optimize import cdn_url
import json
import logging
from functools import wraps

from django.conf import settings
from django.contrib.auth import authenticate
from django.contrib.auth.models import User
from django.core import signing
from django.core.cache import cache
from django.core.exceptions import ValidationError
from django.core.validators import validate_email
from django.db import IntegrityError, transaction
from django.http import Http404, JsonResponse
from django.shortcuts import get_object_or_404
from django.utils.timezone import now
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.gzip import gzip_page
from django.views.decorators.http import require_http_methods

from ..models import (Customer, CustomerAddress, CustomerOTP, CustomerProfile, CustomerPushToken,
                      SaleOrder)
from ..utils import password_reset as pr
from ..utils.password_policy import password_errors
from .views_customer_auth import get_client_ip, is_valid_phone, normalize_phone
from .play_integrity import integrity_required

logger = logging.getLogger(__name__)

TOKEN_SALT = 'customer-api-v1'
TOKEN_MAX_AGE = 30 * 24 * 3600

LOGIN_MAX_ATTEMPTS = 5            # same limit as web/vendor
LOGIN_LOCK_SECONDS = 10 * 60
OTP_RESEND_SECONDS = 60           # wait before requesting an OTP again
OTP_VALID_SECONDS = 5 * 60        # CustomerOTP.generate_otp: 5 minutes
ORDER_VERIFIED_SECONDS = 30 * 60  # how long the customer stays verified for orders after OTP verification

BLOCKED_MSG = 'Your account is disabled. Please contact support.'
BAD_LOGIN_MSG = 'Incorrect phone number or password.'
GENERIC_RESET_MSG = ('If this phone number is registered, a 6-digit code has been sent '
                     '(via WhatsApp or email, valid for 5 minutes). Please check your spam folder too.')


# ---------------------------------------------------------------- helpers

def _data(request):
    """Both a JSON body and form data are accepted."""
    ctype = request.META.get('CONTENT_TYPE', '')
    if 'application/json' in ctype:
        try:
            d = json.loads(request.body.decode('utf-8') or '{}')
            return d if isinstance(d, dict) else {}
        except (ValueError, UnicodeDecodeError):
            return {}
    return request.POST


def _err(msg, status=400, code='error', **extra):
    out = {'ok': False, 'error': msg, 'message': msg, 'code': code}
    out.update(extra)
    return JsonResponse(out, status=status)


def _s(d, key, limit):
    """Text field from the body: strings only, stripped, length-limited."""
    v = d.get(key)
    return v.strip()[:limit] if isinstance(v, str) else ''


def _make_token(profile):
    return signing.dumps({'cid': profile.pk, 'pv': (profile.user.password or '')[-12:]}, salt=TOKEN_SALT)


def _profile_from_request(request):
    """CustomerProfile from the Bearer token; None if the token is invalid/expired/outdated, or the account is disabled or a staff user."""
    auth = request.META.get('HTTP_AUTHORIZATION', '')
    if not auth.lower().startswith('bearer '):
        return None
    try:
        payload = signing.loads(auth[7:].strip(), salt=TOKEN_SALT, max_age=TOKEN_MAX_AGE)
    except signing.BadSignature:
        return None
    profile = (CustomerProfile.objects.select_related('user', 'customer')
               .filter(pk=payload.get('cid')).first())
    if not profile or not profile.user or not profile.user.is_active:
        return None
    if profile.user.is_staff or profile.user.is_superuser:
        return None
    if (profile.user.password or '')[-12:] != payload.get('pv'):
        return None          # password changed -> old tokens are invalid
    return profile


def _rate_hit(key, limit, window):
    """Fixed-window counter (cache). True = limit exceeded. limit 0/None = disabled. If the cache fails, requests are not blocked."""
    if not limit:
        return False
    try:
        cache.add(key, 0, window)
        try:
            n = cache.incr(key)
        except ValueError:
            cache.set(key, 1, window)
            n = 1
        return n > limit
    except Exception:
        logger.warning('customer api rate limit cache error', exc_info=True)
        return False


def _secure(resp):
    """Every API response: not cached (it may contain token data) and the browser must not guess the content type."""
    resp['Cache-Control'] = 'no-store'
    resp['X-Content-Type-Options'] = 'nosniff'
    return resp


def _no_store(view):
    @wraps(view)
    def wrapper(*a, **kw):
        return _secure(view(*a, **kw))
    return wrapper


def _run_view(view, request, profile, *args, **kwargs):
    """Run the view; Http404 -> clean JSON 404, any unexpected error -> JSON 500 (the app never receives an HTML page / traceback).

    Only the exception traceback is logged (never the request body / token / password).
    """
    try:
        return view(request, profile, *args, **kwargs)
    except Http404:
        return _err('Not found.', 404, code='not_found')
    except Exception:
        logger.exception('customer api unexpected error (%s)', getattr(view, '__name__', 'view'))
        return _err('Something went wrong. Please try again in a moment.', 500, code='server_error')


def customer_api(methods):
    """csrf_exempt + method check + token check + rate limit + gzip.

    The view receives (request, profile, ...); customer = profile.customer.
    Rate limit: `CUSTOMER_API_RATE_LIMIT` requests / `CUSTOMER_API_RATE_WINDOW` seconds per customer
    (429 + `Retry-After`). Default 240 / 60 sec (setting: CUSTOMER_API_RATE_LIMIT; 0 = disabled).
    """
    def deco(view):
        @csrf_exempt
        @require_http_methods(methods)
        @gzip_page
        @wraps(view)
        def wrapper(request, *args, **kwargs):
            profile = _profile_from_request(request)
            if profile is None:
                return _secure(_err('Please log in again.', 401, code='auth'))
            window = int(getattr(settings, 'CUSTOMER_API_RATE_WINDOW', 60) or 60)
            if _rate_hit(f'customer_api_rl:{profile.pk}', getattr(settings, 'CUSTOMER_API_RATE_LIMIT', 0), window):
                resp = _err('Too many requests. Please wait a moment and try again.', 429, code='rate_limited')
                resp['Retry-After'] = str(window)
                return _secure(resp)
            return _secure(_run_view(view, request, profile, *args, **kwargs))
        return wrapper
    return deco


def customer_api_optional(methods):
    """Guests are allowed too (Phase C4: Home / areas / stores can be browsed without login).

    The view receives (request, profile, ...); for a guest, profile = None.
    If a token is sent but is invalid / expired, return 401 (the app turns the customer into a guest and asks to log in again).
    Rate limit: per customer for logged-in users, per IP for guests.
    """
    def deco(view):
        @csrf_exempt
        @require_http_methods(methods)
        @gzip_page
        @wraps(view)
        def wrapper(request, *args, **kwargs):
            profile = None
            if request.META.get('HTTP_AUTHORIZATION', '').strip():
                profile = _profile_from_request(request)
                if profile is None:
                    return _secure(_err('Please log in again.', 401, code='auth'))
            window = int(getattr(settings, 'CUSTOMER_API_RATE_WINDOW', 60) or 60)
            who = f'c{profile.pk}' if profile else f'ip{get_client_ip(request) or ""}'
            limit = getattr(settings, 'CUSTOMER_API_RATE_LIMIT', 0)
            if _rate_hit(f'customer_api_rl:{who}', limit, window):
                resp = _err('Too many requests. Please wait a moment and try again.', 429, code='rate_limited')
                resp['Retry-After'] = str(window)
                return _secure(resp)
            return _secure(_run_view(view, request, profile, *args, **kwargs))
        return wrapper
    return deco


def owned_order_or_404(profile, pk):
    """Only this customer's order; another customer's order -> Http404 (later phases should use this)."""
    return get_object_or_404(SaleOrder, pk=pk, customer=profile.customer)


def owned_address_or_404(profile, pk):
    """Only this customer's address; another customer's -> Http404."""
    return get_object_or_404(CustomerAddress, pk=pk, customer=profile.customer)


def _login_key(phone, ip):
    return f'customer_login_fail:{phone}:{ip}'


def _media_url(f):
    try:
        return cdn_url(f.url, 800) if f else None
    except ValueError:
        return None


def _customer_json(profile):
    c = profile.customer
    addr = (CustomerAddress.objects.filter(customer=c, is_default=True).first()
            or CustomerAddress.objects.filter(customer=c).first())
    return {
        'id': c.pk,
        'code': c.customer_code or '',
        'name': c.name,
        'phone': c.contact_number or '',
        'email': c.email or '',
        'phone_verified': bool(profile.phone_verified),
        'email_verified': bool(profile.email_verified),
        'trusted': bool(profile.should_skip_order_otp()),
        'language': profile.preferred_language or 'en',
        'photo': _media_url(profile.profile_pic),
        'city': addr.city if addr else '',
        'address': addr.address_line_1 if addr else '',
        'member_since': profile.created_at.strftime('%Y-%m-%d') if profile.created_at else '',
    }


# ---- order OTP "verified" flag (checkout, Phase C8, checks it from here)

def order_otp_required(profile):
    """Is an OTP needed for the order? (same rule as the web: not for trusted customers)"""
    return not profile.should_skip_order_otp()


def is_order_verified(profile):
    """OTP has been verified (within 30 minutes) or the customer is trusted."""
    if not order_otp_required(profile):
        return True
    return bool(cache.get(f'customer_order_ok:{profile.pk}'))


def _mark_order_verified(profile):
    cache.set(f'customer_order_ok:{profile.pk}', 1, ORDER_VERIFIED_SECONDS)


def _mask_email(email):
    if '@' not in email:
        return email
    name, domain = email.split('@', 1)
    return f'{name[:2]}***@{domain}'


# ---------------------------------------------------------------- endpoints

@integrity_required
@csrf_exempt
@require_http_methods(['POST'])
@_no_store
def api_register(request):
    """New customer account (same validation as the web `customer_register`). On success the token is returned directly."""
    d = _data(request)
    ip = get_client_ip(request) or ''
    if _rate_hit(f'customer_register_ip:{ip}', getattr(settings, 'CUSTOMER_REGISTER_IP_LIMIT', 20), 3600):
        return _err('Too many attempts. Please try again later.', 429, code='rate_limited')

    accept = d.get('accept_privacy')
    if accept not in (True, 'true', 'True', '1', 1, 'on'):
        return _err('Please accept the Privacy Policy to create an account.', code='privacy')
    full_name = _s(d, 'full_name', 100) or _s(d, 'name', 100)
    phone_raw = _s(d, 'phone', 20)
    email = _s(d, 'email', 100)
    city = _s(d, 'city', 100)
    address = _s(d, 'address', 500)
    password = d.get('password') if isinstance(d.get('password'), str) else ''
    confirm = d.get('confirm_password')

    if len(full_name) < 3:
        return _err('Please enter your full name.', code='name')
    if not phone_raw or not is_valid_phone(phone_raw):
        return _err('Please enter a valid phone number (03XXXXXXXXX).', code='phone')
    if not email:
        return _err('Email is required (for OTP).', code='email')
    try:
        validate_email(email)
    except ValidationError:
        return _err('Please enter a valid email address.', code='email')
    if not city:
        return _err('Please enter your city.', code='city')
    if len(address) < 10:
        return _err('Please enter your full address.', code='address')
    if confirm is not None and confirm != password:
        return _err('The two passwords do not match.', code='password')

    phone = normalize_phone(phone_raw)
    errors = password_errors(password, (full_name, phone, email))
    if errors:
        return _err(errors[0], code='password')
    if Customer.objects.filter(contact_number=phone).exists():
        return _err('This phone number is already registered. Please log in.', 409, code='phone_exists')
    if User.objects.filter(email__iexact=email).exists():
        return _err('This email is already registered.', 409, code='email_exists')

    try:
        with transaction.atomic():
            base = phone.replace('+', '').replace(' ', '')
            username, n = base, 1
            while User.objects.filter(username=username).exists():
                username, n = f'{base}_{n}', n + 1
            parts = full_name.split()
            user = User.objects.create_user(
                username=username, email=email, password=password,
                first_name=parts[0], last_name=' '.join(parts[1:]))
            customer = Customer.objects.create(
                name=full_name, contact_number=phone, email=email,
                address=f'{address}, {city}', customer_code=f'CUS-{user.id:05d}')
            profile = CustomerProfile.objects.create(
                customer=customer, user=user, phone_verified=False, email_verified=True, last_login_at=now())
            CustomerAddress.objects.create(
                customer=customer, address_type='home', full_name=full_name, phone=phone,
                address_line_1=address, city=city, is_default=True)
    except IntegrityError:
        logger.warning('customer api register integrity error', exc_info=True)
        return _err('This phone number or email is already registered.', 409, code='phone_exists')

    profile = CustomerProfile.objects.select_related('user', 'customer').get(pk=profile.pk)
    return JsonResponse({'ok': True, 'token': _make_token(profile), 'customer': _customer_json(profile),
                         'message': f'Welcome, {customer.name}!'}, status=201)


@integrity_required
@csrf_exempt
@require_http_methods(['POST'])
@_no_store
def api_login(request):
    d = _data(request)
    phone_raw = _s(d, 'phone', 20)
    password = d.get('password') or ''
    if not phone_raw or not password or not isinstance(password, str):
        return _err('Please enter both phone number and password.')
    if not is_valid_phone(phone_raw):
        return _err('Please enter a valid phone number (03XXXXXXXXX).', code='phone')

    ip = get_client_ip(request) or ''
    if _rate_hit(f'customer_login_ip:{ip}', getattr(settings, 'CUSTOMER_LOGIN_IP_LIMIT', 60),
                 int(getattr(settings, 'CUSTOMER_LOGIN_IP_WINDOW', 300) or 300)):
        return _err('Too many attempts. Please try again later.', 429, code='locked')
    phone = normalize_phone(phone_raw)
    key = _login_key(phone, ip)
    if cache.get(key, 0) >= LOGIN_MAX_ATTEMPTS:
        return _err('Too many attempts. Please try again in 10 minutes.', 429, code='locked')

    profile = (CustomerProfile.objects.select_related('user', 'customer')
               .filter(customer__contact_number=phone).first())
    user = profile.user if profile else None
    if user and (user.is_staff or user.is_superuser):
        user = None                                   # admin accounts can never log in through this route
    authed = authenticate(request, username=user.username, password=password) if user else None
    if not authed:
        if user and not user.is_active and user.check_password(password):
            return _err(BLOCKED_MSG, 403, code='blocked')   # correct password but account disabled: the attempt is not counted
        cache.set(key, cache.get(key, 0) + 1, LOGIN_LOCK_SECONDS)
        return _err(BAD_LOGIN_MSG, 401, code='bad_login')

    cache.delete(key)
    profile.last_login_at = now()
    profile.save(update_fields=['last_login_at'])
    return JsonResponse({'ok': True, 'token': _make_token(profile), 'customer': _customer_json(profile)})


@customer_api(['POST'])
def api_logout(request, profile):
    """The token is stateless (the app deletes its own token). This phone's push token is also removed from the server,
    so the customer's alerts stop arriving on this phone after logout.

    Body (optional): {push_token}  (or {token}). Only this customer's own token is removed.
    """
    d = _data(request)
    tok = _s(d, 'push_token', 255) or _s(d, 'token', 255)
    if tok:
        CustomerPushToken.objects.filter(customer=profile.customer, token=tok).delete()
    return JsonResponse({'ok': True})


MAX_PUSH_TOKENS = 5     # maximum number of phones per customer


@customer_api(['POST'])
def api_usage_ping(request, profile):
    """Usage time: app screen par khuli ho to har 30 sec ping (UserDailyUsage, platform = app).
    Body (optional): {app_version}. Kabhi error nahi deta - tracking app ko kabhi nahi rokti."""
    from ..usage_tracking import record_ping
    try:
        d = _data(request)
        ver = str(d.get('app_version') or '').strip()[:20] if isinstance(d, dict) else ''
    except Exception:
        ver = ''
    record_ping(profile.user, 'app', 'customer', ver)
    return JsonResponse({'ok': True})


@customer_api(['POST'])
def api_push_token(request, profile):
    """The app registers its FCM token here (after login and whenever the token changes).

    Body: {token, platform?, device?}. A token belongs to one customer only: if another customer logs in on this
    phone, the token moves to the new customer (the old customer will no longer get alerts on this phone).
    Sending it again only refreshes `updated_at` (no new row). A customer can have at most 5 phones:
    the oldest tokens are removed automatically.
    """
    d = _data(request)
    token = _s(d, 'token', 255)
    raw = d.get('token')
    if not isinstance(raw, str) or raw.strip() != token or not (20 <= len(token) <= 255) \
            or any(c.isspace() for c in token):
        return _err('Invalid push token.', code='bad_token')
    platform = _s(d, 'platform', 20) or 'android'
    defaults = {'customer': profile.customer, 'platform': platform}
    device = _s(d, 'device', 100)
    if device:
        defaults['device'] = device
    customer = profile.customer
    with transaction.atomic():
        CustomerPushToken.objects.update_or_create(token=token, defaults=defaults)
        keep = list(CustomerPushToken.objects.filter(customer=customer).order_by('-updated_at', '-pk')
                    .values_list('pk', flat=True)[:MAX_PUSH_TOKENS])
        CustomerPushToken.objects.filter(customer=customer).exclude(pk__in=keep).delete()
    return JsonResponse({'ok': True})


@customer_api(['GET'])
def api_me(request, profile):
    return JsonResponse({'ok': True, 'customer': _customer_json(profile),
                         'order_otp_required': order_otp_required(profile),
                         'order_verified': is_order_verified(profile)})


@customer_api(['POST'])
def api_otp_send(request, profile):
    """Order verification OTP (like the web `send_order_otp`): sent by email. Trusted customers do not need it."""
    customer = profile.customer
    phone = customer.contact_number
    if not phone:
        return _err('Phone number not found.', code='no_phone')
    if not customer.email:
        return _err('Please add an email address to your account first.', code='email_required', requires_email=True)
    if not order_otp_required(profile):
        return JsonResponse({'ok': True, 'skip_otp': True, 'message': 'You do not need an OTP.'})

    if not cache.add(f'customer_otp_cd:{profile.pk}', 1, OTP_RESEND_SECONDS):
        return _err(f'Please wait {OTP_RESEND_SECONDS} seconds before requesting another code.', 429, code='wait',
                    resend_after=OTP_RESEND_SECONDS)
    try:
        otp = CustomerOTP.generate_otp(
            phone=phone, purpose='order', customer_name=customer.name, customer_email=customer.email,
            ip_address=get_client_ip(request), user_agent=request.META.get('HTTP_USER_AGENT', '')[:500])
    except Exception as exc:          # more than 3 requests in 15 minutes (model limit) or an email problem
        cache.delete(f'customer_otp_cd:{profile.pk}')
        logger.warning('customer api otp not sent (customer %s): %s', customer.pk, exc)
        return _err('Too many OTP requests. Please try again in 15 minutes.', 429, code='otp_limit')

    out = {'ok': True, 'skip_otp': False, 'email': _mask_email(customer.email),
           'expires_in': OTP_VALID_SECONDS, 'resend_after': OTP_RESEND_SECONDS}
    if otp.is_sent_to_customer:
        out['message'] = f"OTP sent to {out['email']}."
        out['email_sent'] = True
    else:
        out['message'] = 'The OTP was created but the email could not be sent. Please contact support.'
        out['email_sent'] = False
    return JsonResponse(out)


@customer_api(['POST'])
def api_otp_verify(request, profile):
    """OTP code check (same logic as the web `verify_order_otp`: CustomerOTP.find_and_verify). The order is not placed automatically."""
    d = _data(request)
    code = _s(d, 'code', 6) or _s(d, 'otp_code', 6)
    if not (code.isdigit() and len(code) == 6):
        return _err('Please enter the 6-digit OTP.', code='bad_code')
    phone = profile.customer.contact_number
    if not phone:
        return _err('Phone number not found.', code='no_phone')
    if _rate_hit(f'customer_otp_ver:{profile.pk}', 20, 3600):
        return _err('Too many attempts. Please try again later.', 429, code='rate_limited')

    ok, _otp, msg = CustomerOTP.find_and_verify(phone=phone, code=code, purpose='order')
    if not ok:
        return _err(msg, 400, code='bad_code')
    if not profile.phone_verified:
        profile.phone_verified = True
        profile.save(update_fields=['phone_verified'])
    _mark_order_verified(profile)
    return JsonResponse({'ok': True, 'verified': True, 'valid_minutes': ORDER_VERIFIED_SECONDS // 60,
                         'customer': _customer_json(profile)})


@integrity_required
@csrf_exempt
@require_http_methods(['POST'])
@_no_store
def api_forgot_password(request):
    """Step 1: phone -> code (WhatsApp/email). The response is always the same (whether or not the phone is registered)."""
    d = _data(request)
    phone_raw = _s(d, 'phone', 20)
    if not phone_raw or not is_valid_phone(phone_raw):
        return _err('Please enter a valid phone number (03XXXXXXXXX).', code='phone')
    phone = normalize_phone(phone_raw)
    ip = get_client_ip(request) or ''
    if pr.too_many('fp_req_ip', ip, pr.REQ_PER_IP):
        return _err('Too many attempts. Please try again later.', 429, code='rate_limited')
    pr.bump(f'fp_req_ip:{ip}')

    account = pr.find_account(phone, ('customer',))      # customer accounts only (not vendor numbers)
    if account:
        pr.request_code(account, ip, request.META.get('HTTP_USER_AGENT', ''))
    return JsonResponse({'ok': True, 'message': GENERIC_RESET_MSG, 'resend_after': OTP_RESEND_SECONDS})


@integrity_required
@csrf_exempt
@require_http_methods(['POST'])
@_no_store
def api_reset_password(request):
    """Step 2: phone + 6-digit code + new password. On success all old tokens stop working."""
    d = _data(request)
    phone_raw = _s(d, 'phone', 20)
    if not phone_raw or not is_valid_phone(phone_raw):
        return _err('Please enter a valid phone number (03XXXXXXXXX).', code='phone')
    phone = normalize_phone(phone_raw)
    ip = get_client_ip(request) or ''
    if pr.too_many('fp_ver_ip', ip, pr.VERIFY_PER_IP):
        return _err('Too many attempts. Please try again later.', 429, code='rate_limited')
    pr.bump(f'fp_ver_ip:{ip}')

    password = d.get('password') if isinstance(d.get('password'), str) else ''
    confirm = d.get('confirm_password')
    confirm = confirm if isinstance(confirm, str) else password
    account = pr.find_account(phone, ('customer',))
    if not account:
        return _err('The code is incorrect or has expired.', 400, code='bad_code')
    ok, msg = pr.complete_reset(account, _s(d, 'code', 6), password, confirm, ip)
    if not ok:
        return _err(msg, 400, code='bad_code')
    try:        # old tokens are now invalid: stop push on those phones too (the app sends a new token after logging in again)
        CustomerPushToken.objects.filter(customer__portal_profile__user=account.user).delete()
    except Exception:
        logger.warning('customer api reset: push token cleanup failed', exc_info=True)
    return JsonResponse({'ok': True, 'message': msg})
