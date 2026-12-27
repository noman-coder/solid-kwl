from django.contrib.auth.models import User
from django.test import TestCase, override_settings

from app.customer.views_customer_auth import normalize_phone
from app.models import Vendor, VendorProfile


@override_settings(VENDOR_APP_PAID_ONLY=True)
class VendorAppAccessTests(TestCase):
    def setUp(self):
        user = User.objects.create_user('v1', password='Str0ng-pass-91x')
        self.vendor = Vendor.objects.create(name='Ali Store', contact_number=normalize_phone('03001234567'))
        VendorProfile.objects.create(vendor=self.vendor, user=user, business_name='Ali Store', is_approved=True)

    def login(self):
        return self.client.post('/api/vendor/login/', {'phone': '03001234567', 'password': 'Str0ng-pass-91x'},
                                content_type='application/json').json()

    @override_settings(VENDOR_APP_ALLOWED='')
    def test_not_listed_is_blocked(self):
        self.assertEqual(self.login()['message'], 'Contact with developer')

    @override_settings(VENDOR_APP_ALLOWED='Someone,  ali   store ')
    def test_listed_by_name(self):
        self.assertIn('token', self.login())

    @override_settings(VENDOR_APP_ALLOWED='0300-1234567')
    def test_listed_by_phone(self):
        self.assertIn('token', self.login())

    def test_removed_from_list_blocks_old_token(self):
        with override_settings(VENDOR_APP_ALLOWED='Ali Store'):
            auth = {'HTTP_AUTHORIZATION': 'Bearer ' + self.login()['token']}
            self.assertEqual(self.client.get('/api/vendor/dashboard/', **auth).status_code, 200)
        with override_settings(VENDOR_APP_ALLOWED=''):
            self.assertEqual(self.client.get('/api/vendor/dashboard/', **auth).status_code, 403)

    @override_settings(VENDOR_APP_ALLOWED='Ali Store')
    def test_duplicate_name_is_not_trusted(self):
        Vendor.objects.create(name='ali store', contact_number=normalize_phone('03007654321'))
        self.assertEqual(self.login()['code'], 'subscription')
