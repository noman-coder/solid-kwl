from unittest import mock

from django.test import TestCase

PLAY = 'https://play.google.com/store/apps/details?id=com.khanewal.customer.app'


class AppInstallBannerTests(TestCase):
    def assertBanner(self, url):
        r = self.client.get(url)
        self.assertEqual(r.status_code, 200)
        self.assertContains(r, 'id="kcAppBar"', count=1)
        self.assertContains(r, PLAY)

    def test_shop_home(self):
        self.assertBanner('/shop/')

    def test_login_page(self):
        self.assertBanner('/login/')
