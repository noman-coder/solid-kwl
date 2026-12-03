"""
Phase C16 tests: notification inbox, preferences, support (api/customer/notifications/..., api/customer/support/).

Run:  python manage.py test app.tests_customer_inbox -v 2

Asli FCM ko koi call nahi jati: customer_push.push_async mock hota hai. Migration 0069 (2 nayi tables).
"""
import importlib
from unittest import mock

from django.test import override_settings
from django.urls import reverse

from app import customer_push
from app.models import CompanyInfo, CustomerNotification, CustomerNotificationPrefs, CustomerPushToken
from app.tests_customer_api import LOCMEM
from app.tests_customer_orders import OrdersBase

LIST = 'customer_api_notifications'
UNREAD = 'customer_api_notifications_unread'
READ = 'customer_api_notifications_read'
READ_ALL = 'customer_api_notifications_read_all'
PREFS = 'customer_api_notification_prefs'
SUPPORT = 'customer_api_support'

FCM_OK = {'type': 'service_account', 'project_id': 'demo', 'private_key': 'x'}
TOK = 'a' * 40


@override_settings(CACHES=LOCMEM)
class InboxBase(OrdersBase):
    def setUp(self):
        super().setUp()
        self.push = mock.patch('app.customer_push.push_async').start()
        mock.patch('app.rider_push.push_async').start()
        mock.patch('app.vendor_push.push_async').start()
        self.addCleanup(mock.patch.stopall)

    def notify(self, profile=None, title='T', body='B', data=None, **kw):
        return customer_push.notify_customer((profile or self.a).customer, title, body, data, **kw)

    def rows(self, profile=None):
        return CustomerNotification.objects.filter(customer=(profile or self.a).customer)

    def inbox(self, token=None, **params):
        return self.get(LIST, token=token or self.ta, **params)


class AuthTests(InboxBase):
    def test_login_required(self):
        for name in (LIST, UNREAD, PREFS):
            self.assertEqual(self.get(name).status_code, 401, name)
        for name in (READ, READ_ALL, PREFS):
            self.assertEqual(self.post(name, {}).status_code, 401, name)

    def test_wrong_method(self):
        self.assertEqual(self.post(LIST, {}, self.ta).status_code, 405)
        self.assertEqual(self.get(READ, token=self.ta).status_code, 405)
        self.assertEqual(self.post(SUPPORT, {}, self.ta).status_code, 405)

    def test_responses_not_cached(self):
        self.assertEqual(self.inbox()['Cache-Control'], 'no-store')

    def test_support_open_to_guest(self):
        self.assertEqual(self.get(SUPPORT).status_code, 200)

    def test_support_bad_token_is_401(self):
        self.assertEqual(self.get(SUPPORT, token='garbage').status_code, 401)


