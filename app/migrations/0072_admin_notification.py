from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [('app', '0071_admin_push_token')]
    operations = [migrations.CreateModel(name='AdminNotification', fields=[
        ('id', models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name='ID')),
        ('title', models.CharField(max_length=200)),
        ('body', models.TextField()),
        ('created_at', models.DateTimeField(auto_now_add=True)),
        ('user', models.ForeignKey(on_delete=models.CASCADE, related_name='admin_history', to=settings.AUTH_USER_MODEL)),
    ], options={'ordering': ['-id']})]
