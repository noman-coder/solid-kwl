"""Customer app ke order ki idempotency key (CustomerOrderKey) - Customer app Phase C8-A.

SAFE: sirf CreateModel (1 nayi table). Koi table drop/rename nahi, koi RemoveField nahi,
koi RunSQL/RunPython nahi. Purani tables ko chhua nahi gaya.

Number 0068 is liye ke 0066 (cart) aur 0067 (category_shop_sort) pehle se maujood hain.
"""
import django.db.models.deletion
from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ('app', '0067_category_shop_sort'),
    ]

    operations = [
        migrations.CreateModel(
            name='CustomerOrderKey',
            fields=[
                ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
                ('key', models.CharField(max_length=64)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
                ('customer', models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name='order_keys', to='app.customer')),
                ('order', models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.SET_NULL, related_name='app_order_keys', to='app.saleorder')),
            ],
            options={
                'ordering': ['-created_at'],
            },
        ),
        migrations.AddConstraint(
            model_name='customerorderkey',
            constraint=models.UniqueConstraint(fields=('customer', 'key'), name='uniq_customer_order_key'),
        ),
    ]
