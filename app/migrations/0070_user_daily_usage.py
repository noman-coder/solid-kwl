"""UserDailyUsage (kaun user app / web par roz kitni der on raha).

SAFE: sirf CreateModel (1 naya table). Koi table drop/rename nahi, koi RemoveField/AlterField nahi,
koi RunSQL/RunPython nahi. Purani tables aur data ko chhua nahi gaya.
"""
import django.db.models.deletion
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
        ('app', '0069_customer_notification'),
    ]

    operations = [
        migrations.CreateModel(
            name='UserDailyUsage',
            fields=[
                ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
                ('day', models.DateField(db_index=True, help_text='Local (Asia/Karachi) date')),
                ('platform', models.CharField(choices=[('app', 'App'), ('web', 'Web')], max_length=5)),
                ('role', models.CharField(choices=[('customer', 'Customer'), ('vendor', 'Vendor'), ('rider', 'Rider'), ('staff', 'Staff'), ('shareholder', 'Shareholder'), ('other', 'Other')], db_index=True, default='other', max_length=12)),
                ('seconds', models.PositiveIntegerField(default=0, help_text='Is din is platform par kul active seconds')),
                ('sessions', models.PositiveIntegerField(default=1, help_text='Kitni dafa khola (2 minute se zyada waqfe = naya session)')),
                ('pings', models.PositiveIntegerField(default=1)),
                ('first_seen', models.DateTimeField()),
                ('last_seen', models.DateTimeField()),
                ('app_version', models.CharField(blank=True, default='', max_length=20)),
                ('user', models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name='daily_usage', to=settings.AUTH_USER_MODEL)),
            ],
            options={
                'verbose_name': 'User Daily Usage',
                'verbose_name_plural': 'User Daily Usage',
                'ordering': ['-day', '-seconds'],
                'indexes': [models.Index(fields=['day', 'role'], name='userusage_day_role_idx')],
                'constraints': [models.UniqueConstraint(fields=('user', 'day', 'platform'), name='userusage_user_day_platform_uniq')],
            },
        ),
    ]
