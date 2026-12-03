"""Customer app ki notification inbox + notification preferences - Customer app Phase C16.

Additive only: do nayi tables. Koi purani table/column change nahi hota.

CustomerNotification: har push ke saath inbox mein bhi ek entry (app ke andar \"Notifications\" screen, tap par order khulta hai).
CustomerNotificationPrefs: customer ki pasand - order updates / offers ke alert chahiye ya nahi (row na ho = dono on).
"""
from django.db import models


class CustomerNotification(models.Model):
    customer = models.ForeignKey('Customer', on_delete=models.CASCADE, related_name='notifications')
    kind = models.CharField(max_length=30, default='info',
                            help_text="order_accepted / order_ready / ... / offer / info (push ke data.type jaisa)")
    title = models.CharField(max_length=160)
    body = models.CharField(max_length=500, blank=True, default='')
    order = models.ForeignKey('SaleOrder', null=True, blank=True, on_delete=models.SET_NULL,
                              related_name='customer_notifications')
    order_no = models.CharField(max_length=40, blank=True, default='')
    is_read = models.BooleanField(default=False)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ['-created_at', '-id']
        indexes = [
            models.Index(fields=['customer', '-created_at'], name='cust_notif_cust_created'),
            models.Index(fields=['customer', 'is_read'], name='cust_notif_cust_read'),
        ]

    def __str__(self):
        return f"{self.customer.name}: {self.title}"


class CustomerNotificationPrefs(models.Model):
    customer = models.OneToOneField('Customer', on_delete=models.CASCADE, related_name='notification_prefs')
    order_updates = models.BooleanField(default=True)
    offers = models.BooleanField(default=True)
    updated_at = models.DateTimeField(auto_now=True)

    def __str__(self):
        return f"{self.customer.name} prefs (order={self.order_updates}, offers={self.offers})"
