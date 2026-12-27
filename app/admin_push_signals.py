"""Admin ki har bell notification + naya customer / vendor -> admin phone par push."""
import logging
import re
import threading

from django.db import connection, transaction
from django.db.models.signals import post_save
from django.dispatch import receiver

from . import rider_push
from django.contrib.auth.models import User

from .models import AdminNotification, AdminPushToken, CustomerProfile, Notification, SaleOrder, VendorProfile

logger = logging.getLogger(__name__)


def _order_details(text):
    """Message mein order number ho to poori tafseel, warna None."""
    for no in re.findall(r'#\s*([A-Za-z0-9][\w-]*)', text):
        o = SaleOrder.objects.select_related('customer', 'vendor').filter(order_no=no).first()
        if not o:
            continue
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
    return None


def _send(title, body, user_id=None):
    def run():
        try:
            text = _order_details(f'{title} {body}') or body
            admins = User.objects.filter(is_superuser=True, is_active=True)
            if user_id:
                admins = admins.filter(pk=user_id)
            AdminNotification.objects.bulk_create(
                [AdminNotification(user=u, title=title[:200], body=text) for u in admins])
            qs = AdminPushToken.objects.filter(user__is_superuser=True, user__is_active=True)
            if user_id:
                qs = qs.filter(user_id=user_id)
            tokens = list(qs.values_list('token', flat=True))
            if tokens and rider_push.is_configured():
                res = rider_push.send_to_tokens(tokens, title[:100], text[:1500], channel_id='admin_alerts')
                AdminPushToken.objects.filter(token__in=res['dead']).delete()
        except Exception:
            logger.exception('admin push failed')
        finally:
            connection.close()
    transaction.on_commit(lambda: threading.Thread(target=run, daemon=True).start())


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
