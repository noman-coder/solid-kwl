"""
Phase C15 tests: profile/, addresses/, password/, delete-account/.

Run:  python manage.py test app.tests_customer_account -v 2

Cache locmem par override hai. Koi migration nahi.
"""
import json

from django.contrib.auth.models import User
from django.urls import reverse

from app.models import Customer, CustomerAddress, CustomerProfile, CustomerPushToken, SaleOrder, Warehouse
from app.tests_customer_api import PASSWORD
from app.tests_customer_home import HomeBase

PROFILE = 'customer_api_profile'
ADDRS = 'customer_api_addresses'
ADDR = 'customer_api_address_detail'
ADDR_DEFAULT = 'customer_api_address_default'
PWD = 'customer_api_password'
DELETE = 'customer_api_delete_account'
NEW_PW = 'Naya-Pass-4821'
PHONE_A = '03001111111'


class AccountBase(HomeBase):
    def setUp(self):
        super().setUp()
        self.ta = self.token()
        self.tb = self.token('03002222222')

    def call(self, method, name, body=None, token='a', args=None):
        tok = self.ta if token == 'a' else (self.tb if token == 'b' else token)
        extra = {'HTTP_AUTHORIZATION': f'Bearer {tok}'} if tok else {}
        fn = getattr(self.client, method)
        url = reverse(name, args=args or [])
        if method == 'get':
            return fn(url, body or {}, **extra)
        return fn(url, json.dumps(body or {}), content_type='application/json', **extra)

    def addr_body(self, **over):
        d = {'address_type': 'home', 'full_name': 'Ali Raza', 'phone': '0300-2223334', 'address_line_1': 'House 9, Street 2',
             'city': 'Khanewal', 'postal_code': '58150', 'landmark': 'Masjid ke saath'}
        d.update(over)
        return d

    def order(self, profile, status='pending'):
        wh = Warehouse.objects.get_or_create(name='Main')[0]
        n = SaleOrder.objects.count() + 1
        return SaleOrder.objects.create(order_no=f'A{n:05d}', customer=profile.customer, status=status, warehouse=wh)


class AuthTests(AccountBase):
    def test_everything_needs_login(self):
        for method, name, args in (('get', PROFILE, None), ('post', PROFILE, None), ('get', ADDRS, None),
                                   ('post', ADDRS, None), ('put', ADDR, [1]), ('delete', ADDR, [1]),
                                   ('post', ADDR_DEFAULT, [1]), ('post', PWD, None), ('post', DELETE, None)):
            r = self.call(method, name, {}, token=None, args=args)
            self.assertEqual(r.status_code, 401, (method, name))
            self.assertEqual(r.json()['code'], 'auth')

    def test_responses_not_cached(self):
        self.assertEqual(self.call('get', PROFILE)['Cache-Control'], 'no-store')


class ProfileTests(AccountBase):
    def test_get(self):
        p = self.call('get', PROFILE).json()['profile']
        self.assertEqual((p['name'], p['phone'], p['gender'], p['date_of_birth']), ('Ali', '03001111111', '', ''))
        self.assertEqual(p['addresses_count'], 1)
        self.assertFalse(p['location_set'])

    def test_update_all_fields(self):
        r = self.call('post', PROFILE, {'name': 'Ali Raza Khan', 'email': 'Ali.New@Example.com', 'gender': 'male',
                                        'date_of_birth': '1995-04-20'})
        self.assertEqual(r.status_code, 200)
        p = r.json()['profile']
        self.assertEqual((p['name'], p['email'], p['gender'], p['date_of_birth']),
                         ('Ali Raza Khan', 'ali.new@example.com', 'male', '1995-04-20'))
        self.a.refresh_from_db()
        self.a.customer.refresh_from_db()
        self.a.user.refresh_from_db()
        self.assertEqual(self.a.customer.name, 'Ali Raza Khan')
        self.assertEqual((self.a.user.first_name, self.a.user.last_name), ('Ali', 'Raza Khan'))
        self.assertEqual(self.a.user.email, 'ali.new@example.com')
        self.assertFalse(self.a.email_verified)         # email badli to dobara verify hone tak "verified" nahi

    def test_phone_cannot_be_changed(self):
        self.call('post', PROFILE, {'name': 'Ali Raza', 'phone': '03009998888'})
        self.a.customer.refresh_from_db()
        self.assertEqual(self.a.customer.contact_number, '03001111111')

    def test_partial_update_keeps_other_fields(self):
        self.call('post', PROFILE, {'gender': 'female'})
        p = self.call('get', PROFILE).json()['profile']
        self.assertEqual((p['name'], p['gender']), ('Ali', 'female'))
        self.call('post', PROFILE, {'gender': ''})
        self.assertEqual(self.call('get', PROFILE).json()['profile']['gender'], '')

    def test_validation(self):
        for body, code in (({'name': 'Al'}, 'name'), ({'email': 'not-an-email'}, 'email'), ({'email': ''}, 'email'),
                           ({'gender': 'robot'}, 'gender'), ({'date_of_birth': '20-04-1995'}, 'date_of_birth'),
                           ({'date_of_birth': '2999-01-01'}, 'date_of_birth'), ({'date_of_birth': '1800-01-01'}, 'date_of_birth')):
            r = self.call('post', PROFILE, body)
            self.assertEqual(r.status_code, 400, body)
            self.assertEqual(r.json()['code'], code, body)

    def test_duplicate_email_rejected_own_email_ok(self):
        r = self.call('post', PROFILE, {'email': '03002222222@x.com'})       # Bilal ki email
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'email_exists')
        self.assertEqual(self.call('post', PROFILE, {'name': 'Ali Raza'}).status_code, 200)   # apni email dobara theek

    def test_dob_can_be_cleared(self):
        self.call('post', PROFILE, {'date_of_birth': '1995-04-20'})
        self.call('post', PROFILE, {'date_of_birth': ''})
        self.assertEqual(self.call('get', PROFILE).json()['profile']['date_of_birth'], '')