class RecordInboxTests(InboxBase):
    def test_entry_created_even_without_fcm_or_tokens(self):
        self.assertEqual(self.notify(data={'type': 'order_ready'}), 0)       # push nahi gayi
        self.assertEqual(self.push.call_count, 0)
        n = self.rows().get()
        self.assertEqual((n.title, n.body, n.kind, n.is_read), ('T', 'B', 'order_ready', False))

    def test_push_and_inbox_both_when_configured(self):
        CustomerPushToken.objects.create(customer=self.a.customer, token=TOK)
        with mock.patch('app.rider_push._service_account', return_value=FCM_OK):
            self.assertEqual(self.notify(data={'type': 'order_accepted'}), 1)
        self.assertEqual(self.push.call_count, 1)
        self.assertEqual(self.rows().count(), 1)

    def test_offer_kind_default_for_offers_channel(self):
        self.notify(channel=customer_push.OFFERS_CHANNEL)
        self.assertEqual(self.rows().get().kind, 'offer')

    def test_order_linked_only_if_own(self):
        mine = self.make_order(self.a)
        theirs = self.make_order(self.b)
        self.notify(data={'type': 'order_ready', 'order_id': mine.pk, 'order_no': mine.order_no})
        self.notify(data={'type': 'order_ready', 'order_id': theirs.pk, 'order_no': theirs.order_no})
        by_order = {n.order_id for n in self.rows()}
        self.assertEqual(by_order, {mine.pk, None})

    def test_never_raises(self):
        with mock.patch('app.models.CustomerNotification.objects') as mgr:
            mgr.create.side_effect = RuntimeError('db down')
            self.assertIsNone(customer_push.record_inbox(self.a.customer, 'T', 'B'))
            self.assertEqual(self.notify(), 0)

    def test_keeps_only_latest_entries(self):
        with mock.patch.object(customer_push, 'INBOX_KEEP', 3):
            for i in range(6):
                self.notify(title=f'T{i}')
        self.assertEqual([n.title for n in self.rows()], ['T5', 'T4', 'T3'])

    def test_keep_limit_is_per_customer(self):
        with mock.patch.object(customer_push, 'INBOX_KEEP', 2):
            for i in range(4):
                self.notify(self.a, title=f'A{i}')
            self.notify(self.b, title='B0')
        self.assertEqual(self.rows(self.a).count(), 2)
        self.assertEqual(self.rows(self.b).count(), 1)

    def test_order_event_writes_inbox_without_fcm(self):
        o = self.make_order(self.a)
        o.status = 'confirmed'
        with self.captureOnCommitCallbacks(execute=True):
            o.save()
        n = self.rows().get()
        self.assertEqual((n.kind, n.order_id, n.order_no), ('order_accepted', o.pk, o.order_no))
        self.assertIn(o.order_no, n.title)

    def test_same_order_event_not_repeated(self):
        o = self.make_order(self.a)
        with self.captureOnCommitCallbacks(execute=True):
            customer_push.notify_order_event(o.pk, 'order_ready')
            customer_push.notify_order_event(o.pk, 'order_ready')
        self.assertEqual(self.rows().count(), 1)


class InboxListTests(InboxBase):
    def test_empty(self):
        d = self.inbox().json()
        self.assertEqual((d['items'], d['unread_count'], d['has_more'], d['page']), ([], 0, False, 1))

    def test_newest_first_and_shape(self):
        o = self.make_order(self.a)
        self.notify(title='first')
        self.notify(title='second', data={'type': 'order_ready', 'order_id': o.pk, 'order_no': o.order_no})
        items = self.inbox().json()['items']
        self.assertEqual([i['title'] for i in items], ['second', 'first'])
        for key in ('id', 'kind', 'title', 'body', 'order_id', 'order_no', 'is_read', 'created_at'):
            self.assertIn(key, items[0])
        self.assertEqual(items[0]['order_id'], o.pk)
        self.assertIsNone(items[1]['order_id'])

    def test_pagination(self):
        for i in range(25):
            self.notify(title=f'N{i}')
        p1 = self.inbox().json()
        self.assertEqual((len(p1['items']), p1['has_more']), (20, True))
        p2 = self.inbox(page=2).json()
        self.assertEqual((len(p2['items']), p2['has_more']), (5, False))
        ids = [i['id'] for i in p1['items'] + p2['items']]
        self.assertEqual(len(set(ids)), 25)

    def test_unread_filter_and_count(self):
        for i in range(3):
            self.notify(title=f'N{i}')
        first = self.rows().order_by('id').first()
        first.is_read = True
        first.save()
        d = self.inbox(unread=1).json()
        self.assertEqual(len(d['items']), 2)
        self.assertEqual(d['unread_count'], 2)
        self.assertEqual(len(self.inbox().json()['items']), 3)

    def test_only_own_entries(self):
        self.notify(self.a, title='for A')
        self.notify(self.b, title='for B')
        self.assertEqual([i['title'] for i in self.inbox().json()['items']], ['for A'])
        self.assertEqual([i['title'] for i in self.inbox(token=self.tb).json()['items']], ['for B'])

    def test_unread_endpoint(self):
        self.notify()
        self.notify()
        self.assertEqual(self.get(UNREAD, token=self.ta).json()['unread'], 2)
        self.assertEqual(self.get(UNREAD, token=self.tb).json()['unread'], 0)

    def test_bad_page_falls_back_to_first(self):
        self.notify()
        self.assertEqual(len(self.inbox(page='abc').json()['items']), 1)


