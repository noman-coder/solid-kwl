"""Customer notification inbox + preferences (CustomerNotification, CustomerNotificationPrefs) - Customer app Phase C16.

SAFE: sirf CreateModel (2 nayi tables). Koi table drop/rename nahi, koi RemoveField nahi,
koi RunSQL/RunPython nahi. Purani tables ko chhua nahi gaya.

Number 0069 is liye ke 0065 se 0068 (push token, cart, category_shop_sort, order key) pehle se maujood hain.
"""
import django.db.models.deletion
from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ('app', '0068_customer_order_key'),
    ]

    operations = [
        migrations.CreateModel(
            name='CustomerNotification',
            fields=[
                ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
                ('kind', models.CharField(default='info', help_text='order_accepted / order_ready / ... / offer / info (push ke data.type jaisa)', max_length=30)),
                ('title', models.CharField(max_length=160)),
                ('body', models.CharField(blank=True, default='', max_length=500)),
                ('order_no', models.CharField(blank=True, default='', max_length=40)),
                ('is_read', models.BooleanField(default=False)),
                ('created_at', models.DateTimeField(auto_now_add=True)),
                ('customer', models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name='notifications', to='app.customer')),
                ('order', models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.SET_NULL, related_name='customer_notifications', to='app.saleorder')),
            ],
            options={
                'ordering': ['-created_at', '-id'],
            },
        ),
        migrations.CreateModel(
            name='CustomerNotificationPrefs',
            fields=[
                ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
                ('order_updates', models.BooleanField(default=True)),
                ('offers', models.BooleanField(default=True)),
                ('updated_at', models.DateTimeField(auto_now=True)),
                ('customer', models.OneToOneField(on_delete=django.db.models.deletion.CASCADE, related_name='notification_prefs', to='app.customer')),
            ],
        ),
        migrations.AddIndex(
            model_name='customernotification',
            index=models.Index(fields=['customer', '-created_at'], name='cust_notif_cust_created'),
        ),
        migrations.AddIndex(
            model_name='customernotification',
            index=models.Index(fields=['customer', 'is_read'], name='cust_notif_cust_read'),
        ),
    ]
