"""Admin ki har bell notification + naya customer / vendor -> admin phone par push."""
import logging
import threading

from django.db import connection, transaction
from django.db.models.signals import post_save
from django.dispatch import receiver

from . import rider_push
from .models import AdminPushToken, CustomerProfile, Notification, VendorProfile

logger = logging.getLogger(__name__)


def _send(title, body, user_id=None):
    def run():
        try:
            qs = AdminPushToken.objects.filter(user__is_superuser=True, user__is_active=True)
            if user_id:
                qs = qs.filter(user_id=user_id)
            tokens = list(qs.values_list('token', flat=True))
            if tokens and rider_push.is_configured():
                res = rider_push.send_to_tokens(tokens, title[:100], body[:300], channel_id='admin_alerts')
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
