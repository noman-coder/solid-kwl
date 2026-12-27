"""Who may use the vendor mobile app. Only the app (api/vendor/...) is limited; the web portal is not.

The list comes from the GitHub secret VENDOR_APP_ALLOWED, comma separated: vendor names or phone numbers.
    VENDOR_APP_ALLOWED = Ali Store, 03001234567, Bilal Traders
Empty list = the app is blocked for every vendor.
"""
from django.conf import settings

MESSAGE = 'Contact with developer'


def paid_only():
    return bool(getattr(settings, 'VENDOR_APP_PAID_ONLY', True))


def _clean(text):
    return ' '.join(str(text or '').split()).casefold()


def _allowed():
    """(names, phones) from the setting."""
    from app.customer.views_customer_auth import normalize_phone
    names, phones = set(), set()
    for item in str(getattr(settings, 'VENDOR_APP_ALLOWED', '') or '').split(','):
        item = item.strip()
        if not item:
            continue
        if item.replace('+', '').replace('-', '').replace(' ', '').isdigit():
            phones.add(normalize_phone(item))
        else:
            names.add(_clean(item))
    return names, phones


def has_access(profile):
    if not paid_only():
        return True
    from app.models import Vendor
    names, phones = _allowed()
    vendor = profile.vendor
    if vendor.contact_number and vendor.contact_number in phones:
        return True
    name = _clean(vendor.name)
    # A name counts only if one vendor has it, so nobody gets in by signing up with a paid vendor's name.
    return name in names and Vendor.objects.filter(name__iexact=vendor.name).count() == 1
