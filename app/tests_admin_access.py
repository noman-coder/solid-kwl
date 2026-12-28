import json
import os
from unittest import mock

from django.contrib.auth.models import User
from django.core.cache import cache
from django.test import TestCase

PASSWORD = 'Str0ng-pass-123'


@mock.patch.dict(os.environ, {'ADMIN_APP_KEY': 'k', 'MAIN_ADMIN_USERNAME': 'boss'})
class AdminAccessTests(TestCase):
    def setUp(self):
        cache.clear()
        User.objects.create_superuser('boss', password=PASSWORD)
        User.objects.create_superuser('other', password=PASSWORD)

    def token(self, username, password=PASSWORD):
        r = self.post('login/', {'username': username, 'password': password, 'key': 'k'})
        return r.json().get('token', '')

    def post(self, path, body, token=''):
        return self.client.post('/api/admin/' + path, json.dumps(body), content_type='application/json',
                                HTTP_AUTHORIZATION='Bearer ' + token)

    def get(self, path, token):
        return self.client.get('/api/admin/' + path, HTTP_AUTHORIZATION='Bearer ' + token)

    def test_only_main_manages_admins(self):
        self.assertEqual(self.get('admins/', self.token('other')).status_code, 403)
        self.assertEqual(self.get('admins/', self.token('boss')).status_code, 200)

    def test_new_admin_show_allow_block(self):
        boss = self.token('boss')
        pk = self.post('admins/0/create/', {'username': 'helper', 'password': PASSWORD}, boss).json()['id']
        helper = self.token('helper')
        self.assertEqual(self.get('biz/coupons/', helper).status_code, 403)

        self.post(f'admins/{pk}/save/', {'features': {'coupons': {'show': True}}}, boss)
        self.assertEqual(self.get('biz/coupons/', helper).status_code, 200)
        self.assertEqual(self.post('biz/coupons/0/create/', {}, helper).status_code, 403)

        self.post(f'admins/{pk}/block/', {}, boss)
        self.assertEqual(self.get('biz/coupons/', helper).status_code, 401)

    def test_main_cannot_be_edited(self):
        boss = self.token('boss')
        pk = User.objects.get(username='boss').pk
        self.assertEqual(self.post(f'admins/{pk}/block/', {}, boss).status_code, 404)

    def test_reset_restores_superuser(self):
        boss, other = self.token('boss'), self.token('other')
        pk = User.objects.get(username='other').pk
        self.post(f'admins/{pk}/save/', {'features': {}}, boss)
        self.assertEqual(self.get('biz/coupons/', other).status_code, 403)
        self.post(f'admins/{pk}/reset/', {}, boss)
        self.assertEqual(self.get('biz/coupons/', other).status_code, 200)

    def test_security_logs_need_permission(self):
        boss = self.token('boss')
        self.post('admins/0/create/', {'username': 'helper', 'password': PASSWORD}, boss)
        self.assertEqual(self.get('security/', self.token('helper')).status_code, 403)
        for kind in ('login', 'alerts', 'access', 'audit', 'website', 'sessions', 'blocked', 'otp', 'ai',
                     'lockouts', 'failures', 'logins'):
            self.assertEqual(self.get(f'security/?type={kind}&q=a', boss).status_code, 200, kind)

    def test_main_creates_superuser_with_own_password(self):
        boss = self.token('boss')
        body = {'username': 'chief', 'password': PASSWORD, 'superuser': True, 'main_password': 'wrong'}
        self.assertEqual(self.post('admins/0/create/', body, boss).status_code, 400)
        body['main_password'] = PASSWORD
        self.assertEqual(self.post('admins/0/create/', body, boss).status_code, 200)
        self.assertTrue(User.objects.get(username='chief').is_superuser)
        self.assertEqual(self.get('biz/coupons/', self.token('chief')).status_code, 403)

    def test_guard_blocks_website_changes_to_superusers(self):
        from django.core.exceptions import PermissionDenied
        from django.test import RequestFactory
        from app.admin_guard import AdminGuardMiddleware

        other = User.objects.get(username='other')

        def as_user(actor, work):
            request = RequestFactory().get('/')
            request.user = actor
            AdminGuardMiddleware(lambda r: work())(request)

        boss = User.objects.get(username='boss')
        boss.set_password('Another-pass-123')
        with self.assertRaises(PermissionDenied):
            as_user(other, boss.save)
        with self.assertRaises(PermissionDenied):
            as_user(boss, lambda: User.objects.create_superuser('x', password=PASSWORD))
        with self.assertRaises(PermissionDenied):
            as_user(other, User.objects.get(username='boss').delete)
        other.is_active = False
        as_user(boss, other.save)

    def test_main_promotes_and_demotes(self):
        boss = self.token('boss')
        pk = User.objects.get(username='other').pk
        self.assertEqual(self.post(f'admins/{pk}/demote/', {}, boss).status_code, 200)
        self.assertFalse(User.objects.get(pk=pk).is_superuser)
        r = self.post(f'admins/{pk}/promote/', {'main_password': PASSWORD}, boss)
        self.assertEqual(r.status_code, 200)
        self.assertTrue(User.objects.get(pk=pk).is_superuser)
