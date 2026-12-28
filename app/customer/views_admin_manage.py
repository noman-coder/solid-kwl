"""Admin app: apni permissions (/me/) aur dosre admins ka control (sirf main admin)."""
from django.contrib.auth.models import User
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError
from django.db import IntegrityError, transaction
from django.db.models import Q
from django.http import JsonResponse
from django.views.decorators.csrf import csrf_exempt

from .. import admin_access
from ..admin_guard import from_admin_app
from ..models import AccessLog, AdminAccess, AdminPushToken
from .views_admin_push import _body, _user
from .views_customer_auth import get_client_ip


def _error(msg, status=400):
    return JsonResponse({'error': msg}, status=status)


def _no_store(data):
    resp = JsonResponse(data)
    resp['Cache-Control'] = 'no-store'
    return resp


def me(request):
    user = _user(request)
    if not user:
        return _error('Dobara login karein', 401)
    return _no_store({'main': admin_access.is_main(user), 'features': admin_access.permissions(user)})


def _record(request, user, action, target):
    AccessLog.objects.create(user=user, action=action, module='admin_app', details={'admin': target},
                             ip_address=get_client_ip(request) or '0.0.0.0', is_sensitive=True)


def _listing():
    users = (User.objects.filter(Q(is_superuser=True) | Q(admin_access__isnull=False))
             .select_related('admin_access').order_by('username'))
    admins = []
    for u in users:
        if u.username == admin_access.main_username():
            continue
        row = getattr(u, 'admin_access', None)
        admins.append({'id': u.pk, 'username': u.username, 'superuser': u.is_superuser,
                       'active': u.is_active and not (row and row.blocked),
                       'features': admin_access.permissions(u)})
    catalog = [{'key': k, 'label': label, 'writable': w} for k, label, w in admin_access.FEATURES]
    return {'catalog': catalog, 'admins': admins}


def _password_error(password, user):
    if len(password) < 8:
        return 'Password kam se kam 8 harf ka ho'
    try:
        validate_password(password, user)
    except ValidationError as e:
        return ' '.join(e.messages)
    return ''


@csrf_exempt
def admins(request, pk=0, action=''):
    user = _user(request)
    if not user:
        return _error('Dobara login karein', 401)
    if not admin_access.is_main(user):
        return _error('Sirf main admin ke liye', 403)
    if not action:
        return _no_store(_listing())
    if request.method != 'POST':
        return _error('Ghalat action')
    d = _body(request)

    if action == 'create':
        username = str(d.get('username', '')).strip()
        password = str(d.get('password', ''))
        if not username or len(username) > 150 or ' ' in username:
            return _error('Username bina space ke likhein')
        if username == admin_access.main_username() or User.objects.filter(username__iexact=username).exists():
            return _error('Yeh username pehle se hai')
        problem = _password_error(password, User(username=username))
        if problem:
            return _error(problem)
        superuser = d.get('superuser') is True
        if superuser and not user.check_password(str(d.get('main_password', ''))):
            return _error('Aap ka (main admin) password ghalat hai')
        try:
            with from_admin_app(), transaction.atomic():
                # Aam app admin website ke admin panel mein nahi ja sakta; superuser ja sakta hai
                make = User.objects.create_superuser if superuser else User.objects.create_user
                new = make(username=username, password=password)
                AdminAccess.objects.create(user=new, features=admin_access.clean({}))
        except IntegrityError:
            return _error('Yeh username pehle se hai')
        _record(request, user, 'create superuser' if superuser else 'create admin', username)
        return JsonResponse({'ok': True, 'id': new.pk})

    target = User.objects.filter(Q(is_superuser=True) | Q(admin_access__isnull=False), pk=pk).first()
    if not target or target.username == admin_access.main_username():
        return _error('Admin nahi mila', 404)

    if action == 'promote' and not user.check_password(str(d.get('main_password', ''))):
        return _error('Aap ka (main admin) password ghalat hai')

    with from_admin_app(), transaction.atomic():
        if action == 'reset':
            # superuser: wapas poori ijazat. App wala admin: sab band.
            row = AdminAccess.objects.filter(user=target).first()
            if row and target.is_superuser:
                if row.blocked:
                    row.features = admin_access.clean(
                        {k: {'show': True, 'allow': True} for k in admin_access.KEYS})
                    row.save(update_fields=['features'])
                else:
                    row.delete()
            elif row:
                row.features = admin_access.clean({})
                row.save(update_fields=['features'])
        elif action in ('save', 'block', 'unblock'):
            row, _ = AdminAccess.objects.get_or_create(
                user=target, defaults={'features': admin_access.permissions(target)})
            if action == 'save':
                if not isinstance(d.get('features'), dict):
                    return _error('Permissions nahi mili')
                row.features = admin_access.clean(d['features'])
            else:
                row.blocked = action == 'block'
                if action == 'unblock' and not target.is_active:
                    target.is_active = True
                    target.save(update_fields=['is_active'])
            row.save()
            if row.blocked:
                AdminPushToken.objects.filter(user=target).delete()
        elif action in ('promote', 'demote'):
            # app permissions jaisi hain waisi rehti hain
            AdminAccess.objects.get_or_create(
                user=target, defaults={'features': admin_access.permissions(target)})
            target.is_superuser = target.is_staff = action == 'promote'
            target.save(update_fields=['is_superuser', 'is_staff'])
        elif action == 'password':
            password = str(d.get('password', ''))
            problem = _password_error(password, target)
            if problem:
                return _error(problem)
            target.set_password(password)     # purana app login khud khatam
            target.save(update_fields=['password'])
            AdminPushToken.objects.filter(user=target).delete()
        else:
            return _error('Ghalat action')
        _record(request, user, f'{action} admin', target.username)
    return JsonResponse({'ok': True})
