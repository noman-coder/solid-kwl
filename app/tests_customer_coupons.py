"""
Phase C13 tests: api/customer/coupons/ aur api/customer/offers/.

Run:  python manage.py test app.tests_customer_coupons -v 2

Cache locmem par override hai (Redis ki zaroorat nahi). Koi migration nahi (maujooda tables).
"""
from datetime import timedelta
from decimal import Decimal

from django.utils import timezone

from app.models import Coupon, CouponRedemption, Inventory, Product, ProductOffer, SaleOrder, Warehouse
from app.tests_customer_checkout import CheckoutBase
from app.tests_customer_home import HomeBase, make_store

D = Decimal
COUPONS = 'customer_api_coupons'
OFFERS = 'customer_api_offers'


def _wh():
    return Warehouse.objects.get_or_create(name='Main')[0]


def codes(resp):
    return [i['code'] for i in resp.json()['items']]


class CouponBase(CheckoutBase):
    """CheckoutBase: ek store 'Shop' (fee 50), product Cola Rs.100, customer A / B ke token (self.ta / self.tb)."""

    def mk(self, code, **kw):
        vals = dict(code=code, discount_type=Coupon.TYPE_PERCENT, value=D('10'), per_customer_limit=1)
        vals.update(kw)
        return Coupon.objects.create(**vals)

    def list(self, tab='available', token=None, **params):
        return self.get(COUPONS, token=token or self.ta, tab=tab, **params)

    def use(self, coupon, customer, status='pending', amount='10'):
        """Coupon ka istemal likho (order seedha bana kar, checkout chalaye baghair)."""
        n = SaleOrder.objects.count() + 1
        order = SaleOrder.objects.create(order_no=f'T{n:05d}', customer=customer, status=status, warehouse=_wh())
        return CouponRedemption.objects.create(coupon=coupon, customer=customer, sale_order=order,
                                               discount_amount=D(amount), funded_by=coupon.funded_by)


class CouponAuthTests(CouponBase):
    def test_guest_gets_401(self):
        r = self.get(COUPONS)
        self.assertEqual(r.status_code, 401)
        self.assertEqual(r.json()['code'], 'auth')

    def test_bad_token_401(self):
        self.assertEqual(self.get(COUPONS, token='garbage').status_code, 401)

    def test_post_not_allowed(self):
        self.assertEqual(self.post(COUPONS, {}, self.ta).status_code, 405)

    def test_not_cached(self):
        self.assertEqual(self.list()['Cache-Control'], 'no-store')


class AvailableTests(CouponBase):
    def test_shape_and_terms(self):
        self.mk('SAVE10', title='Dus fisad off', min_order=D('300'), max_discount=D('50'), first_order_only=True,
                valid_until=timezone.now() + timedelta(days=3))
        r = self.list()
        d = r.json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['tab'], 'available')
        self.assertEqual(d['counts'], {'available': 1, 'used': 0, 'expired': 0})
        it = d['items'][0]
        for key in ('id', 'code', 'title', 'label', 'discount_type', 'value', 'max_discount', 'min_order',
                    'valid_until', 'first_order_only', 'scope', 'store_id', 'store_name', 'terms'):
            self.assertIn(key, it)
        self.assertEqual(it['code'], 'SAVE10')
        self.assertEqual(it['title'], 'Dus fisad off')
        self.assertEqual(it['min_order'], 300)
        self.assertEqual(it['scope'], 'shop')
        joined = ' | '.join(it['terms'])
        self.assertIn('300', joined)
        self.assertIn('pehle order', joined)
        self.assertNotIn('usable', it)              # for_cart nahi bheja

    def test_unknown_tab_falls_back_to_available(self):
        self.mk('A1')
        self.assertEqual(self.list(tab='whatever').json()['tab'], 'available')

    def test_hides_paused_expired_scheduled_and_used_up(self):
        now = timezone.now()
        self.mk('LIVE')
        self.mk('PAUSED', is_active=False)
        self.mk('OLD', valid_until=now - timedelta(days=1))
        self.mk('LATER', valid_from=now + timedelta(days=1))
        full = self.mk('FULL', usage_limit=1, per_customer_limit=0)
        self.use(full, self.b.customer)
        self.assertEqual(codes(self.list()), ['LIVE'])

    def test_hides_coupon_customer_already_used_up(self):
        c = self.mk('ONCE', per_customer_limit=1)
        self.mk('OPEN')
        self.use(c, self.a.customer)
        self.assertEqual(codes(self.list()), ['OPEN'])
        # B ko abhi bhi dikhta hai
        self.assertIn('ONCE', codes(self.list(token=self.tb)))

    def test_cancelled_order_gives_coupon_back(self):
        c = self.mk('ONCE', per_customer_limit=1)
        self.use(c, self.a.customer, status='cancelled')
        self.assertIn('ONCE', codes(self.list()))

    def test_first_order_only_hidden_after_first_order(self):
        self.mk('NEWBIE', first_order_only=True)
        self.assertIn('NEWBIE', codes(self.list()))
        SaleOrder.objects.create(order_no='T9', customer=self.a.customer, status='pending', warehouse=_wh())
        self.assertNotIn('NEWBIE', codes(self.list()))

    def test_vendor_coupon_of_unapproved_store_hidden(self):
        vp2, _ = make_store('Hidden', approved=False)
        self.mk('HIDDEN', vendor=vp2.vendor)
        self.mk('SHOPWIDE')
        self.assertEqual(codes(self.list()), ['SHOPWIDE'])

    def test_store_coupon_shows_store_name(self):
        self.mk('MINE', vendor=self.vp.vendor)
        it = self.list().json()['items'][0]
        self.assertEqual(it['scope'], 'store')
        self.assertEqual(it['store_id'], self.vp.pk)
        self.assertEqual(it['store_name'], 'Shop')

    def test_paging(self):
        for i in range(25):
            self.mk(f'C{i:03d}')
        d1 = self.list().json()
        self.assertEqual(len(d1['items']), 20)
        self.assertTrue(d1['has_more'])
        self.assertEqual(d1['total'], 25)
        d2 = self.list(page=2).json()
        self.assertEqual(len(d2['items']), 5)
        self.assertFalse(d2['has_more'])


