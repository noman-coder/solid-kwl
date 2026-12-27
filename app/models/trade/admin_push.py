from django.contrib.auth.models import User
from django.db import models


class AdminPushToken(models.Model):
    user = models.ForeignKey(User, on_delete=models.CASCADE, related_name='admin_push_tokens')
    token = models.CharField(max_length=255, unique=True)

    class Meta:
        app_label = 'app'
