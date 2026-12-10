"""Usage time: web ping endpoint + admin "Usage Time" report.

Report sirf PADHTA hai (permission: view_analytics). Koi purana data change/delete nahi hota.
"""
import csv
from datetime import timedelta

from django.contrib.auth.decorators import login_required
from django.db.models import Count, IntegerField, Max, Q, Sum
from django.db.models.functions import Coalesce
from django.http import HttpResponse, JsonResponse
from django.shortcuts import get_object_or_404, render
from django.utils import timezone
from django.utils.dateparse import parse_date
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_POST

from .security.permissions import perm_required
from .usage_tracking import fmt_duration, record_ping, role_for


@csrf_exempt            # sirf apne hi login user ka waqt barhta hai; is liye CSRF token ki zaroorat nahi
@require_POST
def usage_ping(request):
    user = getattr(request, 'user', None)
    if user is None or not user.is_authenticated:
        return HttpResponse(status=204)
    origin = request.headers.get('Origin', '')
    if origin and origin.split('://', 1)[-1].split('/', 1)[0].lower() != request.get_host().lower():
        return HttpResponse(status=204)          # kisi aur site se aaya ping nahi ginna
    record_ping(user, 'web', role_for(user))
    return HttpResponse(status=204)


PERIODS = {1: 'Aaj', 7: '7 din', 30: '30 din', 90: '90 din'}
ROLE_LABELS = {'customer': 'Customer', 'vendor': 'Vendor', 'rider': 'Rider', 'staff': 'Staff',
               'shareholder': 'Shareholder', 'other': 'Other'}


def _range(request):
    today = timezone.localtime(timezone.now()).date()
    start = parse_date(request.GET.get('from') or '')
    end = parse_date(request.GET.get('to') or '')
    days = None
    if not (start and end):
        try:
            days = int(request.GET.get('days', 1))
        except (TypeError, ValueError):
            days = 1
        if days not in PERIODS:
            days = 1
        start, end = today - timedelta(days=days - 1), today
    if start > end:
        start, end = end, start
    return days, start, end


def _sum(platform):
    return Coalesce(Sum('seconds', filter=Q(platform=platform)), 0, output_field=IntegerField())