class ForCartTests(CouponBase):
    def test_empty_cart_marks_cart_empty(self):
        self.mk('SAVE10')
        d = self.list(for_cart='1').json()
        self.assertTrue(d['cart_checked'])
        self.assertTrue(d['cart_empty'])
        self.assertIsNone(d['items'][0]['usable'])

    def test_usable_blocked_and_sorted(self):
        self.fill(2)                                            # subtotal 200, delivery 50
        self.mk('TENOFF')                                       # 10% = 20
        self.mk('FLAT50', discount_type=Coupon.TYPE_FIXED, value=D('50'))
        self.mk('BIGMIN', min_order=D('1000'), value=D('50'))
        d = self.list(for_cart='1').json()
        by = {i['code']: i for i in d['items']}
        self.assertTrue(by['FLAT50']['usable'])
        self.assertEqual(by['FLAT50']['saving'], 50)
        self.assertTrue(by['TENOFF']['usable'])
        self.assertEqual(by['TENOFF']['saving'], 20)
        self.assertFalse(by['BIGMIN']['usable'])
        self.assertIn('1,000', by['BIGMIN']['reason'])
        self.assertEqual(by['BIGMIN']['saving'], 0)
        self.assertEqual([i['code'] for i in d['items']], ['FLAT50', 'TENOFF', 'BIGMIN'])    # bachat ke hisab se

    def test_other_store_coupon_blocked(self):
        vp2, _ = make_store('Other')
        self.fill(2)
        self.mk('OTHERONLY', vendor=vp2.vendor)
        it = self.list(for_cart='1').json()['items'][0]
        self.assertFalse(it['usable'])
        self.assertIn('Other', it['reason'])

    def test_picker_result_matches_checkout_apply(self):
        self.fill(2)
        self.mk('TENOFF')
        it = self.list(for_cart='1').json()['items'][0]
        applied = self.post('customer_api_coupon_apply', {'code': it['code']}, self.ta).json()
        self.assertTrue(applied['ok'])
        self.assertEqual(applied['coupon']['saving'], it['saving'])


