"""
Phase C12 tests: api/customer/wishlist/ aur api/customer/favorites/stores/.

Run:  python manage.py test app.tests_customer_favorites -v 2

Cache locmem par override hai (Redis ki zaroorat nahi). Koi migration nahi.
"""
from unittest import mock

from django.urls import reverse

from app.models import FavoriteStore, Inventory, Product, ShopWishlist, Warehouse
from app.tests_customer_home import HomeBase, make_store

WISH = 'customer_api_wishlist'
FAVS = 'customer_api_favorite_stores'


class FavBase(HomeBase):
    def stock(self, product, qty=5):
        wh = Warehouse.objects.first() or Warehouse.objects.create(name='Main')
        Inventory.objects.create(product=product, warehouse=wh, stock=qty)
        return product

    def heart(self, pid, token, **extra):
        return self.post(WISH, {'product_id': pid, **extra}, token=token)

    def star(self, sid, token, **extra):
        return self.post(FAVS, {'store_id': sid, **extra}, token=token)


class AuthTests(FavBase):
    def test_guest_gets_401_everywhere(self):
        self.assertEqual(self.get(WISH).status_code, 401)
        self.assertEqual(self.get(FAVS).status_code, 401)
        self.assertEqual(self.post(WISH, {'product_id': 1}).status_code, 401)
        self.assertEqual(self.post(FAVS, {'store_id': 1}).status_code, 401)
        self.assertEqual(self.get(WISH).json()['code'], 'auth')

    def test_bad_token_is_401(self):
        self.assertEqual(self.get(WISH, token='garbage').status_code, 401)

    def test_methods(self):
        t = self.token()
        self.assertEqual(self.client.delete(reverse(WISH), HTTP_AUTHORIZATION=f'Bearer {t}').status_code, 405)
        self.assertEqual(self.client.put(reverse(FAVS), HTTP_AUTHORIZATION=f'Bearer {t}').status_code, 405)

    def test_not_cached(self):
        t = self.token()
        self.assertEqual(self.get(WISH, token=t)['Cache-Control'], 'no-store')