@login_required
@perm_required('view_analytics')
def usage_report(request):
    from .models import UserDailyUsage

    days, start, end = _range(request)
    role = request.GET.get('role', '')
    platform = request.GET.get('platform', '')
    q = (request.GET.get('q') or '').strip()

    qs = UserDailyUsage.objects.filter(day__gte=start, day__lte=end)
    if role in ROLE_LABELS:
        qs = qs.filter(role=role)
    if platform in ('app', 'web'):
        qs = qs.filter(platform=platform)
    if q:
        qs = qs.filter(Q(user__username__icontains=q) | Q(user__first_name__icontains=q)
                       | Q(user__last_name__icontains=q) | Q(user__email__icontains=q))

    rows = list(
        qs.values('user_id', 'user__username', 'user__first_name', 'user__last_name', 'role')
        .annotate(app=_sum('app'), web=_sum('web'), total=Sum('seconds'),
                  active_days=Count('day', distinct=True), sessions=Sum('sessions'), last=Max('last_seen'))
        .order_by('-total')[:1000]
    )
    for r in rows:
        name = f"{r['user__first_name'] or ''} {r['user__last_name'] or ''}".strip()
        r['name'] = name or r['user__username']
        r['role_label'] = ROLE_LABELS.get(r['role'], r['role'])
        r['app_f'], r['web_f'], r['total_f'] = fmt_duration(r['app']), fmt_duration(r['web']), fmt_duration(r['total'])
        r['avg_f'] = fmt_duration((r['total'] or 0) // max(1, r['active_days']))
        r['uses'] = 'App + Web' if r['app'] and r['web'] else ('App' if r['app'] else 'Web')

    if request.GET.get('export') == 'csv':
        resp = HttpResponse(content_type='text/csv; charset=utf-8')
        resp['Content-Disposition'] = f'attachment; filename="usage_{start}_{end}.csv"'
        resp.write('\ufeff')
        w = csv.writer(resp)
        w.writerow(['User', 'Username', 'Role', 'Uses', 'App minutes', 'Web minutes', 'Total minutes',
                    'Active days', 'Avg minutes/day', 'Sessions', 'Last seen'])
        for r in rows:
            last = timezone.localtime(r['last']).strftime('%Y-%m-%d %H:%M') if r['last'] else ''
            w.writerow([r['name'], r['user__username'], r['role_label'], r['uses'], round(r['app'] / 60),
                        round(r['web'] / 60), round((r['total'] or 0) / 60), r['active_days'],
                        round((r['total'] or 0) / 60 / max(1, r['active_days'])), r['sessions'], last])
        return resp

    total = sum(r['total'] or 0 for r in rows)
    by_role = []
    for key, label in ROLE_LABELS.items():
        part = [r for r in rows if r['role'] == key]
        if part:
            sec = sum(r['total'] or 0 for r in part)
            by_role.append({'label': label, 'users': len(part), 'time': fmt_duration(sec),
                            'avg': fmt_duration(sec // len(part))})
    ctx = {
        'rows': rows, 'periods': PERIODS, 'days': days, 'start': start, 'end': end,
        'role': role, 'platform': platform, 'q': q, 'roles': ROLE_LABELS,
        'kpi': {
            'users': len(rows),
            'app_users': sum(1 for r in rows if r['app']),
            'web_users': sum(1 for r in rows if r['web']),
            'both_users': sum(1 for r in rows if r['app'] and r['web']),
            'total': fmt_duration(total),
            'app_total': fmt_duration(sum(r['app'] for r in rows)),
            'web_total': fmt_duration(sum(r['web'] for r in rows)),
            'avg': fmt_duration(total // len(rows)) if rows else '0m',
        },
        'by_role': by_role,
        'qs_base': request.GET.urlencode(),
    }
    return render(request, 'system/usage_report.html', ctx)


@login_required
@perm_required('view_analytics')
def usage_user_detail(request, user_id):
    from django.contrib.auth import get_user_model

    from .models import UserDailyUsage

    u = get_object_or_404(get_user_model(), pk=user_id)
    today = timezone.localtime(timezone.now()).date()
    start = today - timedelta(days=29)
    data = {}
    for row in UserDailyUsage.objects.filter(user=u, day__gte=start).order_by('-day'):
        d = data.setdefault(row.day, {'day': row.day, 'app': 0, 'web': 0, 'sessions': 0, 'first': None, 'last': None,
                                      'version': ''})
        d[row.platform] += row.seconds
        d['sessions'] += row.sessions
        d['first'] = min(filter(None, [d['first'], row.first_seen]))
        d['last'] = max(filter(None, [d['last'], row.last_seen]))
        if row.app_version:
            d['version'] = row.app_version
    days = sorted(data.values(), key=lambda x: x['day'], reverse=True)
    for d in days:
        d['app_f'], d['web_f'], d['total_f'] = fmt_duration(d['app']), fmt_duration(d['web']), fmt_duration(d['app'] + d['web'])
    tot_app = sum(d['app'] for d in days)
    tot_web = sum(d['web'] for d in days)
    name = f"{u.first_name} {u.last_name}".strip() or u.username
    last_role = UserDailyUsage.objects.filter(user=u).order_by('-day').values_list('role', flat=True).first()
    return render(request, 'system/usage_user.html', {
        'u': u, 'name': name, 'days': days, 'role_label': ROLE_LABELS.get(last_role or '', '-'),
        'tot_app': fmt_duration(tot_app), 'tot_web': fmt_duration(tot_web),
        'tot_all': fmt_duration(tot_app + tot_web),
        'avg': fmt_duration((tot_app + tot_web) // len(days)) if days else '0m',
    })
