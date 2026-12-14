"""
Tests for the Customer app "new version available" endpoint (api/customer/app-version/).

Run:  python manage.py test app.tests_customer_app_update -v 2
No migration: the values live in SystemSetting.
"""
from django.core.management import call_command
from django.test import TestCase, override_settings
from django.urls import reverse

from app.models import SystemSetting
from app.tests_customer_api import LOCMEM

URL = 'customer_api_app_version'


@override_settings(CACHES=LOCMEM)
class AppVersionApiTests(TestCase):
    def _get(self, **q):
        return self.client.get(reverse(URL), q)

    def test_nothing_set_means_no_update(self):
        r = self._get(build=21)
        self.assertEqual(r.status_code, 200)
        d = r.json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['latest_code'], 0)
        self.assertEqual(d['store_url'], '')

    def test_command_sets_values_and_guests_can_read(self):
        call_command('set_customer_app_version', '22', '1.0.5', '--min', '20', '--message', 'Faster checkout')
        d = self._get(build=21).json()
        self.assertEqual((d['latest_code'], d['latest_version'], d['min_code']), (22, '1.0.5', 20))
        self.assertEqual(d['message'], 'Faster checkout')

    def test_message_keeps_its_capital_letters(self):
        SystemSetting.objects.create(setting_key='customer_app_update_message', setting_value='Hello World')
        self.assertEqual(self._get().json()['message'], 'Hello World')

    def test_bad_values_are_safe(self):
        SystemSetting.objects.create(setting_key='customer_app_latest_code', setting_value='abc')
        SystemSetting.objects.create(setting_key='customer_app_store_url', setting_value='javascript:alert(1)')
        d = self._get(build='x').json()
        self.assertEqual(d['latest_code'], 0)
        self.assertEqual(d['store_url'], '')

    def test_clear(self):
        call_command('set_customer_app_version', '22', '1.0.5')
        call_command('set_customer_app_version', '--clear')
        self.assertEqual(self._get().json()['latest_code'], 0)

    def test_post_not_allowed(self):
        self.assertEqual(self.client.post(reverse(URL)).status_code, 405)
