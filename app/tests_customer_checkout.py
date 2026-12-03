"""
Phase C8-A tests: api/customer/checkout/, coupon/apply/, coupon/remove/, orders/place/.

Run:  python manage.py test app.tests_customer_checkout -v 2

Cache locmem par override hai (Redis ki zaroorat nahi). Migration 0068 (CustomerOrderKey) chahiye.
"""
from decimal import Decimal

from app.models import (Coupon, CouponRedemption, CustomerAddress, CustomerCart, CustomerOrderKey, Inventory,
                        SaleOrder, Warehouse)
from app.tests_customer_cart import CartBase
from app.tests_customer_home import make_store

D = Decimal
CHECKOUT = 'customer_api_checkout'
APPLY = 'customer_api_coupon_apply'
REMOVE = 'customer_api_coupon_remove'
PLACE = 'customer_api_order_place'


class CheckoutBase(CartBase):
    def setUp(self):
        super().setUp()
        self.vp, _ = make_store('Shop', fee=D('50'))
        self.p = self.item(self.vp, 'Cola', price='100', stock=10)
        self.keyn = 0

    def key(self):
        self.keyn += 1
        return f'key-{self.keyn:08d}'

    def fill(self, qty=2, token=None):
        self.assertEqual(self.add(self.p.pk, qty, token=token).status_code, 200)

    def checkout(self, token=None, **params):
        return self.get(CHECKOUT, token=token or self.ta, **params)

    def place(self, token=None, key=None, **extra):
        body = {'idempotency_key': key or self.key(), 'payment_method': 'cod', 'delivery_type': 'standard'}
        body.update(extra)
        return self.post(PLACE, body, token or self.ta)

    def coupon(self, code='SAVE10', **kw):
        vals = dict(code=code, discount_type=Coupon.TYPE_PERCENT, value=D('10'), per_customer_limit=1)
        vals.update(kw)
        return Coupon.objects.create(**vals)


class CheckoutAuthTests(CheckoutBase):
    def test_login_required(self):
        self.assertEqual(self.get(CHECKOUT).status_code, 401)
        for name in (APPLY, REMOVE, PLACE):
            self.assertEqual(self.post(name, {}).status_code, 401)

    def test_wrong_method(self):
        self.assertEqual(self.post(CHECKOUT, {}, self.ta).status_code, 405)


class CheckoutSummaryTests(CheckoutBase):
    def test_empty_cart(self):
        c = self.checkout().json()['checkout']
        self.assertFalse(c['can_place'])
        self.assertEqual(c['message'], 'Cart khali hai')
        self.assertEqual(c['bill']['total'], 0)

    def test_summary_shape_and_total(self):
        self.fill(2)
        r = self.checkout()
        self.assertEqual(r['Cache-Control'], 'no-store')
        c = r.json()['checkout']
        for key in ('cart', 'can_place', 'message', 'addresses', 'address', 'delivery', 'payment', 'coupon', 'bill',
                    'otp', 'store', 'currency'):
            self.assertIn(key, c)
        self.assertTrue(c['can_place'])
        self.assertEqual(c['bill']['subtotal'], 200)
        self.assertEqual(c['bill']['delivery_fee'], 50)
        self.assertEqual(c['bill']['total'], 250)
        self.assertEqual(c['address']['city'], 'Lahore')
        self.assertEqual(c['payment']['methods'][0]['value'], 'cod')
        self.assertEqual(c['delivery']['selected'], 'standard')

    def test_total_matches_cart(self):
        self.fill(3)
        cart = self.cart()
        c = self.checkout().json()['checkout']
        self.assertEqual(c['bill']['total'], cart['total'])

    def test_other_customer_address_is_404(self):
        self.fill()
        theirs = CustomerAddress.objects.filter(customer=self.b.customer).first()
        r = self.checkout(address_id=theirs.pk)
        self.assertEqual(r.status_code, 404)
        self.assertEqual(r.json()['code'], 'address_not_found')

    def test_unknown_delivery_type_falls_back(self):
        self.fill()
        c = self.checkout(delivery_type='express').json()['checkout']
        self.assertEqual(c['delivery']['selected'], 'standard')      # vendor store: sirf standard

    def test_cart_issue_blocks_place(self):
        self.fill(2)
        Inventory.objects.filter(product=self.p).update(stock=0)
        c = self.checkout().json()['checkout']
        self.assertFalse(c['can_place'])


