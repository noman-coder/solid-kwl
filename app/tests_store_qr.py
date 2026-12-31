"""
Tests for the store QR poster.   Run:  python manage.py test app.tests_store_qr -v 2
"""
import io
import os
import zipfile
from unittest import mock

from django.contrib.auth.models import User
from django.test import TestCase, override_settings
from django.urls import reverse
from PIL import Image

from app.customer import store_qr
from app.models import LoginAttempt, Vendor, VendorProfile
from app.tests_customer_api import LOCMEM


@override_settings(CACHES=LOCMEM)
class StoreQrTests(TestCase):
    def setUp(self):
        # force_login has no IP address, so the login-history signal cannot save its row in tests
        p = mock.patch.object(LoginAttempt.objects, 'create')
        p.start()
        self.addCleanup(p.stop)

    def _store(self, n, name, approved=True):
        vendor = Vendor.objects.create(name=name, contact_number=f'+9230000000{n:02d}')
        user = User.objects.create_user(f'v{n}', f'v{n}@x.com', 'Pass!12345')
        return user, VendorProfile.objects.create(vendor=vendor, user=user, business_name=name, is_approved=approved)

    def test_vendor_gets_own_png(self):
        user, profile = self._store(1, 'Ali General Store')
        self.client.force_login(user)
        self.assertContains(self.client.get(reverse('vendor_store_qr')), 'Download PNG')
        r = self.client.get(reverse('vendor_store_qr_png') + '?download=1')
        self.assertEqual(r.status_code, 200)
        self.assertIn('attachment; filename="ali-general-store-qr.png"', r['Content-Disposition'])
        self.assertEqual(Image.open(io.BytesIO(r.content)).size, (store_qr.WIDTH, store_qr.HEIGHT))
        self.assertTrue(store_qr.store_url(profile).endswith(f'/shop/stores/{profile.pk}/'))

    def test_guest_and_unapproved_get_nothing(self):
        self.assertEqual(self.client.get(reverse('vendor_store_qr_png')).status_code, 302)
        user, _ = self._store(2, 'New Store', approved=False)
        self.client.force_login(user)
        self.assertEqual(self.client.get(reverse('vendor_store_qr_png')).status_code, 404)

    def test_long_and_urdu_names(self):
        for n, name in enumerate(['A' * 100, 'بسم اللہ کریانہ اسٹور', 'Word ' * 20], start=3):
            _, profile = self._store(n, name)
            self.assertTrue(store_qr.poster_png(profile).startswith(b'\x89PNG'))

    def test_admin_only_for_staff(self):
        user, profile = self._store(7, 'Admin Store')
        url = reverse('admin:app_vendorprofile_qr', args=[profile.pk])
        self.client.force_login(user)
        self.assertEqual(self.client.get(url).status_code, 302)
        self.client.force_login(User.objects.create_superuser('boss', 'b@x.com', 'Pass!12345'))
        r = self.client.get(url)
        self.assertEqual((r.status_code, r['Content-Type']), (200, 'image/png'))
        self.assertContains(self.client.get(reverse('admin:app_vendorprofile_changelist')), url)

    def test_admin_downloads_all_as_zip(self):
        self._store(8, 'Same Name')
        self._store(9, 'Same Name')
        user, _ = self._store(10, 'Pending', approved=False)
        url = reverse('admin:app_vendorprofile_qr_zip')
        self.client.force_login(user)
        self.assertEqual(self.client.get(url).status_code, 302)
        self.client.force_login(User.objects.create_superuser('boss2', 'c@x.com', 'Pass!12345'))
        r = self.client.get(url)
        self.assertEqual((r.status_code, r['Content-Type']), (200, 'application/zip'))
        names = zipfile.ZipFile(io.BytesIO(b''.join(r.streaming_content))).namelist()
        self.assertEqual(len(names), 2)
        self.assertEqual(len(set(names)), 2)
        self.assertContains(self.client.get(reverse('admin:app_vendorprofile_changelist')), url)

    def test_phone_and_font(self):
        self.assertEqual(store_qr.local_phone('+92 300 1234567'), '03001234567')
        self.assertTrue(os.path.exists(store_qr.URDU_FONT))
