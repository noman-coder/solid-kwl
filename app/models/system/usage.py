"""User usage time (kaun user kis platform par roz kitni der on raha).

SAFE: sirf aik NAYA table (UserDailyUsage). Koi purana table/column change, rename ya drop nahi hota.

Har user + din + platform (app / web) ki aik row. Apps aur web page sirf jab screen par khule hon
har 30 second baad chhota sa "ping" bhejte hain; server do ping ke darmiyan ka waqt (max 75 second) jodta hai.
Account delete ho to is user ki rows bhi delete hoti hain (Play Store data-deletion rule).
"""
from django.conf import settings
from django.db import models


class UserDailyUsage(models.Model):
    APP = 'app'
    WEB = 'web'
    PLATFORMS = [(APP, 'App'), (WEB, 'Web')]

    CUSTOMER = 'customer'
    VENDOR = 'vendor'
    RIDER = 'rider'
    STAFF = 'staff'
    SHAREHOLDER = 'shareholder'
    OTHER = 'other'
    ROLES = [
        (CUSTOMER, 'Customer'), (VENDOR, 'Vendor'), (RIDER, 'Rider'),
        (STAFF, 'Staff'), (SHAREHOLDER, 'Shareholder'), (OTHER, 'Other'),
    ]

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name='daily_usage')
    day = models.DateField(db_index=True, help_text='Local (Asia/Karachi) date')
    platform = models.CharField(max_length=5, choices=PLATFORMS)
    role = models.CharField(max_length=12, choices=ROLES, default=OTHER, db_index=True)
    seconds = models.PositiveIntegerField(default=0, help_text='Is din is platform par kul active seconds')
    sessions = models.PositiveIntegerField(default=1, help_text='Kitni dafa khola (2 minute se zyada waqfe = naya session)')
    pings = models.PositiveIntegerField(default=1)
    first_seen = models.DateTimeField()
    last_seen = models.DateTimeField()
    app_version = models.CharField(max_length=20, blank=True, default='')

    class Meta:
        verbose_name = 'User Daily Usage'
        verbose_name_plural = 'User Daily Usage'
        ordering = ['-day', '-seconds']
        constraints = [
            models.UniqueConstraint(fields=['user', 'day', 'platform'], name='userusage_user_day_platform_uniq'),
        ]
        indexes = [models.Index(fields=['day', 'role'], name='userusage_day_role_idx')]

    def __str__(self):
        return f"{self.user_id} {self.day} {self.platform} {self.seconds}s"