class CouponTests(CheckoutBase):
    def test_apply_percent(self):
        self.fill(2)
        self.coupon()
        r = self.post(APPLY, {'code': ' save10 '}, self.ta)
        self.assertEqual(r.status_code, 200)
        d = r.json()
        self.assertEqual(d['coupon']['code'], 'SAVE10')
        self.assertEqual(d['bill']['discount'], 20)
        self.assertEqual(d['bill']['total'], 230)

    def test_bad_code(self):
        self.fill()
        r = self.post(APPLY, {'code': 'NOPE'}, self.ta)
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()['code'], 'coupon_invalid')

    def test_empty_code(self):
        self.fill()
        self.assertEqual(self.post(APPLY, {'code': ''}, self.ta).status_code, 400)

    def test_min_order(self):
        self.fill(1)
        self.coupon(min_order=D('500'))
        r = self.post(APPLY, {'code': 'SAVE10'}, self.ta)
        self.assertEqual(r.status_code, 400)
        self.assertIn('500', r.json()['error'])

    def test_expired_and_inactive(self):
        from datetime import timedelta
        from django.utils import timezone
        self.fill()
        self.coupon('OLD1', valid_until=timezone.now() - timedelta(days=1))
        self.coupon('OFF1', is_active=False)
        self.assertEqual(self.post(APPLY, {'code': 'OLD1'}, self.ta).status_code, 400)
        self.assertEqual(self.post(APPLY, {'code': 'OFF1'}, self.ta).status_code, 400)

    def test_empty_cart(self):
        self.coupon()
        self.assertEqual(self.post(APPLY, {'code': 'SAVE10'}, self.ta).status_code, 409)

    def test_free_delivery(self):
        self.fill(2)
        self.coupon('FREEDEL', discount_type=Coupon.TYPE_FREE_DELIVERY, value=D('0'))
        d = self.post(APPLY, {'code': 'FREEDEL'}, self.ta).json()
        self.assertEqual(d['bill']['delivery_waived'], 50)
        self.assertEqual(d['bill']['total'], 200)

    def test_throttle(self):
        self.fill()
        for _ in range(10):
            self.post(APPLY, {'code': 'NOPE'}, self.ta)
        r = self.post(APPLY, {'code': 'NOPE'}, self.ta)
        self.assertEqual(r.status_code, 429)

    def test_remove(self):
        self.fill(2)
        d = self.post(REMOVE, {}, self.ta).json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['bill']['discount'], 0)
        self.assertEqual(d['bill']['total'], 250)

    def test_checkout_with_coupon_param(self):
        self.fill(2)
        self.coupon()
        c = self.checkout(coupon='save10').json()['checkout']
        self.assertTrue(c['coupon']['applied'])
        self.assertEqual(c['bill']['total'], 230)

    def test_checkout_with_bad_coupon_blocks_place(self):
        self.fill(2)
        c = self.checkout(coupon='NOPE').json()['checkout']
        self.assertFalse(c['can_place'])
        self.assertTrue(c['coupon']['error'])
        self.assertEqual(c['bill']['total'], 250)