class MarkReadTests(InboxBase):
    def setUp(self):
        super().setUp()
        for i in range(3):
            self.notify(title=f'N{i}')
        self.notify(self.b, title='B only')

    def test_read_one(self):
        n = self.rows().first()
        d = self.post(READ, {'id': n.pk}, self.ta).json()
        self.assertTrue(d['ok'])
        self.assertEqual(d['unread'], 2)
        n.refresh_from_db()
        self.assertTrue(n.is_read)

    def test_read_many(self):
        ids = list(self.rows().values_list('pk', flat=True)[:2])
        self.assertEqual(self.post(READ, {'ids': ids}, self.ta).json()['unread'], 1)

    def test_other_customers_entry_untouched(self):
        theirs = self.rows(self.b).get()
        d = self.post(READ, {'id': theirs.pk}, self.ta).json()
        self.assertTrue(d['ok'])
        theirs.refresh_from_db()
        self.assertFalse(theirs.is_read)
        self.assertEqual(d['unread'], 3)

    def test_missing_or_bad_id(self):
        for body in ({}, {'id': 'abc'}, {'id': None}, {'ids': []}, {'id': True}):
            r = self.post(READ, body, self.ta)
            self.assertEqual(r.status_code, 400, body)
            self.assertEqual(r.json()['code'], 'bad_id')

    def test_read_all_only_mine(self):
        d = self.post(READ_ALL, {}, self.ta).json()
        self.assertEqual(d['unread'], 0)
        self.assertEqual(self.rows().filter(is_read=False).count(), 0)
        self.assertEqual(self.rows(self.b).filter(is_read=False).count(), 1)

    def test_read_is_idempotent(self):
        n = self.rows().first()
        self.post(READ, {'id': n.pk}, self.ta)
        self.assertEqual(self.post(READ, {'id': n.pk}, self.ta).json()['unread'], 2)


class PrefsTests(InboxBase):
    def test_default_is_all_on_without_row(self):
        d = self.get(PREFS, token=self.ta).json()
        self.assertEqual(d['prefs'], {'order_updates': True, 'offers': True})
        self.assertFalse(CustomerNotificationPrefs.objects.exists())

    def test_partial_update(self):
        d = self.post(PREFS, {'offers': False}, self.ta).json()
        self.assertEqual(d['prefs'], {'order_updates': True, 'offers': False})
        d = self.post(PREFS, {'order_updates': False}, self.ta).json()
        self.assertEqual(d['prefs'], {'order_updates': False, 'offers': False})
        self.assertEqual(CustomerNotificationPrefs.objects.count(), 1)

    def test_empty_post_changes_nothing(self):
        d = self.post(PREFS, {}, self.ta).json()
        self.assertEqual(d['prefs'], {'order_updates': True, 'offers': True})

    def test_only_booleans_accepted(self):
        for body in ({'offers': 'no'}, {'order_updates': 0}, {'offers': None}):
            r = self.post(PREFS, body, self.ta)
            self.assertEqual(r.status_code, 400, body)
            self.assertEqual(r.json()['code'], 'bad_value')
        self.assertFalse(CustomerNotificationPrefs.objects.exists())

    def test_prefs_are_per_customer(self):
        self.post(PREFS, {'offers': False}, self.ta)
        self.assertTrue(self.get(PREFS, token=self.tb).json()['prefs']['offers'])

    def test_order_updates_off_no_push_but_inbox_entry(self):
        CustomerPushToken.objects.create(customer=self.a.customer, token=TOK)
        self.post(PREFS, {'order_updates': False}, self.ta)
        with mock.patch('app.rider_push._service_account', return_value=FCM_OK):
            self.assertEqual(self.notify(data={'type': 'order_ready'}), 0)
        self.assertEqual(self.push.call_count, 0)
        self.assertEqual(self.rows().count(), 1)

    def test_offers_off_no_push_and_no_inbox_entry(self):
        CustomerPushToken.objects.create(customer=self.a.customer, token=TOK)
        self.post(PREFS, {'offers': False}, self.ta)
        with mock.patch('app.rider_push._service_account', return_value=FCM_OK):
            self.assertEqual(self.notify(channel=customer_push.OFFERS_CHANNEL), 0)
        self.assertEqual(self.push.call_count, 0)
        self.assertEqual(self.rows().count(), 0)

    def test_offers_off_does_not_stop_order_push(self):
        CustomerPushToken.objects.create(customer=self.a.customer, token=TOK)
        self.post(PREFS, {'offers': False}, self.ta)
        with mock.patch('app.rider_push._service_account', return_value=FCM_OK):
            self.assertEqual(self.notify(data={'type': 'order_ready'}), 1)
        self.assertEqual(self.push.call_count, 1)

    def test_prefs_read_failure_defaults_to_on(self):
        with mock.patch('app.models.CustomerNotificationPrefs.objects') as mgr:
            mgr.filter.side_effect = RuntimeError('db down')
            self.assertEqual(customer_push.prefs_for(self.a.customer), (True, True))


