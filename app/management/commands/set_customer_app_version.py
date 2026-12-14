"""
Tell the Customer app which version is the newest (the app then shows "New version available").

    python manage.py set_customer_app_version 22 1.0.5
    python manage.py set_customer_app_version 22 1.0.5 --min 20 --message "Bug fixes and a faster checkout"
    python manage.py set_customer_app_version --clear          (the app shows nothing)

Run it ONLY after the new build is live on Google Play (otherwise people are sent to Play and find no update).
The same values can also be edited by hand in Admin -> System Settings (keys customer_app_*).
"""
from django.core.management.base import BaseCommand, CommandError

from app.customer.views_customer_appupdate import KEY_CODE, KEY_MESSAGE, KEY_MIN, KEY_URL, KEY_VERSION
from app.models import SystemSetting


class Command(BaseCommand):
    help = 'Set the newest Customer app version (build number + version name) for the in-app update window.'

    def add_arguments(self, parser):
        parser.add_argument('code', nargs='?', type=int, help='Build number live on Google Play, e.g. 22')
        parser.add_argument('version', nargs='?', default='', help='Version name, e.g. 1.0.5')
        parser.add_argument('--min', type=int, default=0, help='Builds below this must update (0 = nobody is forced)')
        parser.add_argument('--message', default='', help='Short text shown in the update window')
        parser.add_argument('--store-url', default='', help='Optional https link (default: the app\'s Google Play page)')
        parser.add_argument('--clear', action='store_true', help='Remove the notice (the app shows nothing)')

    def _set(self, key, value, note):
        SystemSetting.objects.update_or_create(
            setting_key=key, defaults={'setting_value': str(value)[:255], 'description': note})

    def handle(self, *args, **o):
        if o['clear']:
            self._set(KEY_CODE, 0, 'Customer app: newest build number on Google Play')
            self.stdout.write(self.style.SUCCESS('Cleared: the Customer app will not show an update window.'))
            return
        code = o['code']
        if not code or code < 1:
            raise CommandError('Give the build number, e.g.:  set_customer_app_version 22 1.0.5')
        if o['store_url'] and not o['store_url'].lower().startswith('https://'):
            raise CommandError('--store-url must start with https://')
        self._set(KEY_CODE, code, 'Customer app: newest build number that is live on Google Play')
        self._set(KEY_VERSION, o['version'], 'Customer app: newest version name, e.g. 1.0.5')
        self._set(KEY_MIN, max(0, o['min']), 'Customer app: builds below this must update (0 = nobody is forced)')
        self._set(KEY_MESSAGE, o['message'], 'Customer app: short text in the update window (optional)')
        self._set(KEY_URL, o['store_url'], 'Customer app: Google Play link (empty = default page)')
        self.stdout.write(self.style.SUCCESS(
            f'Customer app: newest = {o["version"] or "?"} (build {code}), forced below build {max(0, o["min"])}.'))