class WishlistTests(FavBase):
    def setUp(self):
        super().setUp()
        self.vp, self.p = make_store('Shop A')
        self.stock(self.p)
        self.t = self.token()

    def test_toggle_add_then_remove(self):
        r = self.heart(self.p.pk, self.t)
        self.assertEqual(r.status_code, 200)
        d = r.json()
        self.assertTrue(d['saved'])
        self.assertEqual(d['count'], 1)
        self.assertTrue(ShopWishlist.objects.filter(customer=self.a.customer, product=self.p).exists())

        r = self.heart(self.p.pk, self.t)
        self.assertFalse(r.json()['saved'])
        self.assertEqual(r.json()['count'], 0)
        self.assertFalse(ShopWishlist.objects.exists())

    def test_explicit_saved_is_idempotent(self):
        for _ in range(3):
            self.assertTrue(self.heart(self.p.pk, self.t, saved=True).json()['saved'])
        self.assertEqual(ShopWishlist.objects.count(), 1)
        for _ in range(2):
            self.assertFalse(self.heart(self.p.pk, self.t, saved=False).json()['saved'])
        self.assertEqual(ShopWishlist.objects.count(), 0)

    def test_list_shape_and_ids(self):
        self.heart(self.p.pk, self.t)
        d = self.get(WISH, token=self.t).json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['count'], 1)
        self.assertEqual(d['ids'], [self.p.pk])
        it = d['items'][0]
        for key in ('id', 'name', 'price', 'in_stock', 'can_add', 'store_id', 'store_name', 'store_open', 'stock',
                    'max_qty', 'saved_at'):
            self.assertIn(key, it)
        self.assertEqual(it['id'], self.p.pk)
        self.assertTrue(it['in_stock'])
        self.assertTrue(it['can_add'])

    def test_ids_only(self):
        self.heart(self.p.pk, self.t)
        d = self.get(WISH, token=self.t, ids_only='1').json()
        self.assertEqual(d, {'ok': True, 'ids': [self.p.pk], 'count': 1})

    def test_newest_first(self):
        p2 = self.stock(Product.objects.create(name='Second', vendor=self.vp.vendor, price=50, is_active=True,
                                               approval_status='approved'))
        self.heart(self.p.pk, self.t)
        self.heart(p2.pk, self.t)
        self.assertEqual(self.get(WISH, token=self.t).json()['ids'], [p2.pk, self.p.pk])

    def test_cannot_add_unlive_products(self):
        inactive = Product.objects.create(name='Off', vendor=self.vp.vendor, price=10, is_active=False,
                                          approval_status='approved')
        pending = Product.objects.create(name='Pend', vendor=self.vp.vendor, price=10, is_active=True,
                                         approval_status='pending')
        for pid in (inactive.pk, pending.pk, 999999):
            r = self.heart(pid, self.t)
            self.assertEqual(r.status_code, 404, pid)
            self.assertEqual(r.json()['code'], 'not_found')
        self.assertFalse(ShopWishlist.objects.exists())

    def test_cannot_add_product_of_unapproved_store(self):
        _vp, p = make_store('Hidden', approved=False)
        self.assertEqual(self.heart(p.pk, self.t).status_code, 404)

    def test_bad_product_id(self):
        for bad in (None, 0, -3, 'abc', True):
            r = self.post(WISH, {'product_id': bad}, token=self.t)
            self.assertEqual(r.status_code, 400, bad)
            self.assertEqual(r.json()['code'], 'bad_product')

    def test_list_hides_inactive_but_remove_still_works(self):
        self.heart(self.p.pk, self.t)
        Product.objects.filter(pk=self.p.pk).update(is_active=False)
        d = self.get(WISH, token=self.t).json()
        self.assertEqual(d['items'], [])
        self.assertEqual(d['count'], 0)
        self.assertEqual(d['hidden_count'], 1)
        # dil khali karna hamesha chalta hai
        r = self.heart(self.p.pk, self.t, saved=False)
        self.assertEqual(r.status_code, 200)
        self.assertFalse(ShopWishlist.objects.exists())

    def test_comes_back_when_live_again(self):
        self.heart(self.p.pk, self.t)
        Product.objects.filter(pk=self.p.pk).update(is_active=False)
        self.assertEqual(self.get(WISH, token=self.t).json()['count'], 0)
        Product.objects.filter(pk=self.p.pk).update(is_active=True)
        self.assertEqual(self.get(WISH, token=self.t).json()['count'], 1)

    def test_out_of_stock_shows_badge_flags(self):
        p2 = Product.objects.create(name='Gone', vendor=self.vp.vendor, price=40, is_active=True,
                                    approval_status='approved')     # inventory nahi = stock 0
        self.heart(p2.pk, self.t)
        it = self.get(WISH, token=self.t).json()['items'][0]
        self.assertFalse(it['in_stock'])
        self.assertFalse(it['can_add'])
        self.assertEqual(it['max_qty'], 0)

    def test_closed_store_cannot_add_flag(self):
        vp, p = make_store('Closed Shop', status='closed')
        self.stock(p)
        self.heart(p.pk, self.t)
        it = self.get(WISH, token=self.t).json()['items'][0]
        self.assertFalse(it['store_open'])
        self.assertFalse(it['can_add'])

    def test_other_customer_never_sees_my_hearts(self):
        self.heart(self.p.pk, self.t)
        tb = self.token('03002222222')
        d = self.get(WISH, token=tb).json()
        self.assertEqual((d['items'], d['ids'], d['count']), ([], [], 0))
        # B ka dil khali karna A ka record nahi hilata
        self.assertFalse(self.heart(self.p.pk, tb, saved=False).json()['saved'])
        self.assertEqual(ShopWishlist.objects.filter(customer=self.a.customer).count(), 1)
        # dono ke alag record
        self.heart(self.p.pk, tb)
        self.assertEqual(ShopWishlist.objects.count(), 2)

    def test_limit(self):
        with mock.patch('app.customer.views_customer_favorites.MAX_WISHLIST', 1):
            self.assertEqual(self.heart(self.p.pk, self.t).status_code, 200)
            p2 = Product.objects.create(name='Two', vendor=self.vp.vendor, price=5, is_active=True,
                                        approval_status='approved')
            r = self.heart(p2.pk, self.t)
            self.assertEqual(r.status_code, 409)
            self.assertEqual(r.json()['code'], 'limit')
            # hadd par bhi pehle wale ka dil khali karna chalta hai
            self.assertFalse(self.heart(self.p.pk, self.t).json()['saved'])

    def test_synced_with_web_table(self):
        """Web ka ShopWishlist wahi table hai: web se bana dil app mein dikhe."""
        ShopWishlist.objects.create(customer=self.a.customer, product=self.p)
        self.assertEqual(self.get(WISH, token=self.t).json()['ids'], [self.p.pk])