class UsedTests(CouponBase):
    def test_only_my_redemptions(self):
        c = self.mk('SAVE10', per_customer_limit=0)
        self.use(c, self.a.customer, amount='25')
        self.use(c, self.b.customer, amount='99')
        d = self.list('used').json()
        self.assertEqual(d['counts']['used'], 1)
        self.assertEqual(len(d['items']), 1)
        it = d['items'][0]
        self.assertEqual(it['code'], 'SAVE10')
        self.assertEqual(it['saving'], 25)
        self.assertFalse(it['cancelled'])
        for key in ('used_at', 'order_id', 'order_no'):
            self.assertIn(key, it)
        mine = SaleOrder.objects.get(customer=self.a.customer)
        self.assertEqual(it['order_id'], mine.pk)
        self.assertEqual(it['order_no'], mine.order_no)

    def test_other_customer_sees_only_theirs(self):
        c = self.mk('SAVE10', per_customer_limit=0)
        self.use(c, self.a.customer)
        self.assertEqual(self.list('used', token=self.tb).json()['items'], [])

    def test_cancelled_marked_with_note(self):
        c = self.mk('SAVE10')
        self.use(c, self.a.customer, status='cancelled')
        it = self.list('used').json()['items'][0]
        self.assertTrue(it['cancelled'])
        self.assertIn('wapis', it['note'])

    def test_free_delivery_saving_counts_waived(self):
        c = self.mk('FREEDEL', discount_type=Coupon.TYPE_FREE_DELIVERY, value=D('0'))
        r = self.use(c, self.a.customer, amount='0')
        CouponRedemption.objects.filter(pk=r.pk).update(delivery_waived=D('50'))
        self.assertEqual(self.list('used').json()['items'][0]['saving'], 50)

    def test_newest_first(self):
        c = self.mk('SAVE10', per_customer_limit=0)
        self.use(c, self.a.customer, amount='5')
        self.use(c, self.a.customer, amount='7')
        self.assertEqual([i['saving'] for i in self.list('used').json()['items']], [7, 5])


class ExpiredTests(CouponBase):
    def test_recently_expired_and_used_up_listed(self):
        now = timezone.now()
        self.mk('JUSTGONE', valid_until=now - timedelta(days=2))
        full = self.mk('FULL', usage_limit=1, per_customer_limit=0)
        self.use(full, self.b.customer)
        self.mk('LIVE')
        d = self.list('expired').json()
        reasons = {i['code']: i['reason'] for i in d['items']}
        self.assertEqual(reasons, {'JUSTGONE': 'expired', 'FULL': 'used_up'})
        self.assertEqual(d['counts']['expired'], 2)
        self.assertTrue(all(i['note'] for i in d['items']))

    def test_very_old_paused_scheduled_and_hidden_store_not_listed(self):
        now = timezone.now()
        vp2, _ = make_store('Hidden', approved=False)
        self.mk('ANCIENT', valid_until=now - timedelta(days=200))
        self.mk('PAUSED', is_active=False, valid_until=now - timedelta(days=1))
        self.mk('LATER', valid_from=now + timedelta(days=1), valid_until=now + timedelta(days=5))
        self.mk('HIDDEN', vendor=vp2.vendor, valid_until=now - timedelta(days=1))
        self.assertEqual(self.list('expired').json()['items'], [])

    def test_cancelled_use_does_not_count_as_used_up(self):
        full = self.mk('FULL', usage_limit=1, per_customer_limit=0)
        self.use(full, self.b.customer, status='cancelled')
        self.assertEqual(self.list('expired').json()['items'], [])
        self.assertIn('FULL', codes(self.list()))

    def test_expired_coupon_cannot_be_applied(self):
        self.fill(2)
        self.mk('JUSTGONE', valid_until=timezone.now() - timedelta(days=1))
        r = self.post('customer_api_coupon_apply', {'code': 'JUSTGONE'}, self.ta)
        self.assertEqual(r.status_code, 400)