class AddressTests(AccountBase):
    def test_list_has_default_first(self):
        self.call('post', ADDRS, self.addr_body())
        d = self.call('get', ADDRS).json()
        self.assertEqual(len(d['addresses']), 2)
        self.assertTrue(d['addresses'][0]['is_default'])
        self.assertEqual(d['max'], 10)

    def test_add_normalizes_phone_and_is_not_default(self):
        r = self.call('post', ADDRS, self.addr_body())
        self.assertEqual(r.status_code, 201)
        a = CustomerAddress.objects.get(pk=r.json()['address']['id'])
        self.assertEqual(a.phone, '03002223334')
        self.assertFalse(a.is_default)
        self.assertEqual(a.customer_id, self.a.customer_id)

    def test_first_address_becomes_default_and_syncs_customer_address(self):
        CustomerAddress.objects.filter(customer=self.a.customer).delete()
        r = self.call('post', ADDRS, self.addr_body())
        self.assertTrue(r.json()['address']['is_default'])
        self.a.customer.refresh_from_db()
        self.assertEqual(self.a.customer.address, 'House 9, Street 2, Khanewal, 58150')

    def test_new_default_replaces_old_default(self):
        r = self.call('post', ADDRS, self.addr_body(is_default=True))
        new_id = r.json()['address']['id']
        defaults = list(CustomerAddress.objects.filter(customer=self.a.customer, is_default=True).values_list('pk', flat=True))
        self.assertEqual(defaults, [new_id])
        self.a.customer.refresh_from_db()
        self.assertIn('Khanewal', self.a.customer.address)

    def test_validation(self):
        for over, code in (({'full_name': 'Al'}, 'name'), ({'phone': '12345'}, 'phone'), ({'phone': ''}, 'phone'),
                           ({'address_line_1': 'abc'}, 'address'), ({'city': ''}, 'city'),
                           ({'address_type': 'villa'}, 'type'), ({'alternate_phone': '999'}, 'alternate_phone'),
                           ({'postal_code': '!!!!'}, 'postal_code')):
            r = self.call('post', ADDRS, self.addr_body(**over))
            self.assertEqual(r.status_code, 400, over)
            self.assertEqual(r.json()['code'], code, over)
        self.assertEqual(CustomerAddress.objects.filter(customer=self.a.customer).count(), 1)

    def test_max_ten(self):
        for i in range(9):
            self.assertEqual(self.call('post', ADDRS, self.addr_body(address_line_1=f'House {i}, Street')).status_code, 201)
        r = self.call('post', ADDRS, self.addr_body())
        self.assertEqual(r.status_code, 409)
        self.assertEqual(r.json()['code'], 'too_many')

    def test_edit_keeps_unsent_fields(self):
        a = CustomerAddress.objects.get(customer=self.a.customer)
        r = self.call('put', ADDR, {'city': 'Multan'}, args=[a.pk])
        self.assertEqual(r.status_code, 200)
        a.refresh_from_db()
        self.assertEqual((a.city, a.address_line_1, a.full_name), ('Multan', 'House 1, Gulberg', 'Ali'))
        self.a.customer.refresh_from_db()
        self.assertIn('Multan', self.a.customer.address)        # default address badla to Customer.address bhi

    def test_edit_validation_and_clear_optional(self):
        a = CustomerAddress.objects.get(customer=self.a.customer)
        a.landmark = 'Purana'
        a.save()
        self.assertEqual(self.call('put', ADDR, {'phone': '1'}, args=[a.pk]).status_code, 400)
        self.assertEqual(self.call('put', ADDR, {'landmark': ''}, args=[a.pk]).status_code, 200)
        a.refresh_from_db()
        self.assertFalse(a.landmark)

    def test_set_default(self):
        second = CustomerAddress.objects.get(pk=self.call('post', ADDRS, self.addr_body()).json()['address']['id'])
        r = self.call('post', ADDR_DEFAULT, {}, args=[second.pk])
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.json()['addresses'][0]['id'], second.pk)
        self.assertEqual(CustomerAddress.objects.filter(customer=self.a.customer, is_default=True).count(), 1)

    def test_delete_default_promotes_another(self):
        second = CustomerAddress.objects.get(pk=self.call('post', ADDRS, self.addr_body()).json()['address']['id'])
        first = CustomerAddress.objects.get(customer=self.a.customer, is_default=True)
        r = self.call('delete', ADDR, args=[first.pk])
        self.assertEqual(r.status_code, 200)
        second.refresh_from_db()
        self.assertTrue(second.is_default)
        self.a.customer.refresh_from_db()
        self.assertIn('Khanewal', self.a.customer.address)

    def test_delete_last_address_clears_customer_address(self):
        a = CustomerAddress.objects.get(customer=self.a.customer)
        self.assertEqual(self.call('delete', ADDR, args=[a.pk]).status_code, 200)
        self.a.customer.refresh_from_db()
        self.assertFalse(self.a.customer.address)

    def test_other_customers_address_is_404_and_untouched(self):
        theirs = CustomerAddress.objects.get(customer=self.b.customer)
        for method, name, body in (('put', ADDR, {'city': 'Hack'}), ('delete', ADDR, None), ('post', ADDR_DEFAULT, {})):
            r = self.call(method, name, body, args=[theirs.pk])
            self.assertEqual(r.status_code, 404, method)
            self.assertEqual(r.json()['code'], 'address_not_found')
        theirs.refresh_from_db()
        self.assertEqual(theirs.city, 'Lahore')

    def test_list_never_shows_other_customers_addresses(self):
        raw = json.dumps(self.call('get', ADDRS).json())
        self.assertNotIn('Bilal', raw)

    def test_new_address_appears_in_checkout(self):
        self.call('post', ADDRS, self.addr_body(address_line_1='Naya Ghar, Block C'))
        # checkout isi helper se addresses uthata hai
        from app.customer.views_customer_checkout import _addresses
        self.assertIn('Naya Ghar, Block C', [a.address_line_1 for a in _addresses(self.a.customer)])


