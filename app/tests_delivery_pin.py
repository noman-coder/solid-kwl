import json
import os
from decimal import Decimal
from unittest import mock

from django.contrib.auth.models import User
from django.core.cache import cache
from django.db import transaction
from django.test import TestCase

from app.customer import delivery_pin, store_orders
from app.models import Customer, CustomerProfile, SaleOrder, Vendor, Warehouse


class DeliveryPinTests(TestCase):
    def setUp(self):
        cache.clear()
        user = User.objects.create_user('pincust', 'p@x.com', 'Pass!12345')
        customer = Customer.objects.create(name='Pin Customer', contact_number='03001234567')
        CustomerProfile.objects.create(user=user, customer=customer)
        self.order = SaleOrder.objects.create(
            order_no='PIN-1', customer=Customer.objects.get(pk=customer.pk), status='ready',
            vendor=Vendor.objects.create(name='V', contact_number='03000000000'),
            warehouse=Warehouse.objects.create(name='W'))
        self.actor = user

    def deliver(self, **kw):
        with transaction.atomic():
            order = SaleOrder.objects.select_for_update().get(pk=self.order.pk)
            with mock.patch.object(store_orders, 'auto_invoice_delivered'):
                store_orders.apply_vendor_action(order, 'delivered', user=self.actor, **kw)

    def status(self):
        return SaleOrder.objects.get(pk=self.order.pk).status

    def test_off_by_default(self):
        self.assertFalse(delivery_pin.is_enabled())
        self.assertEqual(delivery_pin.customer_pin(self.order), '')
        self.deliver()
        self.assertEqual(self.status(), 'delivered')

    def test_required_wrong_and_right(self):
        delivery_pin.set_enabled(True)
        pin = delivery_pin.customer_pin(self.order)
        self.assertRegex(pin, r'^\d{4}$')
        for entered, code in ((None, 'pin_required'), (f'{(int(pin) + 1) % 10000:04d}', 'pin_wrong')):
            with self.assertRaises(store_orders.DeliveryPinError) as ctx:
                self.deliver(pin=entered)
            self.assertEqual(ctx.exception.code, code)
            self.assertEqual(self.status(), 'ready')
        self.deliver(pin=pin)
        self.assertEqual(self.status(), 'delivered')

    def test_locks_after_wrong_tries(self):
        delivery_pin.set_enabled(True)
        pin = delivery_pin.pin_for(self.order)
        wrong = f'{(int(pin) + 1) % 10000:04d}'
        for _ in range(delivery_pin.MAX_TRIES):
            with self.assertRaises(store_orders.DeliveryPinError):
                self.deliver(pin=wrong)
        with self.assertRaises(store_orders.DeliveryPinError) as ctx:
            self.deliver(pin=pin)
        self.assertEqual(ctx.exception.code, 'pin_locked')

    def test_admin_skips_pin(self):
        delivery_pin.set_enabled(True)
        self.deliver(skip_pin=True)
        self.assertEqual(self.status(), 'delivered')

    def test_admin_api_toggle(self):
        url = '/api/admin/delivery-pin/'
        self.assertEqual(self.client.get(url).status_code, 401)
        boss = User.objects.create_superuser('boss', 'b@x.com', 'Pass!12345')
        other = User.objects.create_superuser('other', 'o@x.com', 'Pass!12345')
        with mock.patch('app.customer.views_admin_push._user', return_value=other), \
                mock.patch.dict(os.environ, {'MAIN_ADMIN_USERNAME': 'boss'}):
            r = self.client.post(url, json.dumps({'enabled': True}), content_type='application/json')
            self.assertEqual(r.status_code, 403)
            self.assertFalse(delivery_pin.is_enabled())
        with mock.patch('app.customer.views_admin_push._user', return_value=boss), \
                mock.patch.dict(os.environ, {'MAIN_ADMIN_USERNAME': 'boss'}):
            r = self.client.post(url, json.dumps({'enabled': True}), content_type='application/json')
            self.assertEqual(r.json(), {'enabled': True})
            self.assertTrue(delivery_pin.is_enabled())
            bad = self.client.post(url, json.dumps({'enabled': 'no'}), content_type='application/json')
            self.assertEqual(bad.status_code, 400)

    def test_rider_api_and_web_pages(self):
        from app.models import DeliveryInfo, RiderProfile
        delivery_pin.set_enabled(True)
        pin = delivery_pin.pin_for(self.order)
        rider = RiderProfile.objects.create(
            user=User.objects.create_user('pinrider', 'r@x.com', 'Pass!12345'), name='R', phone='03110000000')
        DeliveryInfo.objects.update_or_create(sale_order=self.order, defaults={'rider': rider, 'status': 'picked_up'})
        url = f'/api/rider/orders/{self.order.pk}/deliver/'
        with mock.patch('app.customer.views_rider_api._rider_from_request', return_value=rider), \
                mock.patch.object(store_orders, 'auto_invoice_delivered'):
            r = self.client.post(url, '{}', content_type='application/json')
            self.assertEqual((r.status_code, r.json()['code']), (409, 'pin_required'))
            self.assertNotIn(pin, r.content.decode())
            self.assertEqual(DeliveryInfo.objects.get(sale_order=self.order).status, 'picked_up')
            r = self.client.post(url, json.dumps({'pin': pin}), content_type='application/json')
            self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(self.status(), 'delivered')

    def test_customer_sees_pin_on_web(self):
        from app.customer.views_customer_orders import _detail
        delivery_pin.set_enabled(True)
        pin = delivery_pin.pin_for(self.order)
        self.assertEqual(_detail(self.order)['delivery_pin'], pin)
        with mock.patch('app.models.LoginAttempt.objects.create'):
            self.client.force_login(self.actor)
        r = self.client.get(f'/shop/order/{self.order.pk}/')
        self.assertContains(r, pin)

    def test_web_templates_compile(self):
        from django.template.loader import get_template
        for name in ('order_detail', 'rider/home', 'vendor/orders'):
            get_template(f'customer_portal/{name}.html')

    def test_customer_app_notification_has_pin(self):
        from app import customer_push
        delivery_pin.set_enabled(True)
        pin = delivery_pin.pin_for(self.order)
        for event in ('order_accepted', 'order_ready', 'order_on_the_way', 'order_delivered'):
            cache.clear()
            with mock.patch.object(customer_push, 'notify_customer') as send, \
                    self.captureOnCommitCallbacks(execute=True):
                customer_push.notify_order_event(self.order.pk, event)
            body = send.call_args[0][2]
            self.assertEqual(pin in body, event != 'order_delivered', body)

    def _rider(self, status):
        from app.models import DeliveryInfo, RiderProfile
        rider = RiderProfile.objects.create(
            user=User.objects.create_user('hold', 'h@x.com', 'Pass!12345'), name='R', phone='03110000001')
        DeliveryInfo.objects.update_or_create(sale_order=self.order, defaults={'rider': rider, 'status': status})
        return rider

    def test_vendor_cannot_deliver_when_rider_has_order(self):
        from app.customer.views_vendor_api import _order_allowed_actions
        self.assertIn('delivered', _order_allowed_actions(self.order))
        self._rider('picked_up')
        self.assertNotIn('delivered', _order_allowed_actions(self.order))
        with self.assertRaises(store_orders.OrderActionError):
            self.deliver()
        self.assertEqual(self.status(), 'ready')

    def test_stuck_order_is_removed_from_rider(self):
        from app.models import DeliveryInfo
        rider = self._rider('picked_up')
        SaleOrder.objects.filter(pk=self.order.pk).update(status='delivered')
        with mock.patch('app.customer.views_rider_api._rider_from_request', return_value=rider):
            r = self.client.post(f'/api/rider/orders/{self.order.pk}/deliver/', '{}', content_type='application/json')
        self.assertEqual(r.status_code, 200, r.content)
        di = DeliveryInfo.objects.get(sale_order=self.order)
        self.assertEqual((di.status, di.cash_collected or 0), ('cancelled', 0))

    def test_token_api(self):
        url, token = '/api/system/delivery-pin/', 'a' * 64
        self.assertEqual(self.client.post(url, {'state': 'on'}).status_code, 503)
        with mock.patch.dict(os.environ, {'DELIVERY_PIN_TOKEN': token}):
            self.assertEqual(self.client.post(url, {'state': 'on'}, HTTP_X_PIN_TOKEN='b' * 64).status_code, 403)
            self.assertFalse(delivery_pin.is_enabled())
            r = self.client.post(url, {'state': 'on'}, HTTP_X_PIN_TOKEN=token)
            self.assertEqual(r.json(), {'ok': True, 'enabled': True})
            r = self.client.post(url, {'state': 'off'}, HTTP_X_PIN_TOKEN=token)
            self.assertEqual(r.json(), {'ok': True, 'enabled': False})
            self.assertEqual(self.client.post(url, {'state': 'x'}, HTTP_X_PIN_TOKEN=token).status_code, 400)

    def test_web_write_only_main_admin(self):
        from django.core.exceptions import PermissionDenied
        from django.test import RequestFactory
        from app import admin_guard
        from app.models import SystemSetting
        delivery_pin.set_enabled(False)
        boss = User.objects.create_superuser('boss', 'b@x.com', 'Pass!12345')
        other = User.objects.create_superuser('other', 'o@x.com', 'Pass!12345')
        row = SystemSetting.objects.get(setting_key=delivery_pin.SETTING_KEY)
        request = RequestFactory().post('/admin/')
        request.user = other
        mark = admin_guard._request.set(request)
        try:
            with mock.patch.dict(os.environ, {'MAIN_ADMIN_USERNAME': 'boss'}):
                row.setting_value = 'true'
                self.assertRaises(PermissionDenied, row.save)
                row.setting_key = 'renamed'
                self.assertRaises(PermissionDenied, row.save)
                row.setting_key = delivery_pin.SETTING_KEY
                request.user = boss
                row.save()
        finally:
            admin_guard._request.reset(mark)
        self.assertTrue(delivery_pin.is_enabled())
