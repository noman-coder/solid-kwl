"""Admin app: dashboard, orders, customers, vendors, rider banana / payout, broadcast."""
from decimal import Decimal

from django.contrib.auth.models import User
from django.db import IntegrityError, transaction
from django.db.models import Q
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt

from .. import customer_push, vendor_push
from ..models import (CustomerProfile, Product, RiderProfile, RiderSettlement, SaleOrder,
                      VendorProfile, VendorPushToken)
from ..vendor_commission import commission_percent
from .views_admin_push import _body, _gate
from .views_customer_auth import is_valid_phone, normalize_phone
from .views_rider_portal import _money, rider_balances


def _row(pk, title, sub='', phone='', actions=(), order_id=None):
    return {'id': pk, 'title': str(title), 'sub': sub, 'phone': phone or '',
            'actions': list(actions), 'order_id': order_id}


def _total(o):
    return o.total_after_discount() + o.delivery_fee


def _dashboard():
    today = list(SaleOrder.objects.filter(order_date__date=timezone.localdate()).exclude(status='cancelled')
                 .select_related('vendor').prefetch_related('items'))
    pct = {p.vendor_id: commission_percent(p) for p in VendorProfile.objects.all()}
    commission = sum((o.total_after_discount() * pct.get(o.vendor_id, Decimal(0)) / 100
                      for o in today if o.vendor_id), Decimal(0))
    values = [
        ('Aaj ki sale', f'Rs {sum((_total(o) for o in today), Decimal(0)):,.0f}'),
        ('Aaj ke orders', len(today)),
        ('Aaj ka commission (andaza)', f'Rs {commission:,.0f}'),
        ('Pending orders', SaleOrder.objects.filter(status='pending').count()),
        ('Pending vendors', VendorProfile.objects.filter(is_approved=False, user__is_active=True).count()),
        ('Pending products', Product.objects.filter(vendor__isnull=False, approval_status='pending').count()),
        ('Online riders', RiderProfile.objects.filter(is_active=True, is_online=True).count()),
    ]
    return [_row(0, f'{k}: {v}') for k, v in values]


def _rows(section, q, status):
    if section == 'dashboard':
        return _dashboard()
    if section == 'orders':
        qs = SaleOrder.objects.select_related('customer', 'vendor').order_by('-order_date')
        if status:
            qs = qs.filter(status=status)
        if q:
            qs = qs.filter(Q(order_no__icontains=q) | Q(customer__contact_number__icontains=q)
                           | Q(customer__name__icontains=q))
        return [_row(o.pk, f'{o.order_no} - Rs {_total(o):,.0f}',
                     f'{o.customer.name} | {o.vendor.name if o.vendor else "Main shop"} | {o.get_status_display()}',
                     o.customer.contact_number, order_id=o.pk) for o in qs[:100]]
    if section == 'customers':
        qs = CustomerProfile.objects.select_related('customer', 'user').order_by('-pk')
        if q:
            qs = qs.filter(Q(customer__name__icontains=q) | Q(customer__contact_number__icontains=q))
        return [_row(c.pk, c.customer.name,
                     'Login nahi' if not c.user else 'Active' if c.user.is_active else 'Blocked',
                     c.customer.contact_number,
                     [] if not c.user or c.user.is_staff else ['block' if c.user.is_active else 'unblock'])
                for c in qs[:100]]
    if section == 'vendors':
        qs = VendorProfile.objects.select_related('vendor', 'user').order_by('-pk')
        if q:
            qs = qs.filter(Q(business_name__icontains=q) | Q(vendor__contact_number__icontains=q))
        out = []
        for v in qs[:100]:
            live = v.is_approved and v.user and v.user.is_active
            out.append(_row(v.pk, v.business_name, 'Active' if live else 'Pending / suspended',
                            v.vendor.contact_number, ['suspend' if live else 'activate']))
        return out
    if section == 'payout':
        out = []
        for r in RiderProfile.objects.order_by('name'):
            due = rider_balances(r)['due']
            out.append(_row(r.pk, r.name, f'Baqi kamai: Rs {due:,.0f}', r.phone, ['payout'] if due > 0 else []))
        return out
    return []