class SupportTests(InboxBase):
    def company(self, phone='0300-1234567'):
        return CompanyInfo.objects.create(name='Khanewal Connect', address='Khanewal', contact_number=phone,
                                          email='help@example.com')

    def test_without_company(self):
        s = self.get(SUPPORT).json()['support']
        self.assertFalse(s['whatsapp_available'])
        self.assertEqual((s['phone'], s['email'], s['whatsapp_url']), ('', '', ''))
        self.assertTrue(len(s['faq']) >= 5)

    def test_company_contact_and_whatsapp(self):
        self.company()
        s = self.get(SUPPORT).json()['support']
        self.assertEqual((s['name'], s['phone'], s['email']), ('Khanewal Connect', '0300-1234567', 'help@example.com'))
        self.assertTrue(s['whatsapp_available'])
        self.assertTrue(s['whatsapp_url'].startswith('https://wa.me/92300'))
        self.assertEqual(s['order_whatsapp_url'], '')

    def test_bad_phone_means_no_whatsapp(self):
        self.company(phone='abc')
        s = self.get(SUPPORT).json()['support']
        self.assertFalse(s['whatsapp_available'])
        self.assertEqual(s['whatsapp_url'], '')

    def test_faq_shape(self):
        for f in self.get(SUPPORT).json()['support']['faq']:
            self.assertTrue(f['q'] and f['a'])

    def test_own_order_gets_prewritten_message(self):
        self.company()
        o = self.make_order(self.a)
        s = self.get(SUPPORT, token=self.ta, order=o.pk).json()['support']
        self.assertEqual(s['order_no'], o.order_no)
        self.assertIn('wa.me', s['order_whatsapp_url'])
        self.assertIn(o.order_no, s['order_whatsapp_url'])

    def test_other_customers_order_ignored(self):
        self.company()
        theirs = self.make_order(self.b)
        s = self.get(SUPPORT, token=self.ta, order=theirs.pk).json()['support']
        self.assertEqual((s['order_no'], s['order_whatsapp_url']), ('', ''))

    def test_guest_order_param_ignored(self):
        self.company()
        o = self.make_order(self.a)
        s = self.get(SUPPORT, order=o.pk).json()['support']
        self.assertEqual(s['order_whatsapp_url'], '')

    def test_bad_order_param_ignored(self):
        self.company()
        s = self.get(SUPPORT, token=self.ta, order='xyz').json()['support']
        self.assertEqual(s['order_whatsapp_url'], '')


class MigrationSanityTests(InboxBase):
    def test_0069_only_creates_tables_and_indexes(self):
        mod = importlib.import_module('app.migrations.0069_customer_notification')
        kinds = {type(op).__name__ for op in mod.Migration.operations}
        self.assertEqual(kinds, {'CreateModel', 'AddIndex'})
        self.assertEqual(mod.Migration.dependencies, [('app', '0068_customer_order_key')])

    def test_urls_resolve(self):
        for name in (LIST, UNREAD, READ, READ_ALL, PREFS, SUPPORT):
            self.assertTrue(reverse(name).startswith('/api/customer/'))
