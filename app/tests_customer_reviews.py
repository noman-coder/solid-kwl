"""
Phase C14 tests: api/customer/orders/<id>/rate/ aur api/customer/stores/<id>/reviews/.

Run:  python manage.py test app.tests_customer_reviews -v 2

Cache locmem par override hai. Koi migration nahi. Asli push / inbox ko koi call nahi jati (notify_review mock hota hai).
"""
from unittest import mock

from django.utils import timezone

from app.models import DeliveryInfo, OrderReview
from app.tests_customer_home import make_store
from app.tests_customer_orders import OrdersBase

RATE = 'customer_api_order_rate'
REVIEWS = 'customer_api_store_reviews'
NOTIFY = 'app.customer.views_customer_reviews.notify_review'


class RateBase(OrdersBase):
    def delivered(self, profile=None, with_rider=False, **kw):
        o = self.make_order(profile=profile, status='delivered', **kw)
        if with_rider:
            DeliveryInfo.objects.create(sale_order=o, rider=self.rider(), status='delivered',
                                        delivery_type='local_rider', delivered_at=timezone.now())
        return o

    def client_post(self, order, body, token=None):
        import json
        from django.urls import reverse
        return self.client.post(reverse(RATE, args=[order.pk]), json.dumps(body), content_type='application/json',
                                HTTP_AUTHORIZATION=f'Bearer {token or self.ta}')

    def form(self, order, token=None):
        from django.urls import reverse
        return self.client.get(reverse(RATE, args=[order.pk]), HTTP_AUTHORIZATION=f'Bearer {token or self.ta}')


class RateAuthTests(RateBase):
    def test_login_required(self):
        from django.urls import reverse
        o = self.delivered()
        self.assertEqual(self.client.get(reverse(RATE, args=[o.pk])).status_code, 401)
        self.assertEqual(self.client.post(reverse(RATE, args=[o.pk]), '{}', content_type='application/json').status_code, 401)

    def test_other_customers_order_is_404(self):
        o = self.delivered()
        for r in (self.form(o, self.tb), self.client_post(o, {'vendor_rating': 5}, self.tb)):
            self.assertEqual(r.status_code, 404)
            self.assertEqual(r.json()['code'], 'not_found')
        self.assertFalse(OrderReview.objects.exists())

    def test_missing_order_404_json(self):
        o = self.delivered()
        from django.urls import reverse
        r = self.client.get(reverse(RATE, args=[o.pk + 999]), HTTP_AUTHORIZATION=f'Bearer {self.ta}')
        self.assertEqual(r.status_code, 404)
        self.assertEqual(r.json()['code'], 'not_found')


class RateFormTests(RateBase):
    def test_delivered_store_only(self):
        d = self.form(self.delivered()).json()
        self.assertTrue(d['can_rate'])
        self.assertFalse(d['rated'])
        self.assertEqual(d['store']['name'], 'Shop')
        self.assertIsNone(d['rider'])
        self.assertIsNone(d['review'])

    def test_with_rider(self):
        d = self.form(self.delivered(with_rider=True)).json()
        self.assertEqual(d['rider']['name'], 'Rana')

    def test_not_delivered_cannot_rate(self):
        d = self.form(self.make_order(status='pending')).json()
        self.assertFalse(d['can_rate'])
        self.assertIn('deliver', d['message'])

    def test_after_rating_shows_review_and_reply(self):
        o = self.delivered()
        self.client_post(o, {'vendor_rating': 4, 'vendor_comment': 'Acha'})
        OrderReview.objects.filter(sale_order=o).update(vendor_reply='Shukriya!')
        d = self.form(o).json()
        self.assertFalse(d['can_rate'])
        self.assertTrue(d['rated'])
        self.assertEqual(d['review']['vendor_rating'], 4)
        self.assertEqual(d['review']['reply'], 'Shukriya!')


