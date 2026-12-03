# Customer App - Phase C16 (Notification inbox, support, settings)

Migration: **0069** (`CustomerNotification`, `CustomerNotificationPrefs`) - sirf 2 nayi tables + 2 index, kuch drop / rename nahi.
(PDF mein 0065 likha tha, lekin zip mein 0065-0068 pehle se hain: push token, cart, category_shop_sort, order key.)

## Backend
- Models: `app/models/trade/customer_notification.py` (`models/__init__.py` mein register), migration `0069_customer_notification.py`.
- `app/customer_push.py` (C2 ka file) mein izafa:
  - `record_inbox()` - inbox mein entry (kabhi exception nahi uthati). Sirf us customer ka apna order link hota hai; har customer ki inbox mein
    zyada se zyada 100 entries (`INBOX_KEEP`), purani khud hat jati hain.
  - `prefs_for()` - customer ki pasand; row na ho / parh na saken to dono ON.
  - `notify_customer()` ab push ke saath inbox entry bhi likhti hai. **FCM config ya token na ho tab bhi entry banti hai** (push phir bhi nahi jati).
  - `notify_order_event()` se `is_configured()` / "token hai?" wali early-return hata di (warna inbox entry na banti). Push ka faisla ab `notify_customer` karti hai.
  - Pasand ka asar: **Order updates band** -> order ki push nahi, magar inbox mein entry rehti hai (order ki history). **Offers band** -> offer ki push aur inbox entry dono nahi.
- `app/customer/views_customer_notifications.py` (naya), routes `app/urls.py` mein:
  - `GET api/customer/notifications/?page=&unread=1` - nayi pehle, 20 / page, `unread_count`, `has_more`. LOGIN.
  - `GET api/customer/notifications/unread/` - sirf ginti (bell ke badge ke liye).
  - `POST api/customer/notifications/read/` - `{id}` ya `{ids: [..]}` (zyada se zyada 100). Doosre ki id chup-chap nazar-andaz.
  - `POST api/customer/notifications/read-all/`.
  - `GET/POST api/customer/notifications/prefs/` - `{order_updates, offers}`; POST mein sirf true / false (warna 400 `bad_value`).
  - `GET api/customer/support/?order=<id>` - company ka naam / phone / email, WhatsApp link (`whatsapp_link.py`), FAQ. **Guest bhi.**
    Login customer apna `order` de to us order ka pehle se likha WhatsApp message (doosre ka order ho to ignore).
- Ownership: har inbox query `customer=profile.customer` se bandhi hai.
- Tests: `app/tests_customer_inbox.py`.

## App
- `models/notifications.dart`, `services/api.dart` (`notifications`, `notificationsUnread`, `markNotificationsRead`, `markAllNotificationsRead`,
  `notificationPrefs`, `saveNotificationPrefs`, `support`).
- `services/app_state.dart` - `unreadNotifications`, `refreshUnread()`, `notificationArrived()` (push aane par). Logout / session khatam par 0.
- `screens/shell.dart` - har tab ke app bar mein bell (login par) + badge; app wapas khulne aur push aane par ginti taza.
- `screens/notifications_screen.dart` - inbox: na-parhi par nuqta, tap par order detail (ya offers), "sab parhi hui", pull-to-refresh, skeleton,
  error + retry, khali halat, agla page. Khuli hone par naya push aaye to list chupke se taza.
- `screens/settings_screen.dart` - Order updates / Offers ke switch (foran badlein, fail ho to wapis), phone mein notification band ho to warning,
  zaban (abhi sirf Roman Urdu; English ka pakka text aglay kaam mein), version, privacy policy.
- `screens/help_screen.dart` - WhatsApp / call / email, FAQ, "Phone ki settings" (permissions madad). Order Detail ke app bar se khule to
  us order ka WhatsApp message.
- Account tab: Notifications (nayi ki ginti), Settings, Madad aur support (guest ko bhi Madad). Purani "Notification madad" ab Settings aur Madad se khulti hai.

## Kaise test karein
1. Server: `python manage.py migrate` (0069) phir `python manage.py test app.tests_customer_inbox app.tests_customer_push -v 2`.
2. Vendor se order accept karwayein -> customer phone par push **aur** bell par badge; Notifications mein entry, tap par wohi Order Detail.
3. Settings mein "Order updates" band karein, phir status badlwayein -> push na aaye, inbox mein entry aaye. "Offers" band karein -> offer ki push / entry dono nahi.
4. Madad > "WhatsApp par baat karein" WhatsApp kholay; Order Detail ki Madad se us order ke naam ka message ho.
5. Logout karein -> bell gayab, Notifications screen login maange; Guest Account > Madad khulti hai.
