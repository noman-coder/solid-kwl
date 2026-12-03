"""Customer app ke order ki idempotency key - Customer app Phase C8-A.

App order place karte waqt har "Place order" dabane par ek key (uuid) bhejti hai. Net toot kar retry ho ya
do baar tap ho to wahi key dobara aati hai, aur server naya order banane ke bajaye pehla order lauta deta hai.

Additive only: ek nayi table. Koi purani table/column change nahi hota.
(customer, key) unique: ek customer ki ek key sirf ek order ke liye.
"""
from django.db import models


class CustomerOrderKey(models.Model):
    customer = models.ForeignKey('Customer', on_delete=models.CASCADE, related_name='order_keys')
    key = models.CharField(max_length=64)
    order = models.ForeignKey('SaleOrder', on_delete=models.SET_NULL, null=True, blank=True,
                              related_name='app_order_keys')
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ['-created_at']
        constraints = [
            models.UniqueConstraint(fields=['customer', 'key'], name='uniq_customer_order_key'),
        ]

    def __str__(self):
        return f"{self.customer_id}:{self.key} -> {self.order_id}"
