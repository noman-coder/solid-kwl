"""Parchi order APIs: customer app aur vendor app."""
from functools import wraps

from django.core.files.uploadedfile import UploadedFile
from django.http import JsonResponse
from PIL import Image

from ..models import ParchiOrder
from . import parchi as engine
from .play_integrity import integrity_required
from .store_orders import store_name
from .views_customer_api import _data, _err, _media_url, customer_api, is_order_verified
from .views_customer_checkout import _address_text, _pick_address
from .views_customer_portal import get_client_ip
from .views_vendor_api import _data as _vendor_data
from .views_vendor_api import vendor_api


def _handle(view):
    @wraps(view)
    def wrapper(*args, **kwargs):
        try:
            return view(*args, **kwargs)
        except engine.ParchiError as exc:
            return JsonResponse({'ok': False, 'error': str(exc), 'message': str(exc), 'code': exc.code},
                                status=exc.status)
    return wrapper


def _bad(message, code='bad_request'):
    raise engine.ParchiError(message, code, 400)


def _id(value):
    try:
        return int(value)
    except (TypeError, ValueError):
        _bad('Parchi nahi mili.')


def _customer_json(p):
    return engine.as_json(p, _media_url, store=store_name(p.vendor_id))


def _vendor_json(p):
    return engine.as_json(p, _media_url, customer=p.customer.name, phone=p.customer.contact_number or '',
                          address=p.address)


def _check_image(f):
    if not isinstance(f, UploadedFile):
        _bad('Parchi ki photo lagayein.', 'no_image')
    if f.size > engine.MAX_IMAGE_BYTES:
        _bad('Photo 5 MB se bari hai.', 'image_too_big')
    try:
        img = Image.open(f)
        kind = img.format
        img.verify()
    except Exception:
        _bad('Ye photo nahi khul saki.', 'bad_image')
    finally:
        f.seek(0)
    ext = {'JPEG': 'jpg', 'PNG': 'png', 'WEBP': 'webp'}.get(kind)
    if not ext:
        _bad('Sirf JPG, PNG ya WEBP photo.', 'bad_image')
    import uuid
    f.name = f'{uuid.uuid4().hex}.{ext}'          # customer ka diya naam istemal nahi karte
    return f


# ---------- customer ----------
@customer_api(['GET'])
@_handle
def customer_list(request, profile):
    rows = ParchiOrder.objects.filter(customer=profile.customer).select_related('order')[:30]
    return JsonResponse({'ok': True, 'enabled': engine.is_enabled(), 'parchis': [_customer_json(p) for p in rows]})


@customer_api(['POST'])
@_handle
def customer_send(request, profile):
    d = request.POST
    addr, bad = _pick_address(profile.customer, d.get('address_id'))
    if bad:
        return bad
    if addr is None:
        _bad('Please add a delivery address first', 'no_address')
    image = _check_image(request.FILES.get('image'))
    text = f'{addr.full_name}, {addr.phone}, {_address_text(addr)}'
    p = engine.send(profile.customer, _id(d.get('vendor_id')), image, (d.get('note') or '').strip(), text)
    return JsonResponse({'ok': True, 'parchi': _customer_json(p)}, status=201)


@customer_api(['POST'])
@_handle
def customer_cancel(request, profile):
    p = engine.cancel(profile.customer, _id(_data(request).get('id')))
    return JsonResponse({'ok': True, 'parchi': _customer_json(p)})


@integrity_required
@customer_api(['POST'])
@_handle
def customer_accept(request, profile):
    if not is_order_verified(profile):
        return _err('Please verify your OTP first', 403, code='otp_required')
    p = engine.accept(profile, _id(_data(request).get('id')), get_client_ip(request))
    return JsonResponse({'ok': True, 'parchi': _customer_json(p)})


# ---------- store ----------
@vendor_api(['GET'])
@_handle
def vendor_list(request, profile):
    rows = (ParchiOrder.objects.filter(vendor=profile.vendor)
            .select_related('customer', 'order').order_by('-id')[:50])
    return JsonResponse({'ok': True, 'enabled': engine.is_enabled(), 'parchis': [_vendor_json(p) for p in rows]})


@vendor_api(['POST'])
@_handle
def vendor_quote(request, profile, pk):
    d = _vendor_data(request)
    p = engine.quote(profile, pk, d.get('items'), d.get('note'))
    return JsonResponse({'ok': True, 'parchi': _vendor_json(p)})


@vendor_api(['POST'])
@_handle
def vendor_reject(request, profile, pk):
    p = engine.reject(profile, pk, _vendor_data(request).get('reason'))
    return JsonResponse({'ok': True, 'parchi': _vendor_json(p)})
