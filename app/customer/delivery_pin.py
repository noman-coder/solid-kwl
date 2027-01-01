"""
Delivery PIN: customer ko 4 hindson ka code milta hai; rider ya vendor sahi code daale
tab hi order "Delivered" hota hai. Admin app se on / off hota hai (shuru mein off).

PIN database mein save nahi hota: DJANGO_SECRET_KEY + order id se banta hai, is liye
koi migration nahi. Rider / vendor ko PIN kisi API ya page par nahi bheja jata.
"""
from contextlib import contextmanager
from contextvars import ContextVar

from django.core.cache import cache
from django.core.exceptions import PermissionDenied
from django.db.models.signals import pre_delete, pre_save
from django.dispatch import receiver
from django.utils.crypto import constant_time_compare, salted_hmac

from .. import admin_access, admin_guard
from ..models import SystemSetting

SETTING_KEY = 'delivery_pin_enabled'
MAX_TRIES = 5
LOCK_SECONDS = 10 * 60
# in statuses mein customer ko PIN dikhate hain (store qubool kar chuka, maal abhi pahuncha nahi)
SHOW_STATUSES = ('confirmed', 'processing', 'ready')


def is_enabled():
    return SystemSetting.objects.filter(setting_key=SETTING_KEY, setting_value='true').exists()


_allowed = ContextVar('delivery_pin_write', default=False)


@contextmanager
def _writing():
    mark = _allowed.set(True)
    try:
        yield
    finally:
        _allowed.reset(mark)


@receiver(pre_save, sender=SystemSetting)
@receiver(pre_delete, sender=SystemSetting)
def _only_main_admin(sender, instance, **kwargs):
    """Web se (admin panel, module settings ...) ye line sirf main admin badal sakta hai."""
    request = admin_guard._request.get()
    if request is None or _allowed.get():      # deploy / shell, ya set_enabled()
        return
    keys = {instance.setting_key}
    if instance.pk:                            # naam badal kar bachne ki koshish bhi band
        keys.update(SystemSetting.objects.filter(pk=instance.pk).values_list('setting_key', flat=True))
    if SETTING_KEY in keys and not admin_access.is_main(getattr(request, 'user', None)):
        raise PermissionDenied('Delivery PIN sirf main admin badal sakta hai.')


def set_enabled(on, user=None):
    """Sirf woh views bulayein jo ijazat pehle check kar chuke hon (main admin ya token)."""
    with _writing():
        SystemSetting.objects.update_or_create(setting_key=SETTING_KEY, defaults={
        'setting_value': 'true' if on else 'false',
        'description': 'Delivery PIN (rider / vendor ko customer ka code daalna zaroori)',
        'updated_by': user,
        })


def pin_for(order):
    digest = salted_hmac('delivery-pin', str(order.pk), algorithm='sha256').hexdigest()
    return f'{int(digest[:12], 16) % 10000:04d}'


def required(order):
    """Sirf us order par jis ke customer ka apna account ho (warna usay PIN milega hi nahi)."""
    portal = getattr(order.customer, 'portal_profile', None)
    return bool(getattr(portal, 'user', None)) and is_enabled()


def customer_pin(order):
    """Customer ko dikhane wala PIN, warna ''."""
    if order.status not in SHOW_STATUSES or not required(order):
        return ''
    return pin_for(order)


def notify_line(order):
    if not required(order):
        return ''
    return f'\nDelivery PIN: {pin_for(order)} (share it only after you receive your items)'


def verify(order, entered):
    """Ghalat ho to (code, message); theek ho ya PIN zaroori na ho to None."""
    if not required(order):
        return None
    key = f'delivery-pin-tries:{order.pk}'
    tries = cache.get(key, 0)
    if tries >= MAX_TRIES:
        return ('pin_locked', 'PIN bohot dafa ghalat daala gaya. 10 minute baad koshish karein ya admin se rabta karein.')
    # phone ka keyboard Urdu / Arabic hindse bhi de sakta hai, int() unhein samajhta hai
    text = str(entered or '').strip()
    if not text:
        return ('pin_required', 'Customer se 4 hindson ka Delivery PIN le kar daalein.')
    if len(text) == 4 and text.isdecimal() and constant_time_compare(f'{int(text):04d}', pin_for(order)):
        cache.delete(key)
        return None
    cache.set(key, tries + 1, LOCK_SECONDS)
    return ('pin_wrong', 'PIN ghalat hai. Customer se dobara poochein.')
