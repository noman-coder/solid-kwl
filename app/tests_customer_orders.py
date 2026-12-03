"""
Phase C9 tests: api/customer/orders/ (list), orders/{id}/ (detail), cancel/, reorder/, address/.

Run:  python manage.py test app.tests_customer_orders -v 2

Cache locmem par override hai (Redis ki zaroorat nahi). Koi nayi migration nahi.
"""
from decimal import Decimal
from unittest import mock

from django.contrib.auth.models import User
from django.urls import reverse
from django.utils import timezone

from app.models import (CustomerAddress, CustomerCart, DeliveryInfo, Inventory, OrderReview, Product, RiderProfile,
                        SaleOrder, SaleOrderItem, Warehouse)
from app.tests_customer_cart import CartBase
from app.tests_customer_home import make_store

D = Decimal
ORDERS = 'customer_api_orders'
DETAIL = 'customer_api_order_detail'
CANCEL = 'customer_api_order_cancel'
REORDER = 'customer_api_order_reorder'
ADDRESS = 'customer_api_order_address'
CART = 'customer_api_cart'


class OrdersBase(CartBase):
    def setUp(self):
        super().setUp()
        self.vp, _ = make_store('Shop', fee=D('50'))
        self.p = self.item(self.vp, 'Cola', price='100', stock=10)
        self.wh = Warehouse.objects.get_or_create(name='Main')[0]
        self.seq = 0

    def make_order(self, profile=None, status='pending', qty=2, product=None, vendor=True, **extra):
        profile = profile or self.a
        product = product or self.p
        self.seq += 1
        order = SaleOrder.objects.create(
            customer=profile.customer, warehouse=self.wh, status=status,
            vendor=self.vp.vendor if vendor else None, delivery_fee=D('50'), payment_method='cod',
            notes='📱 APP ORDER\nPayment: cod\nDelivery: standard\nDelivery Charge: Rs. 50\nTime: 30-45 min\n'
                  'Address: Ali, 0300, House 1, Gulberg, Lahore',
            **extra)
        SaleOrderItem.objects.create(order=order, product=product, qty=qty, price=product.price)
        return order

    def orders(self, token=None, **params):
        return self.get(ORDERS, token=token or self.ta, **params)

    def detail(self, order, token=None):
        return self.client.get(reverse(DETAIL, args=[order.pk]), HTTP_AUTHORIZATION=f'Bearer {token or self.ta}')

    def act(self, name, order, body=None, token=None):
        return self.client.post(reverse(name, args=[order.pk]), __import__('json').dumps(body or {}),
                                content_type='application/json', HTTP_AUTHORIZATION=f'Bearer {token or self.ta}')

    def rider(self, phone=None):
        self.rcount = getattr(self, 'rcount', 0) + 1
        phone = phone or ('03211234567' if self.rcount == 1 else f'0322{self.rcount:07d}')
        u = User.objects.create_user('rider_' + phone, f'{phone}@x.com', 'pw-123456')
        return RiderProfile.objects.create(user=u, name='Rana', phone=phone, vehicle='Bike', is_online=True)


class OrdersAuthTests(OrdersBase):
    def test_login_required(self):
        o = self.make_order()
        self.assertEqual(self.get(ORDERS).status_code, 401)
        self.assertEqual(self.client.get(reverse(DETAIL, args=[o.pk])).status_code, 401)
        for name in (CANCEL, REORDER, ADDRESS):
            self.assertEqual(self.client.post(reverse(name, args=[o.pk]), '{}',
                                              content_type='application/json').status_code, 401)

    def test_wrong_method(self):
        o = self.make_order()
        self.assertEqual(self.post(ORDERS, {}, self.ta).status_code, 405)
        r = self.client.get(reverse(CANCEL, args=[o.pk]), HTTP_AUTHORIZATION=f'Bearer {self.ta}')
        self.assertEqual(r.status_code, 405)


