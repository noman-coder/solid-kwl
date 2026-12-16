/// WEB version: push notifications are not used on the web.
/// Same public API as the Android app's push.dart, but everything is a no-op, so the other files compile unchanged.
class PushTarget {
  final String type;
  final int orderId;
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

  bool get hasOrder => orderId > 0;
  bool get isOffer => type == 'offer';
  bool get isUpdate => type == 'app_update';
}

class Push {
  static const String orderChannel = 'order_updates';
  static const String offersChannel = 'offers';
  static const String updatesTopic = 'app_updates';

  static bool ready = false; // false => the app never shows any notification prompt
  static String? token;
  static void Function(PushTarget)? onMessage;
  static void Function(PushTarget)? onOpen;
  static bool get registered => false;

  static Future<void> init() async {}
  static Future<bool> notificationsOn() async => false;
  static Future<bool> channelOn(String id) async => false;
  static Future<void> start() async {}
  static Future<void> ensureRegistered() async {}
  static Future<void> sync() async {}
  static PushTarget? takePendingOpen() => null;
  static Future<void> stop() async {}
}