class OffersTests(HomeBase):
    def setUp(self):
        super().setUp()
        self.vp, self.p = make_store('Shop A')
        self.vp2, self.p2 = make_store('Shop B')
        self.now = timezone.now()

    def offer(self, vp, product, pct='20', start=-1, end=5, **kw):
        return ProductOffer.objects.create(
            product=product, profile=vp, discount_percent=D(pct),
            starts_at=self.now + timedelta(hours=start), ends_at=self.now + timedelta(hours=end), **kw)

    def stock(self, product, qty=5):
        Inventory.objects.create(product=product, warehouse=_wh(), stock=qty)
        return product

    def test_guest_can_see_offers(self):
        self.stock(self.p)
        self.offer(self.vp, self.p, '20')
        r = self.get(OFFERS)
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r['Cache-Control'], 'no-store')
        d = r.json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['total'], 1)
        it = d['items'][0]
        for key in ('id', 'name', 'price', 'old_price', 'discount_percent', 'offer_percent', 'offer_ends_at',
                    'ends_in_seconds', 'in_stock', 'can_add', 'stock', 'max_qty', 'store_id', 'store_name'):
            self.assertIn(key, it)
        self.assertEqual(it['price'], 80.0)                  # 100 - 20%
        self.assertEqual(it['offer_percent'], 20)
        self.assertEqual(it['discount_percent'], 20)
        self.assertTrue(it['can_add'])

    def test_bad_token_is_401(self):
        self.assertEqual(self.get(OFFERS, token='garbage').status_code, 401)

    def test_ends_in_seconds_is_server_side(self):
        self.stock(self.p)
        self.offer(self.vp, self.p, end=2)
        secs = self.get(OFFERS).json()['items'][0]['ends_in_seconds']
        self.assertTrue(7000 < secs <= 7200, secs)

    def test_only_live_offers(self):
        for p in (self.p, self.p2):
            self.stock(p)
        self.offer(self.vp, self.p, end=-1)                         # khatam
        self.offer(self.vp2, self.p2, start=2, end=6)               # abhi shuru nahi
        self.assertEqual(self.get(OFFERS).json()['items'], [])
        ProductOffer.objects.all().delete()
        self.offer(self.vp, self.p, is_active=False)                # vendor ne band kiya
        self.assertEqual(self.get(OFFERS).json()['items'], [])

    def test_unapproved_or_inactive_product_never_shows(self):
        self.stock(self.p)
        self.offer(self.vp, self.p)
        Product.objects.filter(pk=self.p.pk).update(approval_status='pending')
        self.assertEqual(self.get(OFFERS).json()['items'], [])
        Product.objects.filter(pk=self.p.pk).update(approval_status='approved', is_active=False)
        self.assertEqual(self.get(OFFERS).json()['items'], [])

    def test_unapproved_store_never_shows(self):
        vp3, p3 = make_store('Pending', approved=False)
        self.stock(p3)
        self.offer(vp3, p3)
        self.assertEqual(self.get(OFFERS).json()['items'], [])

    def test_biggest_offer_wins_and_no_duplicates(self):
        self.stock(self.p)
        self.offer(self.vp, self.p, '10')
        self.offer(self.vp, self.p, '30')
        d = self.get(OFFERS).json()
        self.assertEqual(len(d['items']), 1)
        self.assertEqual(d['items'][0]['price'], 70.0)

    def test_product_own_discount_is_not_stacked(self):
        self.stock(self.p)
        Product.objects.filter(pk=self.p.pk).update(discount_percentage=D('25'))
        self.offer(self.vp, self.p, '20')
        it = self.get(OFFERS).json()['items'][0]
        self.assertEqual(it['price'], 75.0)                  # bara discount (25%), jama nahi

    def test_store_filter_and_facets(self):
        for p in (self.p, self.p2):
            self.stock(p)
        self.offer(self.vp, self.p)
        self.offer(self.vp2, self.p2)
        d = self.get(OFFERS).json()
        self.assertEqual(d['total'], 2)
        self.assertEqual({s['name']: s['count'] for s in d['stores']}, {'Shop A': 1, 'Shop B': 1})
        d = self.get(OFFERS, store=self.vp2.pk).json()
        self.assertEqual([i['store_name'] for i in d['items']], ['Shop B'])
        self.assertEqual(len(d['stores']), 2)                # chips filter ke baad bhi poori rehti hain
        self.assertEqual(d['store'], self.vp2.pk)

    def test_area_filter(self):
        a, pa = make_store('Lahore Shop', city='Lahore')
        k, pk_ = make_store('Khanewal Shop', city='Khanewal')
        for p in (pa, pk_):
            self.stock(p)
        self.offer(a, pa)
        self.offer(k, pk_)
        d = self.get(OFFERS, area='Khanewal').json()
        self.assertEqual([i['store_name'] for i in d['items']], ['Khanewal Shop'])
        d = self.get(OFFERS, area='').json()
        self.assertEqual(d['total'], 2)

    def test_out_of_stock_shown_last_and_cannot_add(self):
        self.offer(self.vp, self.p, '50')                    # bara offer, magar stock nahi
        self.stock(self.p2)
        self.offer(self.vp2, self.p2, '10')
        items = self.get(OFFERS).json()['items']
        self.assertEqual([i['store_name'] for i in items], ['Shop B', 'Shop A'])
        self.assertFalse(items[1]['in_stock'])
        self.assertFalse(items[1]['can_add'])

    def test_paging(self):
        vp, _ = make_store('Big', with_product=False)
        for i in range(30):
            p = Product.objects.create(name=f'P{i}', vendor=vp.vendor, price=D('100'), is_active=True,
                                       approval_status='approved')
            self.stock(p)
            self.offer(vp, p, '10')
        d1 = self.get(OFFERS).json()
        self.assertEqual((len(d1['items']), d1['total'], d1['has_more']), (24, 30, True))
        d2 = self.get(OFFERS, page=2).json()
        self.assertEqual((len(d2['items']), d2['has_more']), (6, False))
