"""
Phase C10 tests: api/customer/orders/{id}/track/, orders/{id}/chat/, chat/send/, chat/unread/.

Run:  python manage.py test app.tests_customer_track -v 2

Cache locmem par override hai (Redis ki zaroorat nahi). Koi nayi migration nahi.
"""
import json
from datetime import timedelta
from unittest import mock

from django.contrib.auth.models import User
from django.urls import reverse
from django.utils import timezone

from app.models import ChatConversation, ChatMessage, DeliveryInfo, RiderLiveLocation
from app.tests_customer_orders import OrdersBase

TRACK = 'customer_api_order_track'
CHAT = 'customer_api_order_chat'
SEND = 'customer_api_order_chat_send'
UNREAD = 'customer_api_chat_unread'
DETAIL = 'customer_api_order_detail'

OFFLINE = mock.patch('app.customer.views_customer_track.AdminPresence.is_any_admin_live', return_value=False)
ONLINE = mock.patch('app.customer.views_customer_track.AdminPresence.is_any_admin_live', return_value=True)


class TrackBase(OrdersBase):
    def go(self, name, order, token=None, **params):
        return self.client.get(reverse(name, args=[order.pk]), params,
                               HTTP_AUTHORIZATION=f'Bearer {token or self.ta}')

    def on_the_way(self, status='ready', di_status='in_transit', with_loc=True, speed=None):
        o = self.make_order(status=status)
        rider = self.rider()
        DeliveryInfo.objects.create(sale_order=o, rider=rider, status=di_status, delivery_type='local_rider',
                                    picked_up_at=timezone.now())
        if with_loc:
            RiderLiveLocation.objects.create(rider=rider, latitude=31.5200, longitude=74.3500, speed_mps=speed)
        return o, rider


class TrackTests(TrackBase):
    def test_login_required_and_404(self):
        o, _ = self.on_the_way()
        self.assertEqual(self.client.get(reverse(TRACK, args=[o.pk])).status_code, 401)
        r = self.go(TRACK, o, token=self.tb)
        self.assertEqual(r.status_code, 404)
        self.assertEqual(r.json()['code'], 'not_found')

    def test_not_active_before_pickup(self):
        for status, di in (('pending', None), ('ready', 'assigned'), ('confirmed', 'pending')):
            o = self.make_order(status=status)
            if di:
                DeliveryInfo.objects.create(sale_order=o, rider=self.rider(f'0321{self.seq:07d}'), status=di)
            d = self.go(TRACK, o).json()
            self.assertFalse(d['active'], status)
            self.assertIsNone(d['pos'])
            self.assertIsNone(d['rider'])

    def test_active_shape_and_privacy_fields(self):
        self.a.latitude, self.a.longitude = 31.5300, 74.3600
        self.a.save()
        o, rider = self.on_the_way()
        r = self.go(TRACK, o)
        self.assertEqual(r['Cache-Control'], 'no-store')
        d = r.json()
        self.assertTrue(d['active'])
        self.assertEqual(d['rider'], {'name': 'Rana', 'phone': rider.phone, 'vehicle': 'Bike'})
        self.assertAlmostEqual(d['pos']['lat'], 31.52, places=3)
        self.assertEqual(d['dest'], {'lat': 31.53, 'lng': 74.36})
        self.assertFalse(d['stale'])
        self.assertGreater(d['distance_km'], 0)
        self.assertGreaterEqual(d['eta_min'], 1)
        self.assertIn('refresh_sec', d)

    def test_eta_uses_rider_speed_when_moving(self):
        self.a.latitude, self.a.longitude = 31.6200, 74.3500        # ~11 km door
        self.a.save()
        o_slow, _ = self.on_the_way(speed=None)
        slow = self.go(TRACK, o_slow).json()['eta_min']
        self.a.refresh_from_db()
        o_fast, _ = self.on_the_way(speed=15)                       # 54 km/h
        fast = self.go(TRACK, o_fast).json()['eta_min']
        self.assertLess(fast, slow)

    def test_no_destination_when_customer_location_unknown(self):
        o, _ = self.on_the_way()
        d = self.go(TRACK, o).json()
        self.assertTrue(d['active'])
        self.assertIsNone(d['dest'])
        self.assertIsNone(d['eta_min'])

    def test_stale_location(self):
        o, rider = self.on_the_way()
        RiderLiveLocation.objects.filter(rider=rider).update(updated_at=timezone.now() - timedelta(minutes=5))
        d = self.go(TRACK, o).json()
        self.assertTrue(d['stale'])
        self.assertGreaterEqual(d['age_sec'], 300)

    def test_active_without_location_row(self):
        o, _ = self.on_the_way(with_loc=False)
        d = self.go(TRACK, o).json()
        self.assertTrue(d['active'])
        self.assertIsNone(d['pos'])
        self.assertTrue(d['stale'])

    def test_store_marker_only_with_verified_coords(self):
        o, _ = self.on_the_way()
        self.assertIsNone(self.go(TRACK, o).json()['store'])
        self.vp.latitude, self.vp.longitude = 31.51, 74.34
        self.vp.save()
        s = self.go(TRACK, o).json()['store']
        self.assertEqual(s['name'], 'Shop')
        self.assertAlmostEqual(s['lat'], 31.51)

    def test_delivered_or_cancelled_hides_map(self):
        o, rider = self.on_the_way()
        for st in ('delivered', 'cancelled'):
            o.__class__.objects.filter(pk=o.pk).update(status=st)
            d = self.go(TRACK, o).json()
            self.assertFalse(d['active'], st)
            self.assertIsNone(d['pos'])
            self.assertIsNone(d['rider'])

    def test_delivery_status_delivered_hides_map(self):
        o, rider = self.on_the_way(di_status='delivered')
        self.assertFalse(self.go(TRACK, o).json()['active'])


