"""
Customer Android app ki JSON API - Phase C15: Profile, addresses, password, account delete.

Endpoints (sab `api/customer/...`, sab LOGIN zaroori - guest ko 401 code=auth):
    GET/POST  profile/                 naam, email, gender, date of birth. Phone yahan nahi badalta (OTP wala kaam, alag phase).
    GET/POST  addresses/               list / naya address. Pehla address khud default.
    PUT/DELETE addresses/<id>/         badlo / hatao (default hataya to sab se naya default ban jata hai).
    POST      addresses/<id>/default/  default banao.
    POST      password/                {current_password, new_password, confirm_password?, push_token?}
                                       Kamyabi par purane SAARE token band (doosre phone logout), is phone ke liye naya token wapas.
    POST      delete-account/          {password, confirm: true}. Web wale hi qaide: password, active order par rok, data saaf.

Logic naya nahi likha, maujooda hi reuse hai:
    views_customer_api : _make_token (password badalne par token ka `pv` badal jata hai -> purane token khud band),
                         _customer_json, is_valid_phone / normalize_phone, password_errors (register jaisi policy)
    views_account_deletion : wipe_customer_account, customer_has_active_orders (web aur app dono ek hi code se)
    views_customer_checkout : _address_json (checkout inhi addresses ko dikhata hai, is liye naya address wahan nazar aata hai)

Rules:
- Sirf apna data: doosre customer ka address -> 404 (`address_not_found`), kabhi nahi chhuta.
- Password badalne / account delete par galat password ki hadd 5 koshish / 10 minute (web jaisi), phir 429.
- Address: naam >= 3 harf, phone sahi (03XXXXXXXXX), address >= 5 harf, shehar zaroori; ek customer ke zyada se zyada 10.
- Default address badalne par `Customer.address` (jo vendor / rider / web dekhte hain) bhi usi se sync - web `update_delivery_address` jaisa.
- Address ke saath lat/lng nahi rakhte (model mein column nahi, "Database: koi nahi"): map pin / GPS `api/customer/location/` se
  profile ki delivery location set karta hai (nazdeeki stores / faasle ke liye).
- Koi migration nahi.
"""
import logging
import re
from datetime import date, datetime

from django.contrib.auth.models import User
from django.core.cache import cache
from django.core.exceptions import ValidationError
from django.core.validators import validate_email
from django.db import transaction
from django.http import JsonResponse

from ..models import Customer, CustomerAddress, CustomerPushToken
from ..utils.password_policy import password_errors
from .views_account_deletion import customer_has_active_orders, wipe_customer_account
from .views_customer_api import _customer_json, _data, _err, _make_token, _s, customer_api
from .views_customer_auth import is_valid_phone, normalize_phone
from .views_customer_checkout import _address_json, _address_text

logger = logging.getLogger(__name__)

MAX_ADDRESSES = 10
MAX_PASSWORD_TRIES = 5
LOCK_SECONDS = 600
ADDRESS_TYPES = ('home', 'office', 'other')
GENDERS = ('male', 'female', 'other')


# ---------------------------------------------------------------- helpers

def _profile_json(profile):
    c = profile.customer
    out = _customer_json(profile)
    out.update({
        'gender': profile.gender or '',
        'date_of_birth': profile.date_of_birth.isoformat() if profile.date_of_birth else '',
        'addresses_count': CustomerAddress.objects.filter(customer=c).count(),
        'location_set': profile.latitude is not None and profile.longitude is not None,
    })
    return out


def _addresses_json(customer):
    return [dict(_address_json(a), alternate_phone=a.alternate_phone or '', state=a.state or '')
            for a in CustomerAddress.objects.filter(customer=customer).order_by('-is_default', '-created_at', '-id')]


def _sync_customer_address(customer):
    """Default address ka text `Customer.address` mein (web update_delivery_address jaisa); koi address na bache to khali."""
    a = (CustomerAddress.objects.filter(customer=customer, is_default=True).first()
         or CustomerAddress.objects.filter(customer=customer).order_by('-created_at', '-id').first())
    if a is not None and not a.is_default:
        a.is_default = True
        a.save()
    Customer.objects.filter(pk=customer.pk).update(address=_address_text(a) if a else None)


def _check_password_tries(profile, scope):
    """(blocked, key, tries). Galat password ki hadd: web delete-account wali (5 / 10 minute)."""
    key = f'customer_{scope}_pw:{profile.user_id}'
    tries = cache.get(key, 0)
    return tries >= MAX_PASSWORD_TRIES, key, tries


def _too_many():
    return _err('Bohat zyada ghalat koshishen. 10 minute baad dobara try karein.', 429, code='rate_limited')


