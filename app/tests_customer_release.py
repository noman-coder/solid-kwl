"""
Phase C17 tests: rate limit, security headers, token audit, JSON 404/500 (HTML kabhi nahi), logging (koi secret nahi).

Run:  python manage.py test app.tests_customer_release
"""
import re
from pathlib import Path

from django.core.cache import cache
from django.http import Http404
from django.test import RequestFactory, TestCase, override_settings
from django.urls import NoReverseMatch, get_resolver, reverse

from app.customer import views_customer_api as api
from app.tests_customer_api import PHONE_A, CustomerApiBase

LOCMEM = {'default': {'BACKEND': 'django.core.cache.backends.locmem.LocMemCache'}}

# Bina login ke khule rehne wale raaste (baqi sab token maangte hain)
PUBLIC = {'customer_api_register', 'customer_api_login', 'customer_api_forgot_password', 'customer_api_reset_password'}


def _customer_api_urls():
    names = sorted({k for k in get_resolver().reverse_dict.keys()
                    if isinstance(k, str) and k.startswith('customer_api_')})
    out = []
    for name in names:
        for kwargs in ({}, {'pk': 1}):
            try:
                out.append((name, reverse(name, kwargs=kwargs)))
                break
            except NoReverseMatch:
                continue
    return out


@override_settings(CACHES=LOCMEM)
class RateLimitTests(CustomerApiBase):
    @override_settings(CUSTOMER_API_RATE_LIMIT=3, CUSTOMER_API_RATE_WINDOW=60)
    def test_limit_hit_returns_429_with_retry_after(self):
        url = reverse('customer_api_me')
        for _ in range(3):
            self.assertEqual(self.client.get(url, **self.bearer(self.a)).status_code, 200)
        r = self.client.get(url, **self.bearer(self.a))
        self.assertEqual(r.status_code, 429)
        self.assertEqual(r.json()['code'], 'rate_limited')
        self.assertFalse(r.json()['ok'])
        self.assertEqual(r['Retry-After'], '60')

    @override_settings(CUSTOMER_API_RATE_LIMIT=3, CUSTOMER_API_RATE_WINDOW=60)
    def test_limit_is_per_customer(self):
        url = reverse('customer_api_me')
        for _ in range(4):
            self.client.get(url, **self.bearer(self.a))
        self.assertEqual(self.client.get(url, **self.bearer(self.a)).status_code, 429)
        self.assertEqual(self.client.get(url, **self.bearer(self.b)).status_code, 200)

    @override_settings(CUSTOMER_API_RATE_LIMIT=2, CUSTOMER_API_RATE_WINDOW=60)
    def test_bad_token_not_counted_and_still_401(self):
        url = reverse('customer_api_me')
        for _ in range(5):
            self.assertEqual(self.client.get(url, HTTP_AUTHORIZATION='Bearer nonsense').status_code, 401)
        self.assertEqual(self.client.get(url, **self.bearer(self.a)).status_code, 200)

    @override_settings(CUSTOMER_API_RATE_LIMIT=0)
    def test_limit_zero_means_off(self):
        url = reverse('customer_api_me')
        for _ in range(30):
            self.assertEqual(self.client.get(url, **self.bearer(self.a)).status_code, 200)

    @override_settings(CUSTOMER_LOGIN_IP_LIMIT=3, CUSTOMER_LOGIN_IP_WINDOW=300)
    def test_login_ip_limit(self):
        for ph in ('03007770001', '03007770002', '03007770003'):
            self.assertEqual(self.login(phone=ph).status_code, 401)     # phone alag alag: IP hadd chalti hai
        r = self.login()
        self.assertEqual(r.status_code, 429)
        self.assertEqual(r.json()['code'], 'locked')


@override_settings(CACHES=LOCMEM)
class SecurityHeaderTests(CustomerApiBase):
    def test_api_response_not_cacheable(self):
        r = self.client.get(reverse('customer_api_me'), **self.bearer(self.a))
        self.assertEqual(r['Cache-Control'], 'no-store')
        self.assertEqual(r['X-Content-Type-Options'], 'nosniff')

    def test_login_response_not_cacheable(self):
        r = self.login()
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r['Cache-Control'], 'no-store')

    def test_401_not_cacheable(self):
        r = self.client.get(reverse('customer_api_me'))
        self.assertEqual(r.status_code, 401)
        self.assertEqual(r['Cache-Control'], 'no-store')