class OrdersListTests(OrdersBase):
    def test_empty(self):
        d = self.orders().json()
        self.assertEqual(d['orders'], [])
        self.assertEqual(d['counts'], {'active': 0, 'past': 0})
        self.assertFalse(d['has_more'])

    def test_not_cached_and_shape(self):
        self.make_order()
        r = self.orders()
        self.assertEqual(r['Cache-Control'], 'no-store')
        row = r.json()['orders'][0]
        for key in ('id', 'order_no', 'status', 'stage', 'status_label', 'is_active', 'store', 'items_count',
                    'items_preview', 'thumb', 'total', 'currency', 'payment_method', 'trackable', 'created_at'):
            self.assertIn(key, row)
        self.assertEqual(row['status'], 'pending')
        self.assertEqual(row['total'], 250)          # 2 x 100 + 50 delivery
        self.assertEqual(row['items_count'], 2)
        self.assertEqual(row['store']['name'], 'Shop')

    def test_active_and_past_tabs(self):
        self.make_order(status='pending')
        self.make_order(status='confirmed')
        self.make_order(status='delivered')
        self.make_order(status='invoiced')
        self.make_order(status='cancelled')
        act = self.orders(tab='active').json()
        past = self.orders(tab='past').json()
        self.assertEqual(sorted(o['status'] for o in act['orders']), ['confirmed', 'pending'])
        self.assertEqual(sorted(o['status'] for o in past['orders']), ['cancelled', 'delivered', 'delivered'])
        self.assertEqual(act['counts'], {'active': 2, 'past': 3})

    def test_default_tab_is_active_and_bad_tab(self):
        self.make_order()
        self.assertEqual(self.orders().json()['tab'], 'active')
        r = self.orders(tab='junk')
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()['code'], 'bad_tab')

    def test_only_my_orders(self):
        self.make_order(self.a)
        self.make_order(self.b)
        self.assertEqual(len(self.orders(token=self.ta).json()['orders']), 1)
        self.assertEqual(len(self.orders(token=self.tb).json()['orders']), 1)

    def test_pagination(self):
        for _ in range(12):
            self.make_order()
        p1 = self.orders(page=1).json()
        p2 = self.orders(page=2).json()
        self.assertEqual(len(p1['orders']), 10)
        self.assertTrue(p1['has_more'])
        self.assertEqual(len(p2['orders']), 2)
        self.assertFalse(p2['has_more'])
        ids = [o['id'] for o in p1['orders']] + [o['id'] for o in p2['orders']]
        self.assertEqual(len(set(ids)), 12)

    def test_bad_page_falls_back_to_first(self):
        self.make_order()
        self.assertEqual(self.orders(page='abc').json()['page'], 1)
        self.assertEqual(self.orders(page=0).json()['page'], 1)

    def test_placed_order_appears(self):
        self.assertEqual(self.add(self.p.pk, 2).status_code, 200)
        r = self.post('customer_api_order_place',
                      {'idempotency_key': 'key-orders-0001', 'payment_method': 'cod', 'delivery_type': 'standard'},
                      self.ta)
        self.assertEqual(r.status_code, 200, r.content)
        row = self.orders().json()['orders'][0]
        self.assertEqual(row['order_no'], r.json()['order']['order_no'])
        self.assertEqual(row['total'], r.json()['order']['total'])