class PlaceOrderTests(CheckoutBase):
    def test_place_creates_order_like_web(self):
        self.fill(2)
        with self.captureOnCommitCallbacks(execute=True):
            r = self.place()
        self.assertEqual(r.status_code, 201)
        d = r.json()
        self.assertTrue(d['ok'])
        self.assertFalse(d['duplicate'])
        o = SaleOrder.objects.get(pk=d['order']['id'])
        self.assertEqual(o.customer, self.a.customer)
        self.assertEqual(o.status, 'pending')
        self.assertEqual(o.vendor_id, self.vp.vendor_id)
        self.assertEqual(o.payment_method, 'cod')
        self.assertEqual(o.delivery_fee, D('50'))
        self.assertEqual(o.items.count(), 1)
        self.assertEqual(o.items.first().qty, 2)
        self.assertEqual(d['order']['total'], 250)
        self.assertEqual(d['order']['items_count'], 2)
        self.assertEqual(d['order']['store']['name'], 'Shop')
        self.assertIn('APP ORDER', o.notes)

    def test_cart_cleared_after_order(self):
        self.fill(2)
        self.place()
        self.assertEqual(self.cart()['items'], [])
        self.assertEqual(CustomerCart.objects.get(customer=self.a.customer).items, {})

    def test_double_tap_same_key_one_order(self):
        self.fill(2)
        k = self.key()
        r1 = self.place(key=k)
        r2 = self.place(key=k)
        self.assertEqual(r1.status_code, 201)
        self.assertEqual(r2.status_code, 200)
        self.assertTrue(r2.json()['duplicate'])
        self.assertEqual(r1.json()['order']['id'], r2.json()['order']['id'])
        self.assertEqual(SaleOrder.objects.filter(customer=self.a.customer).count(), 1)
        self.assertEqual(CustomerOrderKey.objects.filter(customer=self.a.customer).count(), 1)

    def test_new_key_right_after_is_blocked_by_30s_rule(self):
        self.fill(2)
        self.place()
        self.fill(1)
        r = self.place()
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'duplicate_recent')
        self.assertEqual(SaleOrder.objects.filter(customer=self.a.customer).count(), 1)

    def test_same_key_other_customer_is_separate(self):
        self.fill(1, token=self.ta)
        self.fill(1, token=self.tb)
        k = self.key()
        self.assertEqual(self.place(token=self.ta, key=k).status_code, 201)
        self.assertEqual(self.place(token=self.tb, key=k).status_code, 201)

    def test_bad_key(self):
        self.fill()
        for k in ('', 'short', 'has space in it!!', 'x' * 70):
            r = self.post(PLACE, {'idempotency_key': k, 'payment_method': 'cod'}, self.ta)
            self.assertEqual(r.status_code, 400)
            self.assertEqual(r.json()['code'], 'bad_key')

    def test_empty_cart(self):
        r = self.place()
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'empty_cart')
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_bad_payment_method(self):
        self.fill()
        r = self.place(payment_method='bitcoin')
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()['code'], 'bad_payment')

    def test_out_of_stock_no_order(self):
        self.fill(2)
        Inventory.objects.filter(product=self.p).update(stock=1)
        r = self.place()
        self.assertEqual(r.status_code, 409)
        self.assertIn(r.json()['code'], ('cart_invalid', 'out_of_stock'))
        self.assertEqual(SaleOrder.objects.count(), 0)
        self.assertEqual(CustomerOrderKey.objects.count(), 0)

    def test_stock_zero_no_order(self):
        self.fill(1)
        Inventory.objects.filter(product=self.p).update(stock=0)
        self.assertEqual(self.place().status_code, 409)
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_closed_store_no_order(self):
        self.fill(1)
        self.vp.store_status = 'closed'
        self.vp.save()
        r = self.place()
        self.assertEqual(r.status_code, 409)
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_min_order_no_order(self):
        self.vp.min_order_amount = D('500')
        self.vp.save()
        self.fill(1)
        r = self.place()
        self.assertEqual(r.status_code, 409)
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_other_customer_address_is_404(self):
        self.fill()
        theirs = CustomerAddress.objects.filter(customer=self.b.customer).first()
        r = self.place(address_id=theirs.pk)
        self.assertEqual(r.status_code, 404)
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_no_address(self):
        self.fill()
        CustomerAddress.objects.filter(customer=self.a.customer).delete()
        r = self.place()
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()['code'], 'no_address')

    def test_chosen_address_becomes_delivery_address(self):
        self.fill()
        a2 = CustomerAddress.objects.create(customer=self.a.customer, full_name='Ali', phone='03001111111',
                                            address_line_1='Flat 9, DHA', city='Lahore', is_default=False)
        r = self.place(address_id=a2.pk)
        self.assertEqual(r.status_code, 201)
        self.a.customer.refresh_from_db()
        self.assertEqual(self.a.customer.address, 'Flat 9, DHA, Lahore')
        a2.refresh_from_db()
        self.assertTrue(a2.is_default)
        o = SaleOrder.objects.get(pk=r.json()['order']['id'])
        self.assertIn('Flat 9, DHA', o.notes)

    def test_expected_total_mismatch_blocks(self):
        self.fill(2)
        r = self.place(expected_total=999)
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'price_changed')
        self.assertEqual(r.json()['checkout']['bill']['total'], 250)
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_expected_total_match_ok(self):
        self.fill(2)
        self.assertEqual(self.place(expected_total=250).status_code, 201)

    def test_coupon_discount_and_redemption(self):
        self.fill(2)
        self.coupon()
        r = self.place(coupon='save10')
        self.assertEqual(r.status_code, 201)
        o = SaleOrder.objects.get(pk=r.json()['order']['id'])
        self.assertEqual(o.discount_value, D('20.00'))
        self.assertEqual(o.coupon_code, 'SAVE10')
        self.assertEqual(r.json()['order']['total'], 230)
        self.assertEqual(CouponRedemption.objects.filter(sale_order=o).count(), 1)

    def test_free_delivery_coupon(self):
        self.fill(2)
        self.coupon('FREEDEL', discount_type=Coupon.TYPE_FREE_DELIVERY, value=D('0'))
        r = self.place(coupon='FREEDEL')
        self.assertEqual(r.status_code, 201)
        o = SaleOrder.objects.get(pk=r.json()['order']['id'])
        self.assertEqual(o.delivery_fee, D('0.00'))
        self.assertEqual(r.json()['order']['total'], 200)

    def test_bad_coupon_blocks_order(self):
        self.fill(2)
        r = self.place(coupon='NOPE')
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'coupon_invalid')
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_coupon_per_customer_limit(self):
        self.fill(2)
        self.coupon()
        self.assertEqual(self.place(coupon='SAVE10').status_code, 201)
        SaleOrder.objects.filter(customer=self.a.customer).update(status='delivered')   # 30s rule se bacho
        self.fill(2)
        r = self.place(coupon='SAVE10')
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'coupon_invalid')

    def test_otp_required_blocks_when_not_verified(self):
        from django.test import override_settings
        self.fill()
        with override_settings(ORDER_OTP_REQUIRED=True):
            r = self.place()
        self.assertEqual(r.status_code, 403)
        self.assertEqual(r.json()['code'], 'otp_required')
        self.assertEqual(SaleOrder.objects.count(), 0)

    def test_other_customers_cart_untouched(self):
        self.fill(1, token=self.ta)
        self.fill(2, token=self.tb)
        self.assertEqual(self.place(token=self.ta).status_code, 201)
        self.assertEqual(len(self.cart(token=self.tb)['items']), 1)
        self.assertEqual(self.cart(token=self.tb)['items'][0]['quantity'], 2)

    def test_order_visible_only_to_owner(self):
        self.fill()
        r = self.place()
        o = SaleOrder.objects.get(pk=r.json()['order']['id'])
        self.assertEqual(o.customer, self.a.customer)
        self.assertEqual(SaleOrder.objects.filter(customer=self.b.customer).count(), 0)

    def test_hooks_failing_never_block_order(self):
        from unittest import mock
        self.fill(2)
        with mock.patch('app.customer.store_orders.notify_vendor_new_order', side_effect=RuntimeError('boom')), \
             mock.patch('app.customer.store_orders.notify_admins', side_effect=RuntimeError('boom')):
            with self.captureOnCommitCallbacks(execute=True):
                r = self.place()
        self.assertEqual(r.status_code, 201)
        self.assertEqual(SaleOrder.objects.count(), 1)
