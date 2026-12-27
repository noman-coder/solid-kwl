from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [('app', '0070_user_daily_usage'), migrations.swappable_dependency(settings.AUTH_USER_MODEL)]
    operations = [migrations.CreateModel(name='AdminPushToken', fields=[
        ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
        ('token', models.CharField(max_length=255, unique=True)),
        ('user', models.ForeignKey(on_delete=models.CASCADE, related_name='admin_push_tokens', to=settings.AUTH_USER_MODEL)),
    ])]