class OrderDetailTests(OrdersBase):
    def test_detail_shape_and_bill(self):
        o = self.make_order()
        r = self.detail(o)
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r['Cache-Control'], 'no-store')
        d = r.json()['order']
        for key in ('items', 'bill', 'payment', 'store', 'timeline', 'can_cancel', 'can_reorder', 'rider',
                    'delivery', 'eta', 'trackable', 'can_edit_address', 'rated', 'can_rate'):
            self.assertIn(key, d)
        self.assertEqual(d['bill']['subtotal'], 200)
        self.assertEqual(d['bill']['delivery_fee'], 50)
        self.assertEqual(d['bill']['total'], 250)
        self.assertEqual(d['items'][0]['quantity'], 2)
        self.assertEqual(d['items'][0]['line_total'], 200)
        self.assertEqual(d['payment']['label'], 'Cash on Delivery')
        self.assertEqual(d['delivery']['address'], 'Ali, 0300, House 1, Gulberg, Lahore')
        self.assertEqual(d['store']['phone'], self.vp.vendor.contact_number)
        self.assertEqual(d['eta'], f'{self.vp.delivery_time_min}-{self.vp.delivery_time_max} min')

    def test_addresses_listed_only_when_editable(self):
        d = self.detail(self.make_order(status='pending')).json()['order']
        self.assertTrue(d['can_edit_address'])
        self.assertEqual(len(d['addresses']), 1)
        self.assertEqual(d['addresses'][0]['city'], 'Lahore')
        d = self.detail(self.make_order(status='confirmed')).json()['order']
        self.assertFalse(d['can_edit_address'])
        self.assertEqual(d['addresses'], [])

    def test_other_customers_order_is_json_404(self):
        o = self.make_order(self.a)
        r = self.detail(o, token=self.tb)
        self.assertEqual(r.status_code, 404)
        self.assertEqual(r.json()['code'], 'not_found')
        self.assertEqual(self.detail(SaleOrder(pk=999999)).status_code, 404)

    def test_discount_and_coupon_in_bill(self):
        o = self.make_order(discount_value=D('20'), coupon_code='SAVE10')
        b = self.detail(o).json()['order']['bill']
        self.assertEqual(b['discount'], 20)
        self.assertEqual(b['coupon_code'], 'SAVE10')
        self.assertEqual(b['total'], 230)

    def test_timeline_steps(self):
        steps = lambda o: [(s['key'], s['done'], s['current']) for s in self.detail(o).json()['order']['timeline']]
        pending = steps(self.make_order(status='pending'))
        self.assertEqual(pending[0], ('placed', True, True))
        self.assertTrue(all(not done for _k, done, _c in pending[1:]))
        confirmed = self.detail(self.make_order(status='confirmed')).json()['order']
        self.assertEqual(confirmed['stage'], 'accepted')
        self.assertEqual(confirmed['current_step'], 1)
        ready = self.detail(self.make_order(status='ready')).json()['order']
        self.assertEqual(ready['stage'], 'ready')
        self.assertEqual(ready['current_step'], 2)

    def test_delivered_and_invoiced_show_delivered(self):
        for st in ('delivered', 'invoiced'):
            d = self.detail(self.make_order(status=st)).json()['order']
            self.assertEqual(d['status'], 'delivered')
            self.assertEqual(d['stage'], 'delivered')
            self.assertTrue(all(s['done'] for s in d['timeline']))
            self.assertFalse(d['is_active'])
            self.assertEqual(d['eta'], '')

    def test_cancelled_by_customer_vs_rejected_by_store(self):
        c = self.detail(self.make_order(status='cancelled')).json()['order']
        self.assertEqual(c['stage'], 'cancelled')
        self.assertFalse(c['rejected'])
        self.assertEqual(c['refund_note'], '')
        self.assertEqual([s['key'] for s in c['timeline']], ['placed', 'cancelled'])
        rej = self.detail(self.make_order(status='cancelled', reject_reason='Stock nahi')).json()['order']
        self.assertEqual(rej['stage'], 'rejected')
        self.assertTrue(rej['rejected'])
        self.assertEqual(rej['reject_reason'], 'Stock nahi')
        self.assertIn('Cash on Delivery', rej['refund_note'])

    def test_rider_info_and_phone_privacy(self):
        o = self.make_order(status='ready')
        rider = self.rider()
        di = DeliveryInfo.objects.create(sale_order=o, rider=rider, status='assigned', delivery_type='local_rider')
        d = self.detail(o).json()['order']
        self.assertEqual(d['stage'], 'rider_assigned')
        self.assertEqual(d['rider']['name'], 'Rana')
        self.assertEqual(d['rider']['phone'], '03211234567')
        self.assertFalse(d['trackable'])

        DeliveryInfo.objects.filter(pk=di.pk).update(status='in_transit', picked_up_at=timezone.now())
        d = self.detail(o).json()['order']
        self.assertEqual(d['stage'], 'on_way')
        self.assertTrue(d['trackable'])
        self.assertTrue(d['timeline'][3]['done'])

        # delivered ke baad rider ka phone nahi
        SaleOrder.objects.filter(pk=o.pk).update(status='delivered')
        DeliveryInfo.objects.filter(pk=di.pk).update(status='delivered', delivered_at=timezone.now())
        d = self.detail(o).json()['order']
        self.assertEqual(d['rider']['name'], 'Rana')
        self.assertEqual(d['rider']['phone'], '')
        self.assertFalse(d['trackable'])

    def test_no_rider_when_not_assigned(self):
        self.assertIsNone(self.detail(self.make_order()).json()['order']['rider'])

    def test_pickup_order_timeline_has_no_rider_step(self):
        o = self.make_order(status='ready')
        DeliveryInfo.objects.create(sale_order=o, delivery_type='customer_pickup', status='pending')
        keys = [s['key'] for s in self.detail(o).json()['order']['timeline']]
        self.assertEqual(keys, ['placed', 'accepted', 'ready', 'delivered'])
        self.assertFalse(self.detail(o).json()['order']['can_edit_address'])

    def test_online_payment_number_only_while_active(self):
        o = self.make_order(status='pending')
        SaleOrder.objects.filter(pk=o.pk).update(payment_method='jazzcash')
        with mock.patch('app.customer.views_customer_orders.get_payment_options',
                        return_value=([('cod', '💵 Cash on Delivery', ''), ('jazzcash', '📱 JazzCash', '')],
                                      {'jazzcash': '03001234567'})):
            p = self.detail(o).json()['order']['payment']
            self.assertTrue(p['is_online'])
            self.assertEqual(p['label'], 'JazzCash')
            self.assertEqual(p['number'], '03001234567')
            SaleOrder.objects.filter(pk=o.pk).update(status='delivered')
            self.assertEqual(self.detail(o).json()['order']['payment']['number'], '')

    def test_rating_flags(self):
        o = self.make_order(status='delivered')
        d = self.detail(o).json()['order']
        self.assertTrue(d['can_rate'])
        self.assertFalse(d['rated'])
        OrderReview.objects.create(sale_order=o, vendor=self.vp.vendor, vendor_rating=5)
        d = self.detail(o).json()['order']
        self.assertFalse(d['can_rate'])
        self.assertTrue(d['rated'])
        self.assertFalse(self.detail(self.make_order(status='pending')).json()['order']['can_rate'])