class FavoriteStoreTests(FavBase):
    def setUp(self):
        super().setUp()
        self.vp, self.p = make_store('Shop A')
        self.t = self.token()

    def test_toggle_add_then_remove(self):
        d = self.star(self.vp.pk, self.t).json()
        self.assertTrue(d['saved'])
        self.assertEqual(d['count'], 1)
        self.assertTrue(FavoriteStore.objects.filter(customer=self.a.customer, store=self.vp).exists())
        d = self.star(self.vp.pk, self.t).json()
        self.assertFalse(d['saved'])
        self.assertFalse(FavoriteStore.objects.exists())

    def test_explicit_saved_is_idempotent(self):
        for _ in range(3):
            self.assertTrue(self.star(self.vp.pk, self.t, saved=True).json()['saved'])
        self.assertEqual(FavoriteStore.objects.count(), 1)
        for _ in range(2):
            self.assertFalse(self.star(self.vp.pk, self.t, saved=False).json()['saved'])
        self.assertEqual(FavoriteStore.objects.count(), 0)

    def test_list_shape_and_ids_only(self):
        self.star(self.vp.pk, self.t)
        d = self.get(FAVS, token=self.t).json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['ids'], [self.vp.pk])
        s = d['stores'][0]
        for key in ('id', 'name', 'status', 'is_open', 'delivery_fee', 'free_delivery', 'min_order', 'product_count',
                    'tags', 'saved_at'):
            self.assertIn(key, s)
        self.assertEqual(s['id'], self.vp.pk)
        self.assertNotIn('latitude', s)
        self.assertNotIn('longitude', s)
        self.assertEqual(self.get(FAVS, token=self.t, ids_only='1').json(),
                         {'ok': True, 'ids': [self.vp.pk], 'count': 1})

    def test_cannot_add_unapproved_or_missing_store(self):
        vp, _p = make_store('Pending Shop', approved=False)
        for sid in (vp.pk, 999999):
            r = self.star(sid, self.t)
            self.assertEqual(r.status_code, 404, sid)
            self.assertEqual(r.json()['code'], 'not_found')
        self.assertFalse(FavoriteStore.objects.exists())

    def test_bad_store_id(self):
        for bad in (None, 0, 'abc', True):
            r = self.post(FAVS, {'store_id': bad}, token=self.t)
            self.assertEqual(r.status_code, 400, bad)
            self.assertEqual(r.json()['code'], 'bad_store')

    def test_unapproved_later_is_hidden_but_removable(self):
        self.star(self.vp.pk, self.t)
        type(self.vp).objects.filter(pk=self.vp.pk).update(is_approved=False)
        self.assertEqual(self.get(FAVS, token=self.t).json()['stores'], [])
        self.assertFalse(self.star(self.vp.pk, self.t, saved=False).json()['saved'])
        self.assertFalse(FavoriteStore.objects.exists())

    def test_closed_store_still_listed_with_status(self):
        vp, _p = make_store('Late Shop', status='closed')
        self.star(vp.pk, self.t)
        s = self.get(FAVS, token=self.t).json()['stores'][0]
        self.assertFalse(s['is_open'])

    def test_other_customer_never_sees_my_favorites(self):
        self.star(self.vp.pk, self.t)
        tb = self.token('03002222222')
        d = self.get(FAVS, token=tb).json()
        self.assertEqual((d['stores'], d['ids'], d['count']), ([], [], 0))
        self.assertFalse(self.star(self.vp.pk, tb, saved=False).json()['saved'])
        self.assertEqual(FavoriteStore.objects.filter(customer=self.a.customer).count(), 1)

    def test_limit(self):
        with mock.patch('app.customer.views_customer_favorites.MAX_FAVORITE_STORES', 1):
            self.assertEqual(self.star(self.vp.pk, self.t).status_code, 200)
            vp2, _p = make_store('Shop B')
            r = self.star(vp2.pk, self.t)
            self.assertEqual(r.status_code, 409)
            self.assertEqual(r.json()['code'], 'limit')

    def test_store_detail_is_favorite_flag_matches(self):
        self.star(self.vp.pk, self.t)
        r = self.client.get(reverse('customer_api_store_detail', args=[self.vp.pk]),
                            HTTP_AUTHORIZATION=f'Bearer {self.t}')
        self.assertTrue(r.json()['store']['is_favorite'])

    def test_synced_with_web_table(self):
        FavoriteStore.objects.create(customer=self.a.customer, store=self.vp)
        self.assertEqual(self.get(FAVS, token=self.t).json()['ids'], [self.vp.pk])
