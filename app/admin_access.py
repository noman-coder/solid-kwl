"""
Admin APK ke features aur permissions.

Main admin  = sirf wo jis ka username MAIN_ADMIN_USERNAME secret mein ho
              aur jo active superuser ho. Us ke paas hamesha sab kuch hai.
show        = feature app mein nazar aaye aur data parh sake.
allow       = us feature mein tabdeeli kar sake (approve, block, create waghera).
AdminAccess row na ho: superuser ko sab milta hai (purana behaviour), baqi ko kuch nahi.
"""
import os

from django.contrib.auth.models import User
from django.db.models import Q

# (key, naam, mein tabdeeli wale button hain?)
FEATURES = [
    ('dashboard', 'Dashboard', False),
    ('orders', 'Orders', True),
    ('alerts', 'Alerts', False),
    ('approvals', 'Approvals', True),
    ('riders', 'Riders', True),
    ('rider_create', 'Naya rider', True),
    ('payout', 'Rider payout', True),
    ('customers', 'Customers', True),
    ('vendors', 'Vendors', True),
    ('broadcast', 'Broadcast', True),
    ('accounts', 'Vendor hisaab', True),
    ('reports', 'Reports', False),
    ('reviews', 'Reviews', True),
    ('stores', 'Store control', True),
    ('coupons', 'Coupons', True),
    ('banners', 'Banners', True),
    ('delivery', 'Delivery settings', True),
    ('security', 'Security logs', False),
]
KEYS = {k for k, _, _ in FEATURES}


def main_username():
    return os.environ.get('MAIN_ADMIN_USERNAME', '').strip()


def is_main(user):
    name = main_username()
    return bool(name and user and user.is_active and user.is_superuser and user.username == name)


def _row(user):
    from .models import AdminAccess
    return AdminAccess.objects.filter(user=user).first()


def is_app_admin(user):
    """Kya yeh user admin app mein login kar sakta hai?"""
    if not user or not user.is_active:
        return False
    if is_main(user):
        return True
    row = _row(user)
    return not row.blocked if row else user.is_superuser


def clean(features):
    """Sirf jaani hui keys; allow sirf tab jab show bhi ho."""
    features = features if isinstance(features, dict) else {}
    out = {}
    for key, _, writable in FEATURES:
        item = features.get(key)
        item = item if isinstance(item, dict) else {}
        show = item.get('show') is True
        out[key] = {'show': show, 'allow': show and writable and item.get('allow') is True}
    return out


def permissions(user):
    """{key: {'show': bool, 'allow': bool}}"""
    row = None if is_main(user) else _row(user)
    if is_main(user) or (row is None and user.is_superuser):
        return clean({k: {'show': True, 'allow': True} for k in KEYS})
    return clean(row.features if row else {})


def can(user, feature, write=False):
    return bool(permissions(user).get(feature, {}).get('allow' if write else 'show'))


def app_admins():
    """Woh sab jo admin app chala sakte hain (push alerts ke liye)."""
    users = User.objects.filter(Q(is_superuser=True) | Q(admin_access__isnull=False), is_active=True)
    return [u for u in users if is_app_admin(u)]