class OrderCancelTests(OrdersBase):
    def test_cancel_pending_store_order(self):
        o = self.make_order()
        r = self.act(CANCEL, o, {'reason': 'Galti se ho gaya'})
        self.assertEqual(r.status_code, 200, r.content)
        d = r.json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['order']['status'], 'cancelled')
        self.assertFalse(d['order']['can_cancel'])
        o.refresh_from_db()
        self.assertEqual(o.status, 'cancelled')
        self.assertIn('Galti se ho gaya', o.notes)

    def test_cancel_without_reason(self):
        o = self.make_order()
        self.assertEqual(self.act(CANCEL, o).status_code, 200)

    def test_cancel_calls_notifications(self):
        o = self.make_order()
        with mock.patch('app.customer.views_customer_orders.store_orders.notify_admins') as adm, \
                mock.patch('app.customer.views_customer_orders.store_orders.notify_vendor_user') as ven, \
                mock.patch('app.vendor_push.notify_order_cancelled') as push:
            self.assertEqual(self.act(CANCEL, o).status_code, 200)
        self.assertTrue(adm.called)
        self.assertTrue(ven.called)
        push.assert_called_once_with(o.pk)

    def test_cancel_ok_even_if_notifications_fail(self):
        o = self.make_order()
        with mock.patch('app.customer.views_customer_orders.store_orders.notify_admins', side_effect=RuntimeError('x')), \
                mock.patch('app.vendor_push.notify_order_cancelled', side_effect=RuntimeError('y')):
            self.assertEqual(self.act(CANCEL, o).status_code, 200)
        o.refresh_from_db()
        self.assertEqual(o.status, 'cancelled')

    def test_store_order_confirmed_cannot_cancel(self):
        o = self.make_order(status='confirmed')
        r = self.act(CANCEL, o)
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'not_cancellable')
        self.assertIn('store se rabta', r.json()['error'].lower())
        o.refresh_from_db()
        self.assertEqual(o.status, 'confirmed')

    def test_shop_own_order_confirmed_can_cancel(self):
        o = self.make_order(status='confirmed', vendor=False)
        self.assertEqual(self.act(CANCEL, o).status_code, 200)

    def test_later_statuses_cannot_cancel(self):
        for st in ('processing', 'ready', 'delivered', 'invoiced'):
            o = self.make_order(status=st)
            self.assertEqual(self.act(CANCEL, o).status_code, 409, st)

    def test_double_cancel(self):
        o = self.make_order()
        self.assertEqual(self.act(CANCEL, o).status_code, 200)
        r = self.act(CANCEL, o)
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'already_cancelled')

    def test_cannot_cancel_others_order(self):
        o = self.make_order(self.a)
        r = self.act(CANCEL, o, token=self.tb)
        self.assertEqual(r.status_code, 404)
        o.refresh_from_db()
        self.assertEqual(o.status, 'pending')

    def test_detail_flags_match(self):
        self.assertTrue(self.detail(self.make_order()).json()['order']['can_cancel'])
        d = self.detail(self.make_order(status='confirmed')).json()['order']
        self.assertFalse(d['can_cancel'])
        self.assertIn('rabta', d['cancel_hint'])