class RatePostTests(RateBase):
    def test_rate_store(self):
        o = self.delivered()
        with mock.patch(NOTIFY) as notify:
            r = self.client_post(o, {'vendor_rating': 5, 'vendor_comment': '  Bohat   acha  '})
        self.assertEqual(r.status_code, 200)
        d = r.json()
        self.assertTrue(d['rated'])
        rv = OrderReview.objects.get(sale_order=o)
        self.assertEqual(rv.vendor_rating, 5)
        self.assertEqual(rv.vendor_comment, 'Bohat acha')
        self.assertEqual(rv.vendor_id, o.vendor_id)
        self.assertIsNone(rv.rider_rating)
        notify.assert_called_once()

    def test_rate_store_and_rider(self):
        o = self.delivered(with_rider=True)
        with mock.patch(NOTIFY):
            r = self.client_post(o, {'vendor_rating': 4, 'rider_rating': 5, 'rider_comment': 'Tez'})
        self.assertEqual(r.status_code, 200)
        rv = OrderReview.objects.get(sale_order=o)
        self.assertEqual((rv.vendor_rating, rv.rider_rating, rv.rider_comment), (4, 5, 'Tez'))
        self.assertIsNotNone(rv.rider_id)

    def test_rider_rating_ignored_without_delivered_rider(self):
        o = self.delivered()
        with mock.patch(NOTIFY):
            self.client_post(o, {'vendor_rating': 3, 'rider_rating': 5})
        self.assertIsNone(OrderReview.objects.get(sale_order=o).rider_rating)

    def test_only_rider_rating_is_enough(self):
        o = self.delivered(with_rider=True)
        with mock.patch(NOTIFY):
            r = self.client_post(o, {'rider_rating': 5})
        self.assertEqual(r.status_code, 200)
        self.assertIsNone(OrderReview.objects.get(sale_order=o).vendor_rating)

    def test_needs_at_least_one_rating(self):
        o = self.delivered()
        r = self.client_post(o, {'vendor_comment': 'sirf comment'})
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.json()['code'], 'no_rating')
        self.assertFalse(OrderReview.objects.exists())

    def test_bad_stars_rejected(self):
        o = self.delivered()
        for bad in (0, 6, -1, 4.5, 'abc', True, None, [5]):
            r = self.client_post(o, {'vendor_rating': bad})
            self.assertEqual(r.status_code, 400, bad)
        self.assertFalse(OrderReview.objects.exists())

    def test_string_and_whole_float_stars_ok(self):
        o = self.delivered()
        with mock.patch(NOTIFY):
            self.assertEqual(self.client_post(o, {'vendor_rating': '4'}).status_code, 200)
        self.assertEqual(OrderReview.objects.get(sale_order=o).vendor_rating, 4)

    def test_comment_trimmed_to_300(self):
        o = self.delivered()
        with mock.patch(NOTIFY):
            self.client_post(o, {'vendor_rating': 5, 'vendor_comment': 'x' * 500})
        self.assertEqual(len(OrderReview.objects.get(sale_order=o).vendor_comment), 300)

    def test_non_delivered_blocked(self):
        for status in ('pending', 'confirmed', 'cancelled'):
            o = self.make_order(status=status)
            r = self.client_post(o, {'vendor_rating': 5})
            self.assertEqual(r.status_code, 409, status)
            self.assertEqual(r.json()['code'], 'not_delivered')
        self.assertFalse(OrderReview.objects.exists())

    def test_invoiced_counts_as_delivered(self):
        o = self.make_order(status='invoiced')
        with mock.patch(NOTIFY):
            self.assertEqual(self.client_post(o, {'vendor_rating': 5}).status_code, 200)

    def test_second_rating_blocked(self):
        o = self.delivered()
        with mock.patch(NOTIFY) as notify:
            self.assertEqual(self.client_post(o, {'vendor_rating': 5}).status_code, 200)
            r = self.client_post(o, {'vendor_rating': 1})
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'already_rated')
        self.assertEqual(r.json()['review']['vendor_rating'], 5)
        self.assertEqual(OrderReview.objects.count(), 1)
        self.assertEqual(notify.call_count, 1)

    def test_web_rating_blocks_app_rating(self):
        o = self.delivered()
        OrderReview.objects.create(sale_order=o, vendor_id=o.vendor_id, vendor_rating=2)
        r = self.client_post(o, {'vendor_rating': 5})
        self.assertEqual(r.status_code, 409)

    def test_notify_failure_does_not_lose_rating(self):
        o = self.delivered()
        with mock.patch('app.vendor_push.notify_new_review', side_effect=RuntimeError('fcm down')):
            r = self.client_post(o, {'vendor_rating': 5})
        self.assertEqual(r.status_code, 200)
        self.assertTrue(OrderReview.objects.filter(sale_order=o).exists())

    def test_order_detail_flags_follow(self):
        from django.urls import reverse
        o = self.delivered()
        det = lambda: self.client.get(reverse('customer_api_order_detail', args=[o.pk]),
                                      HTTP_AUTHORIZATION=f'Bearer {self.ta}').json()['order']
        self.assertTrue(det()['can_rate'])
        with mock.patch(NOTIFY):
            self.client_post(o, {'vendor_rating': 5})
        self.assertTrue(det()['rated'])
        self.assertFalse(det()['can_rate'])


