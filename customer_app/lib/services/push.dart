import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import '../utils.dart';
import 'api.dart';

/// Notification se aaya "kahan kholna hai" (server `customer_push.py` ka data).
///
/// `type`: order_accepted | order_rejected | order_cancelled | order_ready | rider_assigned |
///         order_on_the_way | order_delivered | offer | test
class PushTarget {
  final String type;
  final int orderId; // 0 = is notification ka order nahi
  final String orderNo;
  final String title;
  final String body;

  const PushTarget({
    required this.type,
    this.orderId = 0,
    this.orderNo = '',
    this.title = '',
    this.body = '',
  });

  factory PushTarget.fromMessage(RemoteMessage m) {
    final d = m.data;
    return PushTarget(
      type: s(d['type']),
      orderId: toI(d['order_id']),
      orderNo: s(d['order_no']),
      title: s(m.notification?.title),
      body: s(m.notification?.body),
    );
  }

  /// Tap par Order Detail khulni chahiye.
  bool get hasOrder => orderId > 0;

  /// Naye coupon / offer ka alert (Offers channel).
  bool get isOffer => type == 'offer';
}

/// Push notification (Firebase Cloud Messaging) - Phase C11.
///
/// App band ho / screen lock ho - bas phone mein internet ho - order ka status badalte hi alert aata hai.
/// Notification Android khud dikhata hai (app chalne ki zaroorat nahi). Server (customer_push.py) do channel par bhejta hai:
///   order_updates -> 'Order updates' (high importance)
///   offers        -> 'Offers' (alag; customer phone ki settings se band kar sakta hai)
///
/// Kaam:
///  * [init]   main() mein ek dafa: Firebase + dono channel.
///  * [start]  login ke baad: token lo, server par register karo, token badle to dobara,
///             notification tap sunno (app band / background / khuli - teeno haalat).
///  * [stop]   logout par: sunna band, is phone ka token hatao (is phone par alert nahi aayega).
///
/// APK Firebase config ke baghair bani ho to [init] khamoshi se band ho jata hai aur baqi app pehle jaisi chalti hai
/// (orders ka 20-30 sec wala refresh phir bhi chalta hai).
class Push {
  /// Server (customer_push.py) in channel ids par bhejta hai.
  static const String orderChannel = 'order_updates';
  static const String offersChannel = 'offers';

  static bool ready = false;
  static bool _started = false;
  static bool _registered = false;
  static bool _registering = false;
  static bool _initialHandled = false;
  static Future<void>? _initFuture;
  static String? token;

  /// App khuli ho aur push aaye: shell in-app banner dikhata hai.
  static void Function(PushTarget)? onMessage;

  /// Notification par tap (background ya app band se khuli): shell sahi screen kholta hai.
  static void Function(PushTarget)? onOpen;

  static PushTarget? _pendingOpen;
  static final List<StreamSubscription<dynamic>> _subs = [];

  /// Is phone ka token server tak pahunch chuka hai?
  static bool get registered => _registered;

  /// main() mein ek dafa (dobara bulane par wahi pehla kaam). Firebase na ho to push band, app chalti rahe.
  static Future<void> init() => _initFuture ??= _init();

  static Future<void> _init() async {
    try {
      await Firebase.initializeApp();
      ready = true;
    } catch (e) {
      debugPrint('Push band (Firebase config nahi): $e');
      return;
    }
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.initialize(const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ));
      final android =
          plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      // Android channel ki importance pehli dafa banne ke baad badalti nahi (customer phone ki settings se badal sakta hai).
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        orderChannel,
        'Order updates',
        description: 'Order qubool, tayyar, rider, raste mein aur deliver hone ke alert',
        importance: Importance.high,
      ));
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        offersChannel,
        'Offers',
        description: 'Naye coupon aur offers (ye alert aap band kar sakte hain)',
        importance: Importance.defaultImportance,
      ));
    } catch (e) {
      debugPrint('Push channel nahi bane: $e');
    }
  }

  /// Notification ki ijazat di hui hai? (Android 12 aur purane par hamesha true.)
  static Future<bool> notificationsOn() async {
    try {
      return await Permission.notification.isGranted;
    } catch (_) {
      return true;
    }
  }

  /// Ye channel phone ki settings mein on hai? (Band ho to in-app banner bhi nahi dikhate.) Pata na chale to true.
  static Future<bool> channelOn(String id) async {
    if (!ready) return true;
    try {
      final android = FlutterLocalNotificationsPlugin()
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      final list = await android?.getNotificationChannels();
      if (list == null) return true;
      for (final c in list) {
        if (c.id == id) return c.importance.value != 0; // 0 = Importance.none (band)
      }
    } catch (_) {}
    return true;
  }

  /// Login ke baad. Bar bar call karna theek hai.
  static Future<void> start() async {
    await init();
    if (!ready || _started) return;
    _started = true;
    try {
      token = await FirebaseMessaging.instance.getToken();
      _registered = false;
      await ensureRegistered();
      _subs.add(FirebaseMessaging.instance.onTokenRefresh.listen((t) {
        token = t;
        _registered = false;
        ensureRegistered();
      }));
      // App khuli hai: system notification nahi dikhata, shell in-app banner dikhata hai
      _subs.add(FirebaseMessaging.onMessage.listen((m) => onMessage?.call(PushTarget.fromMessage(m))));
      // App background mein thi, notification par tap
      _subs.add(FirebaseMessaging.onMessageOpenedApp.listen((m) => _opened(PushTarget.fromMessage(m))));
      // App band thi, notification par tap se khuli (sirf ek dafa)
      if (!_initialHandled) {
        _initialHandled = true;
        final first = await FirebaseMessaging.instance.getInitialMessage();
        if (first != null) _opened(PushTarget.fromMessage(first));
      }
    } catch (e) {
      _started = false;
      debugPrint('Push start nahi hua: $e');
    }
  }

  /// Token server par jaye. Net na ho to agli dafa dobara koshish ([sync] se).
  static Future<void> ensureRegistered() async {
    final t = token;
    if (!ready || t == null || _registered || _registering || Api.token == null) return;
    _registering = true;
    try {
      await Api.registerPushToken(t);
      _registered = true;
    } catch (_) {
      // net band: agli dafa dobara
    } finally {
      _registering = false;
    }
  }

  /// Chalu na ho to start, chalu ho to token register ki dobara koshish.
  static Future<void> sync() => _started ? ensureRegistered() : start();

  static void _opened(PushTarget t) {
    final cb = onOpen;
    if (cb != null) {
      cb(t);
    } else {
      _pendingOpen = t;
    }
  }

  /// Shell bante hi: tap pehle ho chuka ho to wo target milta hai (aur saaf ho jata hai).
  static PushTarget? takePendingOpen() {
    final v = _pendingOpen;
    _pendingOpen = null;
    return v;
  }

  /// Logout / session khatam par: is phone ko push band. Server se token `Api.logout(pushToken:)` hata deta hai;
  /// yahan FCM ka token bhi mita dete hain, taake purana token kabhi kaam na kare.
  static Future<void> stop() async {
    final subs = List<StreamSubscription<dynamic>>.of(_subs);
    _subs.clear();
    _started = false;
    _registered = false;
    _registering = false;
    _pendingOpen = null;
    token = null;
    for (final sub in subs) {
      await sub.cancel();
    }
    if (!ready) return;
    try {
      await FirebaseMessaging.instance.deleteToken().timeout(const Duration(seconds: 6));
    } catch (_) {}
  }
}