def _validate_address(d, current=None):
    """(clean dict, error_response). Poora address (POST) ya badlao (PUT) dono isi se."""
    def pick(key, limit):
        if key in d:
            return _s(d, key, limit)
        return getattr(current, key, '') if current is not None else ''

    atype = (pick('address_type', 10) or (current.address_type if current else 'home')).lower()
    if atype not in ADDRESS_TYPES:
        return None, _err('Address ki qism ghalat hai.', code='type')
    full_name = pick('full_name', 100)
    phone_raw = pick('phone', 20)
    line1 = pick('address_line_1', 255)
    city = pick('city', 100)
    if len(full_name) < 3:
        return None, _err('Poora naam likhein', code='name')
    if not phone_raw or not is_valid_phone(phone_raw):
        return None, _err('Sahi phone number likhein (03XXXXXXXXX)', code='phone')
    if len(line1) < 5:
        return None, _err('Poora address likhein', code='address')
    if not city:
        return None, _err('Shehar likhein', code='city')
    alt_raw = pick('alternate_phone', 20) or ''
    if alt_raw and not is_valid_phone(alt_raw):
        return None, _err('Doosra phone number sahi likhein (03XXXXXXXXX)', code='alternate_phone')
    postal = pick('postal_code', 10) or ''
    if postal and not re.fullmatch(r'[0-9A-Za-z -]{3,10}', postal):
        return None, _err('Postal code ghalat hai.', code='postal_code')
    return {
        'address_type': atype, 'full_name': full_name, 'phone': normalize_phone(phone_raw),
        'alternate_phone': normalize_phone(alt_raw) if alt_raw else None,
        'address_line_1': line1, 'address_line_2': pick('address_line_2', 255) or None,
        'city': city, 'postal_code': postal or None, 'landmark': pick('landmark', 200) or None,
    }, None


def _address_or_404(profile, pk):
    a = CustomerAddress.objects.filter(pk=pk, customer=profile.customer).first()
    return a, (None if a else _err('Yeh address nahi mila.', 404, code='address_not_found'))


# ---------------------------------------------------------------- profile/

@customer_api(['GET', 'POST'])
def api_profile(request, profile):
    """GET: apni profile. POST: naam / email / gender / date_of_birth badlo (jo bheja wahi badalta hai)."""
    if request.method == 'GET':
        return JsonResponse({'ok': True, 'profile': _profile_json(profile)})

    d = _data(request)
    user, customer = profile.user, profile.customer
    name = _s(d, 'name', 100) if 'name' in d else customer.name
    email = _s(d, 'email', 100).lower() if 'email' in d else (customer.email or '')
    if len(name) < 3:
        return _err('Poora naam likhein', code='name')
    if not email:
        return _err('Email zaroori hai (OTP ke liye)', code='email')
    try:
        validate_email(email)
    except ValidationError:
        return _err('Sahi email likhein', code='email')
    if email != (customer.email or '').lower() and User.objects.filter(email__iexact=email).exclude(pk=user.pk).exists():
        return _err('Yeh email pehle se registered hai.', 409, code='email_exists')

    gender = profile.gender
    if 'gender' in d:
        g = _s(d, 'gender', 10).lower()
        if g and g not in GENDERS:
            return _err('Gender ghalat hai.', code='gender')
        gender = g or None
    dob = profile.date_of_birth
    if 'date_of_birth' in d:
        raw = _s(d, 'date_of_birth', 10)
        if raw:
            try:
                dob = datetime.strptime(raw, '%Y-%m-%d').date()
            except ValueError:
                return _err('Tareekh-e-paidaish sahi likhein (saal-mahina-din).', code='date_of_birth')
            today = date.today()
            if dob > today or dob.year < today.year - 120:
                return _err('Tareekh-e-paidaish sahi likhein.', code='date_of_birth')
        else:
            dob = None

    email_changed = email != (customer.email or '').lower()
    parts = name.split()
    with transaction.atomic():
        Customer.objects.filter(pk=customer.pk).update(name=name, email=email)
        user.first_name, user.last_name, user.email = parts[0][:150], ' '.join(parts[1:])[:150], email
        user.save(update_fields=['first_name', 'last_name', 'email'])
        profile.gender, profile.date_of_birth = gender, dob
        fields = ['gender', 'date_of_birth']
        if email_changed:
            profile.email_verified = False
            fields.append('email_verified')
        profile.save(update_fields=fields)
    profile.customer.refresh_from_db()
    return JsonResponse({'ok': True, 'profile': _profile_json(profile), 'message': 'Profile save ho gayi.'})


# ---------------------------------------------------------------- addresses/

@customer_api(['GET', 'POST'])
def api_addresses(request, profile):
    """GET: addresses (default pehle). POST: naya address (pehla ho ya is_default=true ho to default)."""
    customer = profile.customer
    if request.method == 'GET':
        return JsonResponse({'ok': True, 'addresses': _addresses_json(customer), 'max': MAX_ADDRESSES})

    d = _data(request)
    clean, err = _validate_address(d)
    if err:
        return err
    with transaction.atomic():
        existing = CustomerAddress.objects.select_for_update().filter(customer=customer).count()
        if existing >= MAX_ADDRESSES:
            return _err(f'Zyada se zyada {MAX_ADDRESSES} addresses ho sakte hain. Koi purana hata dein.',
                        409, code='too_many')
        want_default = d.get('is_default') in (True, 'true', 'True', '1', 1, 'on')
        a = CustomerAddress.objects.create(customer=customer, is_default=want_default or existing == 0, **clean)
        if a.is_default:
            _sync_customer_address(customer)
    return JsonResponse({'ok': True, 'address': _address_json(a), 'addresses': _addresses_json(customer),
                         'message': 'Address save ho gaya.'}, status=201)