@override_settings(CACHES=LOCMEM)
class TokenAuditTests(CustomerApiBase):
    def test_every_non_public_endpoint_rejects_a_bad_token(self):
        urls = _customer_api_urls()
        self.assertGreater(len(urls), 40)            # poori list mili
        for name, url in urls:
            if name in PUBLIC:
                continue
            hdr = {'HTTP_AUTHORIZATION': 'Bearer nonsense'}
            codes = {self.client.get(url, **hdr).status_code,
                     self.client.post(url, '{}', content_type='application/json', **hdr).status_code}
            self.assertFalse(codes - {401, 405}, f'{name}: ghalat token par {codes}')
            self.assertIn(401, codes, f'{name}: ghalat token par 401 nahi')

    def test_private_endpoints_need_login(self):
        for name in ('customer_api_me', 'customer_api_orders', 'customer_api_checkout', 'customer_api_profile',
                     'customer_api_addresses', 'customer_api_password', 'customer_api_delete_account',
                     'customer_api_notifications', 'customer_api_push_token', 'customer_api_coupons'):
            r = self.client.get(reverse(name))
            self.assertNotEqual(r.status_code, 200, f'{name} bina token ke khula hai')

    def test_tampered_token_rejected(self):
        tok = api._make_token(self.a)
        bad = tok[:-3] + ('abc' if not tok.endswith('abc') else 'xyz')
        r = self.client.get(reverse('customer_api_me'), HTTP_AUTHORIZATION='Bearer ' + bad)
        self.assertEqual(r.status_code, 401)

    def test_expired_token_rejected(self):
        tok = api._make_token(self.a)
        orig = api.TOKEN_MAX_AGE
        api.TOKEN_MAX_AGE = -1
        try:
            r = self.client.get(reverse('customer_api_me'), HTTP_AUTHORIZATION='Bearer ' + tok)
        finally:
            api.TOKEN_MAX_AGE = orig
        self.assertEqual(r.status_code, 401)
        self.assertEqual(r.json()['code'], 'auth')


@override_settings(CACHES=LOCMEM)
class JsonErrorTests(CustomerApiBase):
    """View mein Http404 / koi galti ho to app ko hamesha JSON mile (HTML page ya traceback nahi)."""

    def _call(self, view_fn, decorator):
        req = RequestFactory().get('/x/', **self.bearer(self.a))
        return decorator(['GET'])(view_fn)(req)

    def test_http404_becomes_json_404(self):
        def boom(request, profile):
            raise Http404('x')
        for deco in (api.customer_api, api.customer_api_optional):
            r = self._call(boom, deco)
            self.assertEqual(r.status_code, 404)
            self.assertEqual(r['Content-Type'], 'application/json')
            self.assertEqual(r.json()['code'], 'not_found')
            self.assertFalse(r.json()['ok'])

    def test_unexpected_error_becomes_json_500_without_details(self):
        def boom(request, profile):
            raise RuntimeError('secret-db-detail')
        for deco in (api.customer_api, api.customer_api_optional):
            with self.assertLogs('app.customer.views_customer_api', level='ERROR'):
                r = self._call(boom, deco)
            self.assertEqual(r.status_code, 500)
            self.assertEqual(r.json()['code'], 'server_error')
            self.assertNotIn('secret-db-detail', r.content.decode())
            self.assertEqual(r['Cache-Control'], 'no-store')

    def test_other_customers_order_is_json_404(self):
        from app.models import SaleOrder, Warehouse
        wh = Warehouse.objects.create(name='Main')
        order = SaleOrder.objects.create(customer=self.b.customer, warehouse=wh, status='pending',
                                         payment_method='cod', order_no='CREL0001')
        for name in ('customer_api_order_detail', 'customer_api_order_track', 'customer_api_order_chat'):
            r = self.client.get(reverse(name, args=[order.pk]), **self.bearer(self.a))
            self.assertEqual(r.status_code, 404, name)
            self.assertEqual(r['Content-Type'], 'application/json', name)
        r = self.client.post(reverse('customer_api_order_cancel', args=[order.pk]), '{}',
                             content_type='application/json', **self.bearer(self.a))
        self.assertEqual(r.status_code, 404)


class LoggingTests(TestCase):
    """Source scan: logger / print mein password, token ya OTP ka variable kabhi na jaye."""
    FILES = ['customer/views_customer_api.py', 'customer/views_customer_account.py',
             'customer/views_customer_notifications.py', 'customer/views_customer_checkout.py',
             'customer_push.py', 'customer_push_signals.py']

    def test_no_secret_in_log_calls(self):
        base = Path(__file__).resolve().parent
        pat = re.compile(r'(logger\.\w+|print)\((.*)', re.I)
        for rel in self.FILES:
            for n, line in enumerate((base / rel).read_text(encoding='utf-8').splitlines(), 1):
                m = pat.search(line)
                if not m:
                    continue
                self.assertNotRegex(m.group(2), r',\s*(password|new_password|token|push_token|otp|code|request\.body|d)\b',
                                    f'{rel}:{n} secret log ho sakta hai')