class StoreReviewsTests(RateBase):
    def add(self, stars, comment='', profile=None, reply=''):
        o = self.delivered(profile=profile)
        return OrderReview.objects.create(sale_order=o, vendor_id=o.vendor_id, vendor_rating=stars,
                                          vendor_comment=comment, vendor_reply=reply)

    def _get(self, store, token, params):
        from django.urls import reverse
        extra = {'HTTP_AUTHORIZATION': f'Bearer {token}'} if token else {}
        return self.client.get(reverse(REVIEWS, args=[store.pk]), params, **extra)

    def test_guest_can_read(self):
        self.add(5, 'Zabardast')
        r = self._get(self.vp, None, {})
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r['Cache-Control'], 'no-store')

    def test_summary_bars_and_items(self):
        self.add(5, 'Zabardast', reply='Shukriya')
        self.add(5)
        self.add(3, 'Theek')
        d = self._get(self.vp, None, {}).json()
        self.assertEqual(d['rating'], 4.3)
        self.assertEqual(d['rating_count'], 3)
        bars = {b['stars']: b for b in d['bars']}
        self.assertEqual(bars[5]['count'], 2)
        self.assertEqual(bars[5]['pct'], 67)
        self.assertEqual(bars[1]['count'], 0)
        self.assertEqual([b['stars'] for b in d['bars']], [5, 4, 3, 2, 1])
        self.assertEqual(len(d['items']), 3)
        by_comment = {i['comment']: i for i in d['items']}
        self.assertEqual(by_comment['Zabardast']['reply'], 'Shukriya')
        self.assertEqual(by_comment['Theek']['reply'], '')

    def test_reviewer_name_is_private(self):
        self.add(5)
        it = self._get(self.vp, None, {}).json()['items'][0]
        self.assertEqual(it['name'], 'Ali')              # make_customer('Ali') - sirf pehla naam
        raw = str(self._get(self.vp, None, {}).json())
        self.assertNotIn('03001111111', raw)
        self.assertNotIn('Gulberg', raw)

    def test_long_name_is_shortened(self):
        self.a.customer.name = 'Hadi Ahmed Khan'
        self.a.customer.save()
        self.add(5)
        self.assertEqual(self._get(self.vp, None, {}).json()['items'][0]['name'], 'Hadi K.')

    def test_rider_only_review_not_listed(self):
        o = self.delivered(with_rider=True)
        OrderReview.objects.create(sale_order=o, vendor_id=o.vendor_id, rider=o.delivery_info.rider, rider_rating=5)
        d = self._get(self.vp, None, {}).json()
        self.assertEqual((d['rating'], d['rating_count'], d['items']), (None, 0, []))

    def test_other_store_reviews_not_mixed(self):
        vp2, _ = make_store('Other')
        self.add(5, 'Mera')
        d = self._get(vp2, None, {}).json()
        self.assertEqual(d['items'], [])

    def test_unapproved_or_missing_store_404(self):
        hidden, _ = make_store('Hidden', approved=False)
        r = self._get(hidden, None, {})
        self.assertEqual(r.status_code, 404)
        self.assertEqual(r.json()['code'], 'not_found')

    def test_bad_token_401(self):
        self.assertEqual(self._get(self.vp, 'garbage', {}).status_code, 401)

    def test_newest_first_and_paging(self):
        for i in range(17):
            self.add(5, f'R{i:02d}')
        d1 = self._get(self.vp, None, {}).json()
        self.assertEqual(len(d1['items']), 15)
        self.assertTrue(d1['has_more'])
        self.assertEqual(d1['items'][0]['comment'], 'R16')
        d2 = self._get(self.vp, None, {'page': 2}).json()
        self.assertEqual(len(d2['items']), 2)
        self.assertFalse(d2['has_more'])
