"""
Superuser par sirf main admin ka ikhtiyar (MAIN_ADMIN_USERNAME set ho to).

Web request ke andar:
- superuser banana / kisi ko superuser karna: sirf admin APK (main admin)
- superuser ka username / password / active / staff badalna ya delete: wo khud, ya main admin
- main admin ka account: sirf main admin khud
Server commands (deploy, createsuperuser, shell) par yeh pabandi nahi.
"""
from contextlib import contextmanager
from contextvars import ContextVar

from django.contrib.auth.models import User
from django.core.exceptions import PermissionDenied
from django.db.models.signals import pre_delete, pre_save
from django.dispatch import receiver

from . import admin_access

_request = ContextVar('admin_guard_request', default=None)
_app = ContextVar('admin_guard_app', default=False)
PROTECTED = ('username', 'password', 'is_active', 'is_superuser', 'is_staff')


class AdminGuardMiddleware:
    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        mark = _request.set(request)
        try:
            return self.get_response(request)
        finally:
            _request.reset(mark)


@contextmanager
def from_admin_app():
    """Sirf views_admin_manage istemal kare, main admin check karne ke baad."""
    mark = _app.set(True)
    try:
        yield
    finally:
        _app.reset(mark)


def _guarded():
    return _request.get() is not None and not _app.get() and bool(admin_access.main_username())


def _actor():
    return getattr(_request.get(), 'user', None)


def _check(old, new):
    """old / new: User (old = None matlab naya, new = None matlab delete)."""
    if new and new.is_superuser and not (old and old.is_superuser):
        raise PermissionDenied('Superuser sirf main admin, admin app se bana sakta hai')
    if not old:
        return
    main = old.username == admin_access.main_username()
    if not (old.is_superuser or main):
        return
    if new and all(getattr(old, f) == getattr(new, f) for f in PROTECTED):
        return
    actor = _actor()
    signed_in = bool(actor and actor.is_authenticated)
    if signed_in and admin_access.is_main(actor):
        return
    if signed_in and not main and new and actor.pk == old.pk and new.is_superuser:
        return
    raise PermissionDenied('Is account ko sirf main admin badal sakta hai')


@receiver(pre_save, sender=User, dispatch_uid='admin_guard_save')
def guard_save(sender, instance, raw=False, update_fields=None, **kwargs):
    if raw or not _guarded():
        return
    # Login par Django purane password hash ko naya karta hai (_password None hota hai)
    if update_fields and set(update_fields) == {'password'} and instance._password is None:
        return
    old = User.objects.filter(pk=instance.pk).first() if instance.pk else None
    _check(old, instance)


@receiver(pre_delete, sender=User, dispatch_uid='admin_guard_delete')
def guard_delete(sender, instance, **kwargs):
    if _guarded():
        _check(instance, None)