class OrderReorderTests(OrdersBase):
    def test_reorder_fills_empty_cart(self):
        o = self.make_order(qty=3)
        r = self.act(REORDER, o)
        self.assertEqual(r.status_code, 200, r.content)
        d = r.json()
        self.assertEqual(d['added'], 1)
        self.assertEqual(d['skipped'], [])
        self.assertEqual(d['cart']['count'], 3)
        self.assertEqual(self.cart()['count'], 3)

    def test_uses_todays_price(self):
        o = self.make_order(qty=1)
        Product.objects.filter(pk=self.p.pk).update(price=D('120'))
        self.assertEqual(self.act(REORDER, o).status_code, 200)
        self.assertEqual(self.cart()['subtotal'], 120)

    def test_quantity_capped_to_stock(self):
        o = self.make_order(qty=8)
        Inventory.objects.filter(product=self.p).update(stock=3)
        d = self.act(REORDER, o).json()
        self.assertEqual(d['cart']['count'], 3)
        self.assertEqual(d['reduced'], [{'name': 'Cola', 'wanted': 8, 'got': 3}])

    def test_out_of_stock_skipped_and_rest_added(self):
        p2 = self.item(self.vp, 'Chips', price='50', stock=5)
        o = self.make_order(qty=1)
        SaleOrderItem.objects.create(order=o, product=p2, qty=2, price=p2.price)
        Inventory.objects.filter(product=self.p).update(stock=0)
        d = self.act(REORDER, o).json()
        self.assertEqual(d['added'], 1)
        self.assertEqual(d['skipped'], [{'name': 'Cola', 'reason': 'Stock khatam'}])
        self.assertEqual(self.cart()['count'], 2)

    def test_inactive_product_skipped(self):
        p2 = self.item(self.vp, 'Chips', price='50', stock=5)
        o = self.make_order(qty=1)
        SaleOrderItem.objects.create(order=o, product=p2, qty=1, price=p2.price)
        Product.objects.filter(pk=p2.pk).update(is_active=False)
        d = self.act(REORDER, o).json()
        self.assertEqual(d['added'], 1)
        self.assertEqual(d['skipped'][0]['name'], 'Chips')

    def test_nothing_available_leaves_cart_alone(self):
        self.assertEqual(self.add(self.p.pk, 1).status_code, 200)
        o = self.make_order(qty=2)
        Inventory.objects.filter(product=self.p).update(stock=0)
        r = self.act(REORDER, o, {'replace_cart': True})
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'nothing_available')
        self.assertEqual(CustomerCart.objects.get(customer=self.a.customer).items['%d' % self.p.pk]['quantity'], 1)

    def test_closed_store_skipped(self):
        o = self.make_order(qty=1)
        self.vp.store_status = 'closed'
        self.vp.save()
        r = self.act(REORDER, o)
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'nothing_available')

    def test_non_empty_cart_asks_first_then_replaces(self):
        p2 = self.item(self.vp, 'Chips', price='50', stock=5)
        self.assertEqual(self.add(p2.pk, 4).status_code, 200)
        o = self.make_order(qty=2)
        r = self.act(REORDER, o)
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'cart_not_empty')
        self.assertEqual(r.json()['cart_count'], 4)
        self.assertEqual(self.cart()['count'], 4)           # abhi kuch nahi badla
        r = self.act(REORDER, o, {'replace_cart': True})
        self.assertEqual(r.status_code, 200)
        self.assertEqual(self.cart()['count'], 2)
        self.assertEqual([i['product_id'] for i in self.cart()['items']], [self.p.pk])

    def test_cancelled_order_can_be_reordered(self):
        o = self.make_order(status='cancelled')
        self.assertEqual(self.act(REORDER, o).status_code, 200)

    def test_cannot_reorder_others_order(self):
        o = self.make_order(self.a)
        r = self.act(REORDER, o, token=self.tb)
        self.assertEqual(r.status_code, 404)
        self.assertEqual(self.cart(token=self.tb)['count'], 0)

    def test_checkout_ready_after_reorder(self):
        o = self.make_order(qty=2)
        self.act(REORDER, o)
        self.assertTrue(self.cart()['can_checkout'])


