import io
import json
import os
from decimal import Decimal
from unittest import mock

from django.contrib.auth.models import User
from django.core.cache import cache
from django.core.files.uploadedfile import SimpleUploadedFile
from django.db import transaction
from django.test import TestCase, override_settings
from PIL import Image

from app.customer import parchi, store_orders
from app.customer import views_vendor_api as vendor_api
from app.customer.views_customer_api import _make_token as customer_token
from app.models import (Customer, CustomerAddress, CustomerProfile, Inventory, ParchiOrder, Product, SaleOrder,
                        Warehouse)
from app.tests_vendor_api import make_vendor


def photo(name='list.jpg', data=None):
    if data is None:
        buf = io.BytesIO()
        Image.new('RGB', (20, 20), 'white').save(buf, 'JPEG')
        data = buf.getvalue()
    return SimpleUploadedFile(name, data, content_type='image/jpeg')


@override_settings(STORAGES={'default': {'BACKEND': 'django.core.files.storage.InMemoryStorage'},
                             'staticfiles': {'BACKEND': 'django.contrib.staticfiles.storage.StaticFilesStorage'}},
                   PLAY_INTEGRITY_MODE='off')
class ParchiTests(TestCase):
    def setUp(self):
        cache.clear()
        self.vp = make_vendor('Ali Store', '03001111111')
        self.vp.delivery_fee, self.vp.min_order_amount = Decimal('50'), Decimal('100')
        self.vp.save()
        self.other = make_vendor('Bilal Store', '03002222222')
        self.user = User.objects.create_user('pcust', 'c@x.com', 'Pass!12345')
        self.customer = Customer.objects.create(name='Sara', contact_number='03003333333')
        self.profile = CustomerProfile.objects.create(user=self.user, customer=self.customer)
        self.addr = CustomerAddress.objects.create(customer=self.customer, full_name='Sara', phone='03003333333',
                                                   address_line_1='Street 1', city='Khanewal', is_default=True)
        Warehouse.objects.create(name='W')
        parchi.set_enabled(True)
        self.ch = {'HTTP_AUTHORIZATION': 'Bearer ' + customer_token(self.profile)}
        self.vh = {'HTTP_AUTHORIZATION': 'Bearer ' + vendor_api._make_token(self.vp)}
        mock.patch.object(type(self.vp), 'is_open_now', True).start()
        mock.patch('app.customer.views_parchi.is_order_verified', return_value=True).start()
        self.addCleanup(mock.patch.stopall)

    def send(self, image=None):
        return self.client.post('/api/customer/parchi/send/',
                                {'vendor_id': self.vp.vendor_id, 'image': image or photo(), 'note': 'jaldi'}, **self.ch)

    def post(self, url, body, headers):
        return self.client.post(url, json.dumps(body), content_type='application/json', **headers)

    def quote(self, pk, items=None, headers=None):
        return self.post(f'/api/vendor/parchi/{pk}/quote/',
                         {'items': items or [{'name': 'Aata', 'qty': '5 kg', 'price': 600},
                                             {'name': 'Cheeni', 'qty': '1 kg', 'price': '150'}]}, headers or self.vh)

    def test_full_flow_to_invoice(self):
        pk = self.send().json()['parchi']['id']
        self.assertEqual(self.client.get('/api/vendor/parchi/', **self.vh).json()['parchis'][0]['customer'], 'Sara')
        r = self.quote(pk)
        self.assertEqual(r.json()['parchi']['total'], 800.0, r.content)
        r = self.post('/api/customer/parchi/accept/', {'id': pk}, self.ch)
        self.assertEqual(r.status_code, 200, r.content)
        self.post('/api/customer/parchi/accept/', {'id': pk}, self.ch)          # double tap
        order = SaleOrder.objects.get()
        self.assertEqual((order.status, order.vendor_id), ('confirmed', self.vp.vendor_id))
        self.assertEqual(store_orders.order_payable_total(order), Decimal('800'))
        self.assertIn('Aata (5 kg): Rs. 600.00', order.notes)
        product = Product.objects.get(serial_no=f'PARCHI-{self.vp.vendor_id}')
        self.assertFalse(product.is_active)
        for action in ('ready', 'delivered'):
            with transaction.atomic():
                row = SaleOrder.objects.select_for_update().get(pk=order.pk)
                store_orders.apply_vendor_action(row, action, user=self.vp.user, skip_pin=True)
        order.refresh_from_db()
        self.assertEqual(order.status, 'invoiced')
        self.assertEqual(Inventory.objects.get(product=product).stock, 0)
        from app.models import SaleItem
        item = SaleItem.objects.get()
        self.assertEqual((item.price, item.product_id), (Decimal('750'), product.pk))
        self.assertGreater(item.cost_amount or item.total_amt, 0)
        names = [p['name'] for p in self.client.get('/api/vendor/products/', **self.vh).json()['products']]
        self.assertNotIn('Parchi ka saman', names)
        mine = self.client.get('/api/customer/orders/', **self.ch)
        self.assertEqual(mine.status_code, 200)
        self.assertEqual(self.client.get(f'/api/customer/orders/{order.pk}/', **self.ch).status_code, 200)

    def test_other_users_cannot_touch(self):
        pk = self.send().json()['parchi']['id']
        other = {'HTTP_AUTHORIZATION': 'Bearer ' + vendor_api._make_token(self.other)}
        self.assertEqual(self.quote(pk, headers=other).status_code, 404)
        u = User.objects.create_user('c2', 'd@x.com', 'Pass!12345')
        c = Customer.objects.create(name='B', contact_number='03004444444')
        p2 = CustomerProfile.objects.create(user=u, customer=c)
        h2 = {'HTTP_AUTHORIZATION': 'Bearer ' + customer_token(p2)}
        self.quote(pk)
        self.assertEqual(self.post('/api/customer/parchi/accept/', {'id': pk}, h2).status_code, 404)
        self.assertEqual(self.post('/api/customer/parchi/cancel/', {'id': pk}, h2).status_code, 404)
        self.assertEqual(self.client.get('/api/customer/parchi/', **h2).json()['parchis'], [])
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_bad_input(self):
        self.assertEqual(self.send(photo('x.jpg', b'<html>hi</html>')).json()['code'], 'bad_image')
        pk = self.send(photo('evil.html')).json()['parchi']['id']
        self.assertTrue(ParchiOrder.objects.get(pk=pk).image.name.endswith('.jpg'))
        for items in ([], [{'name': 'x', 'price': -5}], [{'name': 'x', 'price': 'NaN'}], [{'price': 500}],
                      [{'name': 'x', 'price': 10}]):                            # last: below minimum
            r = self.post(f'/api/vendor/parchi/{pk}/quote/', {'items': items}, self.vh)
            self.assertEqual(r.status_code, 400, (items, r.content))
        self.assertEqual(self.post('/api/customer/parchi/accept/', {'id': pk}, self.ch).status_code, 409)
        self.send(), self.send()
        self.assertEqual(self.send().json()['code'], 'too_many')

    def test_off_and_toggle_permissions(self):
        pk = self.send().json()['parchi']['id']
        parchi.set_enabled(False)
        self.assertEqual(self.send().json()['code'], 'disabled')
        self.assertFalse(self.client.get('/api/customer/parchi/', **self.ch).json()['enabled'])
        self.assertEqual(self.quote(pk).status_code, 200)                      # chalti parchi mukammal ho sakti hai
        self.assertEqual(self.client.get('/api/admin/parchi/').status_code, 401)
        staff = User.objects.create_user('staff', 's@x.com', 'Pass!12345', is_staff=True)
        main = User.objects.create_superuser('boss', 'b@x.com', 'Pass!12345')
        mock.patch.dict(os.environ, {'MAIN_ADMIN_USERNAME': 'boss'}).start()
        with mock.patch('app.customer.views_admin_push._user', return_value=staff):
            self.assertEqual(self.post('/api/admin/parchi/', {'enabled': True}, {}).status_code, 403)
        with mock.patch('app.customer.views_admin_push._user', return_value=main):
            self.assertTrue(self.post('/api/admin/parchi/', {'enabled': True}, {}).json()['enabled'])

    def test_account_delete_removes_parchi(self):
        from app.customer.views_account_deletion import wipe_customer_account
        self.send()
        wipe_customer_account(self.user)
        self.assertEqual(ParchiOrder.objects.count(), 0)

    def test_store_page_flag(self):
        url = f'/api/customer/stores/{self.vp.pk}/'
        self.assertEqual(self.client.get(url).json()['parchi_vendor_id'], self.vp.vendor_id)
        parchi.set_enabled(False)
        self.assertIsNone(self.client.get(url).json()['parchi_vendor_id'])

    def test_account_delete_scrubs_address_from_orders(self):
        from app.customer.views_account_deletion import wipe_customer_account
        order = SaleOrder.objects.create(
            customer=self.customer, vendor=self.vp.vendor, warehouse=Warehouse.objects.first(), status='cancelled',
            notes='APP ORDER\nPayment: cod\nAddress: Sara, 03003333333, Street 1\n'
                  'Address (changed): Sara, 03003333333, Street 2\nAddress (badla gaya): Sara, x\nTime: 30')
        other = SaleOrder.objects.create(
            customer=Customer.objects.create(name='B'), warehouse=order.warehouse, notes='Address: B, 0300, Road')
        wipe_customer_account(self.user)
        order.refresh_from_db(), other.refresh_from_db()
        self.assertEqual(order.notes, 'APP ORDER\nPayment: cod\nTime: 30')
        self.assertIn('Road', other.notes)

    def test_old_deleted_accounts_cleanup(self):
        from importlib import import_module
        from django.apps import apps
        gone = Customer.objects.create(name='Deleted User')
        wh = Warehouse.objects.first()
        a = SaleOrder.objects.create(customer=gone, warehouse=wh, notes='X\nAddress: Old, 0300, Lane')
        b = SaleOrder.objects.create(customer=self.customer, warehouse=wh, notes='Address: keep')
        import_module('app.migrations.0075_scrub_deleted_addresses').scrub(apps, None)
        a.refresh_from_db(), b.refresh_from_db()
        self.assertEqual((a.notes, b.notes), ('X', 'Address: keep'))