class PasswordTests(AccountBase):
    def test_change_password_logs_out_other_phones(self):
        old_token = self.ta
        r = self.call('post', PWD, {'current_password': PASSWORD, 'new_password': NEW_PW, 'confirm_password': NEW_PW})
        self.assertEqual(r.status_code, 200)
        new_token = r.json()['token']
        self.assertEqual(self.call('get', PROFILE, token=old_token).status_code, 401)       # doosra phone logout
        self.assertEqual(self.call('get', PROFILE, token=new_token).status_code, 200)       # yeh phone chalta raha
        login = self.client.post(reverse('customer_api_login'), json.dumps({'phone': PHONE_A, 'password': NEW_PW}),
                                 content_type='application/json')
        self.assertEqual(login.status_code, 200)
        old = self.client.post(reverse('customer_api_login'), json.dumps({'phone': PHONE_A, 'password': PASSWORD}),
                               content_type='application/json')
        self.assertEqual(old.status_code, 401)

    def test_wrong_current_password(self):
        r = self.call('post', PWD, {'current_password': 'galat-pass1', 'new_password': NEW_PW})
        self.assertEqual((r.status_code, r.json()['code']), (400, 'bad_password'))
        self.assertEqual(self.call('get', PROFILE).status_code, 200)       # token chalta raha

    def test_new_password_rules(self):
        for new, extra in (('short1', {}), ('onlyletters', {}), (PASSWORD, {}), ('Ali12345pass', {})):
            r = self.call('post', PWD, dict({'current_password': PASSWORD, 'new_password': new}, **extra))
            self.assertEqual(r.status_code, 400, new)
            self.assertEqual(r.json()['code'], 'password', new)

    def test_confirm_must_match(self):
        r = self.call('post', PWD, {'current_password': PASSWORD, 'new_password': NEW_PW, 'confirm_password': NEW_PW + 'x'})
        self.assertEqual((r.status_code, r.json()['code']), (400, 'password'))

    def test_brute_force_lock(self):
        for _ in range(5):
            self.call('post', PWD, {'current_password': 'galat-pass1', 'new_password': NEW_PW})
        r = self.call('post', PWD, {'current_password': PASSWORD, 'new_password': NEW_PW})
        self.assertEqual((r.status_code, r.json()['code']), (429, 'rate_limited'))

    def test_other_push_tokens_removed_but_this_phone_kept(self):
        CustomerPushToken.objects.create(customer=self.a.customer, token='t' * 30, platform='android')
        CustomerPushToken.objects.create(customer=self.a.customer, token='k' * 30, platform='android')
        CustomerPushToken.objects.create(customer=self.b.customer, token='b' * 30, platform='android')
        self.call('post', PWD, {'current_password': PASSWORD, 'new_password': NEW_PW, 'push_token': 'k' * 30})
        self.assertEqual(list(CustomerPushToken.objects.filter(customer=self.a.customer).values_list('token', flat=True)),
                         ['k' * 30])
        self.assertEqual(CustomerPushToken.objects.filter(customer=self.b.customer).count(), 1)


