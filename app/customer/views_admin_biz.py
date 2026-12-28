"""Admin app: vendor hisaab, reports, reviews, store control, coupons, banners, delivery."""
from datetime import timedelta
from decimal import Decimal

from django import forms
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Sum
from django.http import JsonResponse
from django.utils import timezone
from django.views.decorators.csrf import csrf_exempt

from ..models import (Coupon, DeliveryArea, DeliverySettings, OrderReview, SaleOrder, SaleOrderItem,
                      ShopBanner, VendorPayment, VendorProfile)
from ..vendor_commission import vendor_earnings
from .views_admin_push import _body, _user
from .views_rider_portal import _money

ZERO = Decimal(0)


def act(a, label, **fields):
    return {'a': a, 'label': label, 'fields': fields}


def row(pk, title, sub='', actions=(), bar=None):
    return {'id': pk, 'title': str(title), 'sub': sub, 'actions': list(actions), 'bar': bar}


def paid_to(vendor):
    return VendorPayment.objects.filter(vendor=vendor).aggregate(s=Sum('amount'))['s'] or ZERO


def bars(label, data):
    top = max([v for _, v in data] + [1])
    return [row(0, label)] + [row(0, f'{k}: Rs {v:,.0f}', bar=float(v / top)) for k, v in data]


def reports():
    today = timezone.localdate()
    since = today - timedelta(days=29)
    orders = list(SaleOrder.objects.filter(order_date__date__gte=since).exclude(status='cancelled')
                  .select_related('vendor').prefetch_related('items'))
    days, stores = {}, {}
    for o in orders:
        total = o.total_after_discount() + o.delivery_fee
        day = timezone.localtime(o.order_date).date()
        days[day] = days.get(day, ZERO) + total
        name = o.vendor.name if o.vendor else 'Main shop'
        stores[name] = stores.get(name, ZERO) + total
    week = [today - timedelta(days=i) for i in range(6, -1, -1)]
    weeks = [(f'{i * 7 + 1}-{i * 7 + 7} din pehle' if i else 'Pichle 7 din',
              sum((days.get(today - timedelta(days=i * 7 + j), ZERO) for j in range(7)), ZERO)) for i in range(4)]
    products = (SaleOrderItem.objects.filter(order__in=[o.pk for o in orders])
                .values('product__name').annotate(s=Sum('total_amt')).order_by('-s')[:5])
    return (bars('Haftawar (7 din)', [(d.strftime('%a %d/%m'), days.get(d, ZERO)) for d in week])
            + bars('Mahana (4 hafte)', weeks[::-1])
            + bars('Top stores (30 din)', sorted(stores.items(), key=lambda x: -x[1])[:5])
            + bars('Top products (30 din)', [(p['product__name'], p['s'] or ZERO) for p in products]))


def listing(section):
    rows, buttons = [], []
    if section == 'reports':
        rows = reports()
    elif section == 'accounts':
        for v in VendorProfile.objects.select_related('vendor').order_by('business_name'):
            e, paid = vendor_earnings(v.vendor), paid_to(v.vendor)
            history = ''.join(f'\n{p.payment_date:%d-%m-%Y}: Rs {p.amount:,.0f} {p.notes or ""}'
                              for p in VendorPayment.objects.filter(vendor=v.vendor).order_by('-payment_date')[:5])
            rows.append(row(v.pk, v.business_name,
                            f'Sale: Rs {e["sales"]:,.0f}\nCommission: Rs {e["commission"]:,.0f}\n'
                            f'Paid: Rs {paid:,.0f}\nBaqi: Rs {e["payable"] - paid:,.0f}{history}',
                            [act('pay', 'Payment darj karein', amount='Raqam', note='Note')]))
    elif section == 'reviews':
        for r in OrderReview.objects.select_related('sale_order', 'vendor').order_by('-created_at')[:100]:
            sub = f'Store {r.vendor_rating or "-"}★ {r.vendor_comment}\nRider {r.rider_rating or "-"}★ {r.rider_comment}'
            if r.vendor_reply:
                sub += f'\nJawab: {r.vendor_reply}'
            rows.append(row(r.pk, f'#{r.sale_order.order_no} - {r.vendor.name if r.vendor else "Main shop"}', sub,
                            [act('reply', 'Jawab dein', reply='Jawab (store ke naam se dikhega)')] if r.vendor else []))
    elif section == 'stores':
        for v in VendorProfile.objects.filter(is_approved=True).order_by('business_name'):
            rows.append(row(v.pk, v.business_name, v.get_store_status_display(),
                            [act(s, label) for s, label in VendorProfile.STORE_STATUS if s != v.store_status]))
    elif section == 'coupons':
        buttons = [act('create', 'Naya coupon', code='Code', value='Discount', type='Type: percent ya rupees',
                       min_order='Kam se kam order', days='Kitne din chale')]
        for c in Coupon.objects.order_by('-created_at')[:100]:
            rows.append(row(c.pk, f'{c.code} - {c.short_label}', 'Active' if c.is_active else 'Band',
                            [act('toggle', 'Band karein' if c.is_active else 'Chalu karein')]))
    elif section == 'banners':
        buttons = [act('create', 'Naya banner (photo)', title='Naam', days='Kitne din (khali = hamesha)')]
        for b in ShopBanner.objects.order_by('sort_order', '-created_at'):
            rows.append(row(b.pk, b.title, 'Active' if b.is_active else 'Band',
                            [act('toggle', 'Band karein' if b.is_active else 'Chalu karein')]))
    elif section == 'delivery':
        s = DeliverySettings.objects.filter(is_active=True).first()
        if s:
            rows.append(row(s.pk, f'Delivery fee: Rs {s.standard_charge}',
                            f'Free delivery: {f"Rs {s.free_delivery_threshold} se upar" if s.free_delivery_enabled else "band"}',
                            [act('fee', 'Fee badlein', amount='Nayi fee'),
                             act('free', 'Free delivery had', amount='Is se upar free (0 = band)')]))
        buttons = [act('area', 'Naya area', city='Shehar', name='Area')]
        for a in DeliveryArea.objects.order_by('city', 'sort_order', 'name'):
            rows.append(row(a.pk, f'{a.name}, {a.city}', 'Active' if a.is_active else 'Band',
                            [act('toggle', 'Band karein' if a.is_active else 'Chalu karein')]))
    return {'rows': rows, 'buttons': buttons}


