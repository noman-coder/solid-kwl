"""Admin ki har bell notification + naya customer / vendor -> admin phone par push."""
import logging
import re
import threading
import time
from datetime import timedelta

from django.core.cache import cache
from django.core.signals import request_started
from django.db import connection, transaction
from django.db.models import Q
from django.db.models.signals import post_save
from django.dispatch import receiver
from django.utils import timezone

from . import admin_access, rider_push
from django.contrib.auth.models import User

from .models import AdminNotification, AdminPushToken, CustomerProfile, Notification, SaleOrder, VendorProfile

logger = logging.getLogger(__name__)


def find_order(text):
    for no in re.findall(r'#\s*([A-Za-z0-9][\w-]*)', text):
        o = SaleOrder.objects.select_related('customer', 'vendor').filter(order_no=no).first()
        if o:
            return o
    return None


def order_details(o):
    c, v = o.customer, o.vendor
    items = list(o.items.select_related('product'))
    total = o.total_after_discount() + o.delivery_fee
    lines = [
        f'Order #{o.order_no} | Rs {total:,.0f} | {o.get_status_display()}',
        f'Customer: {c.name} - {c.contact_number or "number nahi"}',
        f'Address: {c.address or "-"}',
        f'Store: {v.name} - {v.contact_number or "number nahi"}' if v else 'Store: Main shop',
        f'Payment: {o.payment_method or "-"} | Delivery fee: Rs {o.delivery_fee:,.0f}',
        'Items:',
    ]
    lines += [f'- {i.product.name} x {i.qty:g} = Rs {i.total_amt:,.0f}' for i in items]
    if o.notes:
        lines.append(o.notes[:300])
    return '\n'.join(lines)


def alert_feature(title, order):
    """Alert kis feature se talluq rakhta hai (us ki 'show' ijazat zaroori hai)."""
    if order:
        return 'orders'
    if title == 'Naya customer':
        return 'customers'
    if title.startswith('Naya vendor'):
        return 'vendors'
    return 'alerts'


def _deliver(title, body, user_id=None, channel='admin_alerts'):
    order = find_order(f'{title} {body}')
    text = order_details(order) if order else body
    admins = admin_access.app_admins()
    if user_id:
        target = User.objects.filter(pk=user_id).first()
        # Main admin ki notification app wale (non-superuser) admins ko bhi jati hai
        mirror = bool(target) and admin_access.is_main(target)
        admins = [u for u in admins if u.pk == user_id or (mirror and not u.is_superuser)]
    feature = alert_feature(title, order)
    admins = [u for u in admins if admin_access.can(u, feature)]
    AdminNotification.objects.bulk_create(
        [AdminNotification(user=u, title=title[:200], body=text) for u in admins])
    tokens = list(AdminPushToken.objects.filter(user__in=admins).values_list('token', flat=True))
    if tokens and rider_push.is_configured():
        res = rider_push.send_to_tokens(tokens, title[:100], text[:1500], channel_id=channel,
                                        data={'order_id': str(order.pk)} if order else None)
        AdminPushToken.objects.filter(token__in=res['dead']).delete()


def _send(title, body, user_id=None):
    def run():
        try:
            _deliver(title, body, user_id)
        except Exception:
            logger.exception('admin push failed')
        finally:
            connection.close()
    transaction.on_commit(lambda: threading.Thread(target=run, daemon=True).start())


def check_late_orders():
    """10 aur 20 minute se pending web order par alert (har ek sirf aik dafa)."""
    t = timezone.now()
    qs = SaleOrder.objects.filter(Q(vendor__isnull=False) | Q(notes__icontains='ORDER'), status='pending',
                                  order_date__gte=t - timedelta(hours=6), order_date__lte=t - timedelta(minutes=10))
    for o in qs:
        mins = 20 if o.order_date <= t - timedelta(minutes=20) else 10
        if cache.add(f'admin_late:{o.pk}:{mins}', 1, 86400):
            _deliver(f'⏰ {mins} min se pending - #{o.order_no}', '', channel='late_orders')


def _watch():
    while True:
        time.sleep(60)
        try:
            check_late_orders()
        except Exception:
            logger.exception('late order check failed')
        finally:
            connection.close()


@receiver(request_started, dispatch_uid='admin_late_watch')
def start_watch(sender, **kw):
    request_started.disconnect(dispatch_uid='admin_late_watch')
    threading.Thread(target=_watch, daemon=True).start()


@receiver(post_save, sender=Notification)
def on_notification(sender, instance, created, **kw):
    if created and instance.user_id:
        _send(instance.title, instance.message, instance.user_id)


@receiver(post_save, sender=CustomerProfile)
def on_customer(sender, instance, created, **kw):
    if created:
        _send('Naya customer', f'{instance.customer.name} - {instance.customer.contact_number}')


@receiver(post_save, sender=VendorProfile)
def on_vendor(sender, instance, created, **kw):
    if created:
        _send('Naya vendor (approval baqi)' if not instance.is_approved else 'Naya vendor',
              f'{instance.business_name} - {instance.vendor.contact_number}')
