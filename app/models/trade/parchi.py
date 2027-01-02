"""Models: parchi order (customer list ki photo bhejta hai, store qeemat lagata hai)."""
from decimal import Decimal

from django.db import models


class ParchiOrder(models.Model):
    STATUS = [
        ('sent', 'Store ke paas'),
        ('quoted', 'Qeemat aa gayi'),
        ('accepted', 'Order ban gaya'),
        ('rejected', 'Store ne mana kiya'),
        ('cancelled', 'Customer ne cancel kiya'),
    ]
    customer = models.ForeignKey('Customer', on_delete=models.CASCADE, related_name='parchi_orders')
    vendor = models.ForeignKey('Vendor', on_delete=models.CASCADE, related_name='parchi_orders')
    image = models.ImageField(upload_to='parchi/')
    note = models.CharField(max_length=500, blank=True, default='')
    address = models.CharField(max_length=500)
    status = models.CharField(max_length=10, choices=STATUS, default='sent')
    items = models.JSONField(default=list, blank=True)       # [{name, qty, price}]
    items_total = models.DecimalField(max_digits=10, decimal_places=2, default=Decimal('0.00'))
    delivery_fee = models.DecimalField(max_digits=10, decimal_places=2, default=Decimal('0.00'))
    vendor_note = models.CharField(max_length=300, blank=True, default='')
    order = models.ForeignKey('SaleOrder', null=True, blank=True, on_delete=models.SET_NULL, related_name='parchi')
    created_at = models.DateTimeField(auto_now_add=True)
    quoted_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ['-id']
        indexes = [models.Index(fields=['vendor', 'status'], name='parchi_vendor_status'),
                   models.Index(fields=['customer', 'status'], name='parchi_cust_status')]

    def __str__(self):
        return f'Parchi #{self.pk} ({self.status})'
