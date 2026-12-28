"""Admin app: security logs (sirf parhne ke liye). Password, OTP, token waghera kabhi nahi bheje jate."""
import re

from axes.models import AccessAttempt, AccessFailureLog, AccessLog as AxesAccessLog
from django.contrib.admin.models import LogEntry
from django.db.models import Q
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.http import require_GET

from ..models import (AccessLog, AISecurityLog, AuditTrail, IPBlacklist, LoginAttempt, OTPAuditLog,
                      SecurityAlert, SessionLog)
from .views_admin_push import _gate

PAGE = 50
SECRET_KEYS = re.compile(r'pass|token|secret|otp|key|code|session|cookie|hash|pin|cvv', re.I)


def _when(t):
    return timezone.localtime(t).strftime('%d-%m-%Y %I:%M %p') if t else '-'


def _safe(data):
    """Dict / list mein se chhupi cheezein mita do."""
    if isinstance(data, dict):
        return {k: '****' if SECRET_KEYS.search(str(k)) else _safe(v) for k, v in data.items()}
    if isinstance(data, list):
        return [_safe(v) for v in data]
    return data


def _note(text):
    """OTP codes aur order tokens chhupao."""
    text = re.sub(r'(Token:\s*)\S+', r'\1****', str(text or ''), flags=re.I)
    return re.sub(r'(?<![\d-])\d{4,8}(?![\d-])', '****', text)


def _name(user):
    return user.username if user else '-'


# key: (naam, queryset, tarteeb, search fields, row banane wala)
LOGS = {
    'login': ('Login attempts', lambda: LoginAttempt.objects.all(), '-attempted_at', ('username', 'ip_address'),
              lambda x: (f'{"✅" if x.is_success else "❌"} {x.username}',
                         f'{_when(x.attempted_at)} | IP {x.ip_address}\n{x.failure_reason or ""}\n{x.user_agent or ""}')),
    'alerts': ('Security alerts', lambda: SecurityAlert.objects.all(), '-created_at', ('title', 'ip_address'),
               lambda x: (f'[{x.severity}] {x.title}',
                          f'{_when(x.created_at)} | IP {x.ip_address or "-"} | {"Hal ho gaya" if x.is_resolved else "Khula"}\n{_note(x.description)}')),
    'access': ('Access log', lambda: AccessLog.objects.select_related('user'), '-created_at',
               ('user__username', 'action', 'module', 'ip_address'),
               lambda x: (f'{_name(x.user)}: {x.action}',
                          f'{_when(x.created_at)} | {x.module} | IP {x.ip_address}\n{_safe(x.details) or ""}')),
    'audit': ('Audit trail', lambda: AuditTrail.objects.select_related('user'), '-timestamp',
              ('user__username', 'model_name'),
              lambda x: (f'{_name(x.user)}: {x.action} {x.model_name} #{x.record_id}',
                         f'{_when(x.timestamp)} | IP {x.ip_address or "-"}\n{_safe(x.changes) or ""}')),
    'website': ('Website admin changes', lambda: LogEntry.objects.select_related('user', 'content_type'), '-action_time',
                ('user__username', 'object_repr'),
                lambda x: (f'{_name(x.user)}: {x.object_repr}',
                           f'{_when(x.action_time)} | {x.content_type or "-"} | '
                           f'{ {1: "Banaya", 2: "Badla", 3: "Delete"}.get(x.action_flag, "-")}')),
    'sessions': ('Sessions', lambda: SessionLog.objects.select_related('user'), '-login_time',
                 ('user__username', 'ip_address'),
                 lambda x: (f'{_name(x.user)} - {"Active" if x.is_active else "Logout"}',
                            f'Login {_when(x.login_time)} | Logout {_when(x.logout_time)}\nIP {x.ip_address}\n{x.user_agent or ""}')),
    'blocked': ('Blocked IPs', lambda: IPBlacklist.objects.all(), '-blocked_at', ('ip_address', 'reason'),
                lambda x: (f'{x.ip_address} - {"Blocked" if x.is_active else "Band"}',
                           f'{_when(x.blocked_at)} | khatam: {_when(x.expires_at)}\n{x.reason}')),
    'otp': ('OTP log', lambda: OTPAuditLog.objects.all(), '-created_at', ('phone', 'ip_address'),
            lambda x: (f'{"✅" if x.success else "❌"} {x.phone} - {x.action}',
                       f'{_when(x.created_at)} | IP {x.ip_address or "-"}\n{_note(x.notes)}')),
    'ai': ('AI security log', lambda: AISecurityLog.objects.all(), '-created_at', ('title', 'ip_address'),
           lambda x: (f'[{x.severity}] {x.title}',
                      f'{_when(x.created_at)} | {x.event_type} | IP {x.ip_address or "-"}\n{_note(x.description)}')),
    'lockouts': ('Lockout attempts', lambda: AccessAttempt.objects.all(), '-attempt_time', ('username', 'ip_address'),
                 lambda x: (f'{x.username or "-"}: {x.failures_since_start} fail',
                            f'{_when(x.attempt_time)} | IP {x.ip_address}')),
    'failures': ('Lockout history', lambda: AccessFailureLog.objects.all(), '-attempt_time', ('username', 'ip_address'),
                 lambda x: (f'{x.username or "-"}{" - LOCKED" if x.locked_out else ""}',
                            f'{_when(x.attempt_time)} | IP {x.ip_address}')),
    'logins': ('Login / logout history', lambda: AxesAccessLog.objects.all(), '-attempt_time', ('username', 'ip_address'),
               lambda x: (x.username or '-',
                          f'Login {_when(x.attempt_time)} | Logout {_when(x.logout_time)} | IP {x.ip_address}')),
}


@require_GET
def security(request):
    _, denied = _gate(request, 'security')
    if denied:
        return denied
    kind = request.GET.get('type') or 'login'
    if kind not in LOGS:
        return JsonResponse({'error': 'Ghalat log'}, status=400)
    _, queryset, order, fields, make = LOGS[kind]
    qs = queryset().order_by(order, '-pk')
    q = request.GET.get('q', '').strip()
    if q:
        match = Q()
        for f in fields:
            match |= Q(**{f'{f}__icontains': q})
        qs = qs.filter(match)
    page = request.GET.get('page', '')
    start = (max(int(page), 1) - 1) * PAGE if page.isdigit() else 0
    items = list(qs[start:start + PAGE + 1])
    rows = [dict(zip(('title', 'sub'), make(x))) for x in items[:PAGE]]
    resp = JsonResponse({'types': [{'key': k, 'label': v[0]} for k, v in LOGS.items()],
                         'rows': rows, 'more': len(items) > PAGE})
    resp['Cache-Control'] = 'no-store'
    return resp