class ChatTests(TrackBase):
    def send(self, order, text='Order kab aayega?', token=None):
        return self.client.post(reverse(SEND, args=[order.pk]), json.dumps({'message': text}),
                                content_type='application/json', HTTP_AUTHORIZATION=f'Bearer {token or self.ta}')

    def test_login_required(self):
        o = self.make_order()
        self.assertEqual(self.client.get(reverse(CHAT, args=[o.pk])).status_code, 401)
        self.assertEqual(self.client.post(reverse(SEND, args=[o.pk]), '{}',
                                          content_type='application/json').status_code, 401)
        self.assertEqual(self.client.get(reverse(UNREAD)).status_code, 401)

    def test_empty_chat(self):
        o = self.make_order()
        d = self.go(CHAT, o).json()
        self.assertEqual(d['messages'], [])
        self.assertIsNone(d['conversation_id'])
        self.assertEqual(ChatConversation.objects.count(), 0)      # sirf dekhne se conversation nahi banti

    def test_send_creates_conversation_for_order(self):
        o = self.make_order()
        with OFFLINE, mock.patch('app.ai.chatbot_engine.CustomerChatbot.get_response', return_value='Jee, aa raha hai'):
            r = self.send(o)
        self.assertEqual(r.status_code, 200, r.content)
        d = r.json()
        self.assertTrue(d['message']['mine'])
        self.assertEqual(d['message']['text'], 'Order kab aayega?')
        conv = ChatConversation.objects.get()
        self.assertEqual(conv.customer_id, self.a.customer_id)
        self.assertEqual(conv.subject, f'Order #{o.order_no}')
        self.assertEqual(conv.admin_unread_count, 1)

    def test_ai_reply_when_admin_offline_and_none_when_online(self):
        o = self.make_order()
        with OFFLINE, mock.patch('app.ai.chatbot_engine.CustomerChatbot.get_response', return_value='Bot jawab'):
            self.send(o)
        types = list(ChatMessage.objects.order_by('id').values_list('sender_type', flat=True))
        self.assertEqual(types, ['customer', 'system'])
        o2 = self.make_order()
        with ONLINE:
            self.send(o2)
        self.assertEqual(ChatMessage.objects.filter(conversation__subject=f'Order #{o2.order_no}').count(), 1)

    def test_fallback_reply_when_ai_fails(self):
        o = self.make_order()
        with OFFLINE, mock.patch('app.ai.chatbot_engine.CustomerChatbot.get_response', side_effect=RuntimeError('x')):
            self.assertEqual(self.send(o).status_code, 200)
        self.assertEqual(ChatMessage.objects.filter(sender_type='system').count(), 1)

    def test_message_saved_even_if_admin_notify_fails(self):
        o = self.make_order()
        with ONLINE, mock.patch('app.models.Notification.send', side_effect=RuntimeError('x')):
            User.objects.create_user('boss', 'b@x.com', 'pw-123456', is_staff=True)
            self.assertEqual(self.send(o).status_code, 200)
        self.assertEqual(ChatMessage.objects.count(), 1)

    def test_validation(self):
        o = self.make_order()
        r = self.send(o, '   ')
        self.assertEqual((r.status_code, r.json()['code']), (400, 'empty'))
        r = self.send(o, 'x' * 2001)
        self.assertEqual((r.status_code, r.json()['code']), (400, 'too_long'))
        self.assertEqual(ChatMessage.objects.count(), 0)

    def test_rate_limit(self):
        o = self.make_order()
        with ONLINE:
            codes = [self.send(o, f'hello {i}').status_code for i in range(11)]
        self.assertEqual(codes[:10], [200] * 10)
        self.assertEqual(codes[10], 429)

    def test_cannot_use_others_order(self):
        o = self.make_order(self.a)
        self.assertEqual(self.go(CHAT, o, token=self.tb).status_code, 404)
        self.assertEqual(self.send(o, token=self.tb).status_code, 404)
        self.assertEqual(ChatMessage.objects.count(), 0)
        r = self.client.get(reverse(UNREAD), {'order': o.pk}, HTTP_AUTHORIZATION=f'Bearer {self.tb}')
        self.assertEqual(r.status_code, 404)

    def test_chats_are_separate_per_order_and_per_customer(self):
        o1, o2 = self.make_order(), self.make_order()
        with ONLINE:
            self.send(o1, 'pehle order ki baat')
            self.send(o2, 'doosre order ki baat')
        self.assertEqual([m['text'] for m in self.go(CHAT, o1).json()['messages']], ['pehle order ki baat'])
        self.assertEqual([m['text'] for m in self.go(CHAT, o2).json()['messages']], ['doosre order ki baat'])

    def test_get_messages_order_and_after_id(self):
        o = self.make_order()
        with ONLINE:
            ids = [self.send(o, f'm{i}').json()['message']['id'] for i in range(3)]
        d = self.go(CHAT, o).json()
        self.assertEqual([m['text'] for m in d['messages']], ['m0', 'm1', 'm2'])
        d = self.go(CHAT, o, after_id=ids[0]).json()
        self.assertEqual([m['text'] for m in d['messages']], ['m1', 'm2'])
        self.assertEqual(self.go(CHAT, o, after_id=ids[2]).json()['messages'], [])

    def test_first_load_returns_latest_page(self):
        o = self.make_order()
        conv = ChatConversation.objects.create(customer=self.a.customer, subject=f'Order #{o.order_no}')
        for i in range(55):
            ChatMessage.objects.create(conversation=conv, sender_type='customer', message=f'n{i}')
        d = self.go(CHAT, o).json()
        self.assertEqual(len(d['messages']), 50)
        self.assertTrue(d['has_more'])
        self.assertEqual(d['messages'][-1]['text'], 'n54')
        self.assertEqual(d['messages'][0]['text'], 'n5')

    def test_support_reply_unread_then_read(self):
        o = self.make_order()
        conv = ChatConversation.objects.create(customer=self.a.customer, subject=f'Order #{o.order_no}',
                                               customer_unread_count=2)
        ChatMessage.objects.create(conversation=conv, sender_type='admin', message='Rider nikal chuka hai')
        ChatMessage.objects.create(conversation=conv, sender_type='system', message='Bot')
        r = self.client.get(reverse(UNREAD), HTTP_AUTHORIZATION=f'Bearer {self.ta}')
        self.assertEqual(r.json()['unread'], 2)
        r = self.client.get(reverse(UNREAD), {'order': o.pk}, HTTP_AUTHORIZATION=f'Bearer {self.ta}')
        self.assertEqual(r.json()['unread'], 2)
        self.assertEqual(self.client.get(reverse(DETAIL, args=[o.pk]),
                                         HTTP_AUTHORIZATION=f'Bearer {self.ta}').json()['order']['chat_unread'], 2)
        d = self.go(CHAT, o).json()
        self.assertEqual([m['sender'] for m in d['messages']], ['support', 'bot'])
        self.assertFalse(d['messages'][0]['mine'])
        r = self.client.get(reverse(UNREAD), HTTP_AUTHORIZATION=f'Bearer {self.ta}')
        self.assertEqual(r.json()['unread'], 0)
        conv.refresh_from_db()
        self.assertEqual(conv.customer_unread_count, 0)

    def test_unread_is_only_my_chats(self):
        o = self.make_order(self.b)
        conv = ChatConversation.objects.create(customer=self.b.customer, subject=f'Order #{o.order_no}')
        ChatMessage.objects.create(conversation=conv, sender_type='admin', message='B ke liye')
        r = self.client.get(reverse(UNREAD), HTTP_AUTHORIZATION=f'Bearer {self.ta}')
        self.assertEqual(r.json()['unread'], 0)

    def test_closed_chat_starts_new_conversation_on_send(self):
        o = self.make_order()
        old = ChatConversation.objects.create(customer=self.a.customer, subject=f'Order #{o.order_no}', status='closed')
        ChatMessage.objects.create(conversation=old, sender_type='customer', message='purani')
        self.assertEqual(self.go(CHAT, o).json()['status'], 'closed')
        with ONLINE:
            self.send(o, 'nayi baat')
        self.assertEqual(ChatConversation.objects.filter(customer=self.a.customer).count(), 2)
        d = self.go(CHAT, o).json()
        self.assertEqual(d['status'], 'active')
        self.assertEqual([m['text'] for m in d['messages']], ['nayi baat'])
