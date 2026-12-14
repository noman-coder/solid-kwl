import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import '../utils.dart';
import 'api.dart';

/// The "where to open" target that comes with a notification (data from the server `customer_push.py`).
///
/// `type`: order_accepted | order_rejected | order_cancelled | order_ready | rider_assigned |
///         order_on_the_way | order_delivered | offer | test
class PushTarget {
  final String type;
  final int orderId; // 0 = this notification has no order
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

  /// Tapping should open Order Detail.
  bool get hasOrder => orderId > 0;

  /// Alert for a new coupon / offer (Offers channel).
  bool get isOffer => type == 'offer';

  /// "A new version is on Google Play" (sent to the `app_updates` topic; data: type = app_update).
  bool get isUpdate => type == 'app_update';
}

/// Push notification (Firebase Cloud Messaging) - Phase C11.
///
/// Even with the app closed / the screen locked - as long as the phone has internet - an alert arrives as soon as the order status changes.
/// Android shows the notification itself (the app does not need to be running). The server (customer_push.py) sends on two channels:
///   order_updates -> 'Order updates' (high importance)
///   offers        -> 'Offers' (separate; the customer can turn it off in the phone settings)
///
/// Tasks:
///  * [init]   once in main(): Firebase + both channels.
///  * [start]  after login: get the token, register it on the server, register again if the token changes,
///             listen for notification taps (app closed / in background / open - all three cases).
///  * [stop]   on logout: stop listening, remove this phone's token (this phone will no longer get alerts).
///
/// If the APK was built without the Firebase config, [init] silently does nothing and the rest of the app works as before
/// (the 20-30 second refresh of orders still works).
class Push {
  /// The server (customer_push.py) sends to these channel IDs.
  static const String orderChannel = 'order_updates';
  static const String offersChannel = 'offers';

  /// Every phone with the app joins this topic, so one message can reach all customers (Firebase console -> Messaging).
  static const String updatesTopic = 'app_updates';

  static bool ready = false;
  static bool _started = false;
  static bool _registered = false;
  static bool _registering = false;
  static bool _initialHandled = false;
  static Future<void>? _initFuture;
  static String? token;

  /// When the app is open and a push arrives: the shell shows an in-app banner.
  static void Function(PushTarget)? onMessage;

  /// Tap on a notification (app opened from background or closed): the shell opens the right screen.
  static void Function(PushTarget)? onOpen;

  static PushTarget? _pendingOpen;
  static final List<StreamSubscription<dynamic>> _subs = [];

  /// Has this phone's token reached the server?
  static bool get registered => _registered;

  /// Once in main() (calling it again returns the first run). Without Firebase, push is off and the app keeps running.
  static Future<void> init() => _initFuture ??= _init();

  static Future<void> _init() async {
    try {
      await Firebase.initializeApp();
      ready = true;
    } catch (e) {
      debugPrint('Push off (no Firebase config): $e');
      return;
    }
    try {
      final plugin = FlutterLocalNotificationsPlugin();
      await plugin.initialize(const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ));
      final android =
          plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      // A channel's importance does not change after it is first created (the customer can change it in the phone settings).
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        orderChannel,
        'Order updates',
        description: 'Alerts when an order is accepted, ready, assigned to a rider, on the way or delivered',
        importance: Importance.high,
      ));
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        offersChannel,
        'Offers',
        description: 'New coupons and offers (you can turn these alerts off)',
        importance: Importance.defaultImportance,
      ));
    } catch (e) {
      debugPrint('Push channels could not be created: $e');
    }
    unawaited(_joinUpdates());
  }

  static Future<void> _joinUpdates() async {
    try {
      await FirebaseMessaging.instance.subscribeToTopic(updatesTopic).timeout(const Duration(seconds: 15));
    } catch (_) {} // no internet: it is tried again the next time the app starts / after login
  }

  /// Is notification permission granted? (Always true on Android 12 and older.)
  static Future<bool> notificationsOn() async {
    try {
      return await Permission.notification.isGranted;
    } catch (_) {
      return true;
    }
  }

  /// Is this channel on in the phone settings? (If it is off, the in-app banner is not shown either.) True if unknown.
  static Future<bool> channelOn(String id) async {
    if (!ready) return true;
    try {
      final android = FlutterLocalNotificationsPlugin()
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      final list = await android?.getNotificationChannels();
      if (list == null) return true;
      for (final c in list) {
        if (c.id == id) return c.importance.value != 0; // 0 = Importance.none (off)
      }
    } catch (_) {}
    return true;
  }

  /// After login. Safe to call repeatedly.
  static Future<void> start() async {
    await init();
    if (!ready || _started) return;
    _started = true;
    try {
      token = await FirebaseMessaging.instance.getToken();
      unawaited(_joinUpdates()); // a new token (after logout / login) must join the topic again
      _registered = false;
      await ensureRegistered();
      _subs.add(FirebaseMessaging.instance.onTokenRefresh.listen((t) {
        token = t;
        _registered = false;
        ensureRegistered();
      }));
      // App is open: the system does not show a notification; the shell shows an in-app banner
      _subs.add(FirebaseMessaging.onMessage.listen((m) => onMessage?.call(PushTarget.fromMessage(m))));
      // App was in the background, notification tapped
      _subs.add(FirebaseMessaging.onMessageOpenedApp.listen((m) => _opened(PushTarget.fromMessage(m))));
      // App was closed and opened by tapping a notification (only once)
      if (!_initialHandled) {
        _initialHandled = true;
        final first = await FirebaseMessaging.instance.getInitialMessage();
        if (first != null) _opened(PushTarget.fromMessage(first));
      }
    } catch (e) {
      _started = false;
      debugPrint('Push could not start: $e');
    }
  }

  /// Send the token to the server. Without internet, it is retried next time (via [sync]).
  static Future<void> ensureRegistered() async {
    final t = token;
    if (!ready || t == null || _registered || _registering || Api.token == null) return;
    _registering = true;
    try {
      await Api.registerPushToken(t);
      _registered = true;
    } catch (_) {
      // no internet: try again next time
    } finally {
      _registering = false;
    }
  }

  /// Start if not running; if running, retry registering the token.
  static Future<void> sync() => _started ? ensureRegistered() : start();

  static void _opened(PushTarget t) {
    final cb = onOpen;
    if (cb != null) {
      cb(t);
    } else {
      _pendingOpen = t;
    }
  }

  /// As soon as the shell is built: if a tap already happened, that target is returned (and cleared).
  static PushTarget? takePendingOpen() {
    final v = _pendingOpen;
    _pendingOpen = null;
    return v;
  }

  /// On logout / session end: turn push off for this phone. `Api.logout(pushToken:)` removes the token from the server;
  /// here we also delete the FCM token, so the old token can never work again.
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