class OrderAddressTests(OrdersBase):
    def new_address(self, profile=None, line='Street 9, Model Town', city='Khanewal'):
        profile = profile or self.a
        return CustomerAddress.objects.create(customer=profile.customer, full_name='Ali', phone='03001111111',
                                              address_line_1=line, city=city, is_default=False)

    def test_change_address_on_pending(self):
        o = self.make_order()
        addr = self.new_address()
        with mock.patch('app.customer.views_customer_orders.store_orders.notify_vendor_user') as ven:
            r = self.act(ADDRESS, o, {'address_id': addr.pk})
        self.assertEqual(r.status_code, 200, r.content)
        d = r.json()['order']
        self.assertIn('Street 9, Model Town, Khanewal', d['delivery']['address'])
        self.assertTrue(ven.called)
        self.a.customer.refresh_from_db()
        self.assertEqual(self.a.customer.address, 'Street 9, Model Town, Khanewal')
        addr.refresh_from_db()
        self.assertTrue(addr.is_default)

    def test_not_allowed_after_store_accepts(self):
        o = self.make_order(status='confirmed')
        r = self.act(ADDRESS, o, {'address_id': self.new_address().pk})
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'not_editable')

    def test_pickup_order_has_no_address(self):
        o = self.make_order()
        DeliveryInfo.objects.create(sale_order=o, delivery_type='customer_pickup', status='pending')
        r = self.act(ADDRESS, o, {'address_id': self.new_address().pk})
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'pickup_order')

    def test_other_customers_address_is_404(self):
        o = self.make_order(self.a)
        theirs = self.new_address(self.b)
        r = self.act(ADDRESS, o, {'address_id': theirs.pk})
        self.assertEqual(r.status_code, 404)
        self.assertEqual(r.json()['code'], 'address_not_found')

    def test_other_customers_order_is_404(self):
        o = self.make_order(self.a)
        mine = self.new_address(self.b)
        self.assertEqual(self.act(ADDRESS, o, {'address_id': mine.pk}, token=self.tb).status_code, 404)

    def test_missing_address_id(self):
        o = self.make_order()
        r = self.act(ADDRESS, o, {})
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()['code'], 'bad_address')