def change(request, section, pk, action, d, user):
    """Ghalti ho to ValueError."""
    def number(key):
        n = _money(d.get(key) or '0')
        if n is None or not n.is_finite() or n < 0 or n > 10_000_000:
            raise ValueError('Sahi raqam likhein')
        return n

    def days():
        n = number('days')
        if n > 3650:
            raise ValueError('Din bohat zyada hain')
        return int(n)

    def text(key, limit):
        t = str(d.get(key, '')).strip()[:limit]
        if not t:
            raise ValueError('Sab zaroori khane bharein')
        return t

    if section == 'accounts' and action == 'pay':
        v = VendorProfile.objects.select_for_update().get(pk=pk)
        amount = number('amount')
        if not 0 < amount <= vendor_earnings(v.vendor)['payable'] - paid_to(v.vendor):
            raise ValueError('Raqam baqi se zyada ya zero hai')
        VendorPayment.objects.create(vendor=v.vendor, amount=amount, created_by=user,
                                     notes=str(d.get('note', ''))[:200] or 'Admin app')
    elif section == 'reviews' and action == 'reply':
        OrderReview.objects.filter(pk=pk).update(vendor_reply=text('reply', 300), vendor_replied_at=timezone.now())
    elif section == 'stores' and action in dict(VendorProfile.STORE_STATUS):
        VendorProfile.objects.filter(pk=pk).update(store_status=action)
    elif section in ('coupons', 'banners', 'delivery') and action == 'toggle':
        model = {'coupons': Coupon, 'banners': ShopBanner, 'delivery': DeliveryArea}[section]
        o = model.objects.get(pk=pk)
        o.is_active = not o.is_active
        o.save(update_fields=['is_active'])
    elif section == 'coupons' and action == 'create':
        code = ''.join(text('code', 30).split()).upper()
        kind = str(d.get('type', '')).strip().lower() or 'percent'
        value, valid = number('value'), days() or 30
        if kind not in ('percent', 'rupees') or value <= 0 or (kind == 'percent' and value > 100):
            raise ValueError('Type percent ya rupees likhein aur sahi discount dein')
        if Coupon.objects.filter(code=code).exists():
            raise ValueError('Yeh code pehle se hai')
        choice = Coupon.TYPE_PERCENT if kind == 'percent' else Coupon.TYPE_FIXED
        c = Coupon(code=code, discount_type=choice, value=value, min_order=number('min_order'),
                   valid_until=timezone.now() + timedelta(days=valid), created_by=user)
        c.full_clean()
        c.save()
    elif section == 'banners' and action == 'create':
        image = forms.ImageField().clean(request.FILES.get('image'))
        if image.size > 4 * 1024 * 1024:
            raise ValueError('Photo 4 MB se chhoti rakhein')
        n = days()
        ShopBanner.objects.create(title=text('title', 100), image=image,
                                  ends_on=timezone.localdate() + timedelta(days=n) if n else None)
    elif section == 'delivery' and action in ('fee', 'free'):
        s = DeliverySettings.objects.get(pk=pk)
        amount = number('amount')
        if action == 'fee':
            s.standard_charge = amount
        else:
            s.free_delivery_enabled = amount > 0
            s.free_delivery_threshold = amount
        s.save()
    elif section == 'delivery' and action == 'area':
        DeliveryArea.objects.get_or_create(city=text('city', 100), name=text('name', 100))
    else:
        raise ValueError('Ghalat action')


@csrf_exempt
def biz(request, section, pk=0, action=''):
    user = _user(request)
    if not user:
        return JsonResponse({'error': 'Dobara login karein'}, status=401)
    if not action:
        return JsonResponse(listing(section))
    if request.method != 'POST':
        return JsonResponse({'error': 'Ghalat action'}, status=400)
    data = request.POST if request.content_type.startswith('multipart') else _body(request)
    try:
        with transaction.atomic():
            change(request, section, pk, action, data, user)
    except ValidationError as e:
        return JsonResponse({'error': ' '.join(e.messages)}, status=400)
    except ValueError as e:
        return JsonResponse({'error': str(e)}, status=400)
    return JsonResponse({'ok': True})