class DeleteAccountTests(AccountBase):
    def body(self, **over):
        d = {'password': PASSWORD, 'confirm': True}
        d.update(over)
        return d

    def test_delete_wipes_personal_data_and_login(self):
        o = self.order(self.a, status='delivered')
        cid, uid = self.a.customer_id, self.a.user_id
        r = self.call('post', DELETE, self.body())
        self.assertEqual(r.status_code, 200)
        self.assertFalse(User.objects.filter(pk=uid).exists())
        self.assertFalse(CustomerProfile.objects.filter(customer_id=cid).exists())
        self.assertFalse(CustomerAddress.objects.filter(customer_id=cid).exists())
        c = Customer.objects.get(pk=cid)
        self.assertEqual(c.name, 'Deleted User')
        self.assertIsNone(c.contact_number)
        self.assertTrue(SaleOrder.objects.filter(pk=o.pk).exists())      # hisaab / orders bache rehte hain
        self.assertEqual(self.call('get', PROFILE).status_code, 401)     # token ab kaam nahi karta
        login = self.client.post(reverse('customer_api_login'), json.dumps({'phone': PHONE_A, 'password': PASSWORD}),
                                 content_type='application/json')
        self.assertEqual(login.status_code, 401)

    def test_active_order_blocks_delete(self):
        for status in ('pending', 'confirmed', 'processing', 'ready'):
            o = self.order(self.a, status=status)
            r = self.call('post', DELETE, self.body())
            self.assertEqual((r.status_code, r.json()['code']), (409, 'active_order'), status)
            o.delete()
        self.assertTrue(User.objects.filter(pk=self.a.user_id).exists())

    def test_cancelled_or_delivered_orders_do_not_block(self):
        self.order(self.a, status='cancelled')
        self.order(self.a, status='delivered')
        self.assertEqual(self.call('post', DELETE, self.body()).status_code, 200)

    def test_needs_confirm_and_right_password(self):
        r = self.call('post', DELETE, {'password': PASSWORD})
        self.assertEqual((r.status_code, r.json()['code']), (400, 'confirm'))
        r = self.call('post', DELETE, self.body(password='galat-pass1'))
        self.assertEqual((r.status_code, r.json()['code']), (400, 'bad_password'))
        self.assertTrue(User.objects.filter(pk=self.a.user_id).exists())

    def test_brute_force_lock(self):
        for _ in range(5):
            self.call('post', DELETE, self.body(password='galat-pass1'))
        r = self.call('post', DELETE, self.body())
        self.assertEqual((r.status_code, r.json()['code']), (429, 'rate_limited'))
        self.assertTrue(User.objects.filter(pk=self.a.user_id).exists())

    def test_other_customer_untouched(self):
        self.call('post', DELETE, self.body())
        self.assertEqual(self.call('get', PROFILE, token='b').status_code, 200)
        self.assertEqual(CustomerAddress.objects.filter(customer=self.b.customer).count(), 1)