def _fail(msg):
    return JsonResponse({'error': msg}, status=400)


@csrf_exempt
def more(request, section, pk=0, action=''):
    user, denied = _gate(request, {'rider': 'rider_create'}.get(section, section))
    if denied:
        return denied
    if not action:
        return JsonResponse({'rows': _rows(section, request.GET.get('q', '').strip(),
                                           request.GET.get('status', ''))})
    if request.method != 'POST':
        return _fail('Ghalat action')
    d = _body(request)
    msg = 'Ho gaya'

    if section == 'customers' and action in ('block', 'unblock'):
        c = CustomerProfile.objects.select_related('user').filter(pk=pk).first()
        if not c or not c.user or c.user.is_staff or hasattr(c.user, 'admin_access'):
            return _fail('Yeh account block nahi ho sakta')
        c.user.is_active = action == 'unblock'
        c.user.save(update_fields=['is_active'])

    elif section == 'vendors' and action in ('suspend', 'activate'):
        v = VendorProfile.objects.select_related('user').filter(pk=pk).first()
        if not v or (v.user and v.user.is_staff):
            return _fail('Vendor nahi mila')
        v.is_approved = action == 'activate'
        if v.is_approved:
            v.approved_at = timezone.now()
            if v.user:
                v.user.is_active = True
                v.user.save(update_fields=['is_active'])
        else:
            Product.objects.filter(vendor_id=v.vendor_id).update(is_active=False)
        v.save(update_fields=['is_approved', 'approved_at'])

    elif section == 'payout' and action == 'payout':
        amount = _money(d.get('amount', ''))
        with transaction.atomic():
            r = RiderProfile.objects.select_for_update().filter(pk=pk).first()
            if not r or not amount or not amount.is_finite() or amount <= 0 or amount > rider_balances(r)['due']:
                return _fail('Raqam sahi nahi ya baqi kamai se zyada hai')
            RiderSettlement.objects.create(rider=r, kind='payout', amount=amount,
                                           note='Admin app', created_by=user)

    elif section == 'rider' and action == 'create':
        name = str(d.get('name', '')).strip()[:100]
        phone_raw = str(d.get('phone', '')).strip()[:20]
        password = str(d.get('password', ''))
        fee = _money(d.get('fee') or '50')
        if not name or not is_valid_phone(phone_raw) or len(password) < 6 or fee is None \
                or not fee.is_finite() or fee < 0:
            return _fail('Naam, sahi phone, fee aur 6+ harf ka password likhein')
        phone = normalize_phone(phone_raw)
        try:
            with transaction.atomic():
                u = User.objects.create_user(username='rider_' + phone.replace('+', ''),
                                             password=password, first_name=name[:30])
                RiderProfile.objects.create(user=u, name=name, phone=phone,
                                            vehicle=str(d.get('vehicle', '')).strip()[:50], per_delivery_fee=fee)
        except IntegrityError:
            return _fail('Is phone ka rider pehle se hai')
        msg = f'Rider ban gaya. Login: {phone}'

    elif section == 'broadcast' and action in ('customers', 'vendors'):
        title, body = str(d.get('title', '')).strip()[:80], str(d.get('body', '')).strip()[:300]
        if not title or not body:
            return _fail('Title aur message likhein')
        if not customer_push.is_configured():
            return _fail('Server par Firebase set nahi')
        if action == 'vendors':
            tokens = list(VendorPushToken.objects.values_list('token', flat=True))
            vendor_push.push_async(tokens, title, body, channel_id=vendor_push.UPDATES_CHANNEL)
        else:
            tokens = []
            for cid in CustomerProfile.objects.filter(user__is_active=True).values_list('customer_id', flat=True):
                if customer_push.prefs_for(cid)[1]:   # offers on
                    tokens += customer_push.tokens_for(cid)
            customer_push.push_async(tokens, title, body, channel_id=customer_push.OFFERS_CHANNEL)
        msg = f'{len(tokens)} phones ko bheja ja raha hai'

    else:
        return _fail('Ghalat action')
    return JsonResponse({'ok': True, 'message': msg})