@customer_api(['PUT', 'POST', 'DELETE'])
def api_address_detail(request, profile, pk):
    """PUT (ya POST): address badlo. DELETE: hatao. Doosre customer ka address 404."""
    customer = profile.customer
    a, err = _address_or_404(profile, pk)
    if err:
        return err

    if request.method == 'DELETE':
        with transaction.atomic():
            was_default = a.is_default
            a.delete()
            if was_default:
                _sync_customer_address(customer)
        return JsonResponse({'ok': True, 'addresses': _addresses_json(customer), 'message': 'Address hata diya.'})

    d = _data(request)
    clean, err = _validate_address(d, current=a)
    if err:
        return err
    with transaction.atomic():
        for k, v in clean.items():
            setattr(a, k, v)
        if d.get('is_default') in (True, 'true', 'True', '1', 1, 'on'):
            a.is_default = True
        a.save()
        if a.is_default:
            _sync_customer_address(customer)
    return JsonResponse({'ok': True, 'address': _address_json(a), 'addresses': _addresses_json(customer),
                         'message': 'Address save ho gaya.'})


@customer_api(['POST'])
def api_address_default(request, profile, pk):
    a, err = _address_or_404(profile, pk)
    if err:
        return err
    with transaction.atomic():
        a.is_default = True
        a.save()
        _sync_customer_address(profile.customer)
    return JsonResponse({'ok': True, 'addresses': _addresses_json(profile.customer),
                         'message': 'Default address badal diya.'})


# ---------------------------------------------------------------- password/

@customer_api(['POST'])
def api_password(request, profile):
    """Password badlo. Kamyabi par purane saare token band (doosre phone dobara login karenge); `token` is phone ke liye naya.
    `push_token` (is phone ka) ke ilawa baqi phones ke push token bhi hat jate hain."""
    user = profile.user
    blocked, key, tries = _check_password_tries(profile, 'change')
    if blocked:
        return _too_many()

    d = _data(request)
    current = d.get('current_password') if isinstance(d.get('current_password'), str) else ''
    new = d.get('new_password') if isinstance(d.get('new_password'), str) else ''
    confirm = d.get('confirm_password')
    if not current or not user.check_password(current):
        cache.set(key, tries + 1, LOCK_SECONDS)
        return _err('Maujooda password ghalat hai.', 400, code='bad_password')
    if confirm is not None and confirm != new:
        return _err('Dono naye password aik jaise likhein.', code='password')
    if new == current:
        return _err('Naya password purane se alag rakhein.', code='password')
    errors = password_errors(new, (profile.customer.name, profile.customer.contact_number, user.email, user.username))
    if errors:
        return _err(errors[0], code='password')

    with transaction.atomic():
        user.set_password(new)
        user.save(update_fields=['password'])
        keep = _s(d, 'push_token', 255)
        qs = CustomerPushToken.objects.filter(customer=profile.customer)
        (qs.exclude(token=keep) if keep else qs).delete()
    cache.delete(key)
    return JsonResponse({'ok': True, 'token': _make_token(profile),
                         'message': 'Password badal gaya. Doosre phones par dobara login karna hoga.'})


# ---------------------------------------------------------------- delete-account/

@customer_api(['POST'])
def api_delete_account(request, profile):
    """Account hamesha ke liye hatao (web jaisa): password + confirm, active order par rok, personal data saaf."""
    user = profile.user
    blocked, key, tries = _check_password_tries(profile, 'delete')
    if blocked:
        return _too_many()

    d = _data(request)
    if d.get('confirm') not in (True, 'true', 'True', '1', 1, 'on'):
        return _err('Account hatane ki tasdeeq karein.', code='confirm')
    password = d.get('password') if isinstance(d.get('password'), str) else ''
    if not password or not user.check_password(password):
        cache.set(key, tries + 1, LOCK_SECONDS)
        return _err('Password ghalat hai. Account nahi hata.', 400, code='bad_password')
    cache.delete(key)

    if customer_has_active_orders(profile.customer):
        return _err('Aap ka order abhi chal raha hai. Deliver ya cancel hone ke baad account hataein.',
                    409, code='active_order')
    try:
        wipe_customer_account(user)
    except Exception:
        logger.exception('Customer app account deletion failed')
        return _err('Kuch masla aa gaya. Account nahi hata. Support se rabta karein.', 500, code='server')
    return JsonResponse({'ok': True, 'message': 'Aap ka account aur zaati data hata diya gaya hai.'})
