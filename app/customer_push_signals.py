"""
PUSH of order status to the customer (even when the app is closed) - Customer app Phase C2.

When it is sent (to the order's customer, if they logged in to the customer app and registered a push token):
  SaleOrder.status      confirmed          -> 'Order accepted'
                        cancelled          -> 'Order not accepted' (rejected by the vendor, with a reason)
                                              or 'Order cancelled' (without a reason: cancelled by customer / admin)
                        ready              -> 'Order is ready'
                        delivered          -> 'Order delivered'
  DeliveryInfo.status   assigned           -> 'Rider assigned' (rider assigned / changed)
                        picked_up/in_transit -> 'Order is on the way' (one push for both)

Same pattern as order_status_emails.py and rider_push_signals.py: however the status changes (vendor app,
vendor panel, admin, rider app, customer cancel) - the signal catches it, no change in the old views.
The push is sent after the transaction commit, in a background thread. Any error is only logged:
changing the order status is never blocked (every receiver is inside try/except).

NOTE: other signals use their own `_old_status` / `_push_old_*`; a separate name (`_cpush_old_*`) is used here to avoid a clash.
"""
import logging

from django.db.models.signals import post_save, pre_save
from django.dispatch import receiver

from . import customer_push

logger = logging.getLogger(__name__)

# SaleOrder.status -> event (the event for cancelled is decided below from the reason)
ORDER_EVENTS = {
    'confirmed': 'order_accepted',
    'ready': 'order_ready',
    'delivered': 'order_delivered',
}
# DeliveryInfo.status -> event (picked_up and in_transit both mean "on the way": one event, one push)
DELIVERY_EVENTS = {
    'picked_up': 'order_on_the_way',
    'in_transit': 'order_on_the_way',
}


def order_event_for(status, reject_reason=''):
    """Which push event for the new SaleOrder status? None = no push."""
    if status == 'cancelled':
        return 'order_rejected' if (reject_reason or '').strip() else 'order_cancelled'
    return ORDER_EVENTS.get(status)


def _register():
    from .models import DeliveryInfo, SaleOrder

    @receiver(pre_save, sender=SaleOrder, weak=False, dispatch_uid='customer_push_order_pre')
    def _remember_order_status(sender, instance, **kwargs):
        instance._cpush_old_status = None
        try:
            if instance.pk and not kwargs.get('raw'):
                instance._cpush_old_status = (sender.objects.filter(pk=instance.pk)
                                              .values_list('status', flat=True).first())
        except Exception:
            logger.exception('Customer push: could not read the old order status')

    @receiver(post_save, sender=SaleOrder, weak=False, dispatch_uid='customer_push_order_post')
    def _order_status_changed(sender, instance, created, **kwargs):
        try:
            old = getattr(instance, '_cpush_old_status', None)
            if created or kwargs.get('raw') or old is None or old == instance.status:
                return
            event = order_event_for(instance.status, instance.reject_reason)
            if event:
                customer_push.notify_order_event(instance.pk, event)
        except Exception:
            logger.exception('Customer push signal (order) failed')

    @receiver(pre_save, sender=DeliveryInfo, weak=False, dispatch_uid='customer_push_delivery_pre')
    def _remember_delivery(sender, instance, **kwargs):
        instance._cpush_old = (None, None)
        try:
            if instance.pk and not kwargs.get('raw'):
                instance._cpush_old = (sender.objects.filter(pk=instance.pk)
                                       .values_list('status', 'rider_id').first() or (None, None))
        except Exception:
            logger.exception('Customer push: could not read the old delivery')

    @receiver(post_save, sender=DeliveryInfo, weak=False, dispatch_uid='customer_push_delivery_post')
    def _delivery_changed(sender, instance, created, **kwargs):
        try:
            if kwargs.get('raw') or not instance.sale_order_id:
                return
            old_status, old_rider = getattr(instance, '_cpush_old', (None, None))
            if instance.status == 'assigned' and instance.rider_id:
                if old_status == 'assigned' and old_rider == instance.rider_id:
                    return                  # same rider, same status: no second push
                # a new push if the rider changes (the rider is part of the dedupe key)
                customer_push.notify_order_event(instance.sale_order_id, 'rider_assigned',
                                                 dedupe_extra=str(instance.rider_id))
                return
            event = DELIVERY_EVENTS.get(instance.status)
            if event and not created and old_status != instance.status:
                customer_push.notify_order_event(instance.sale_order_id, event)
        except Exception:
            logger.exception('Customer push signal (delivery) failed')


_register()
