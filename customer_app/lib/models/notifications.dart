import '../utils.dart';

/// Parts of the server's `notifications/`, `notifications/prefs/` and `support/` responses (Phase C16).

/// One inbox entry.
class NotificationItem {
  final int id;
  final String kind; // order_accepted | order_ready | ... | offer | info
  final String title;
  final String body;
  final int orderId; // 0 = this entry has no order (or it was removed)
  final String orderNo;
  final bool isRead;
  final DateTime? createdAt;

  const NotificationItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.orderId,
    required this.orderNo,
    required this.isRead,
    required this.createdAt,
  });

  factory NotificationItem.fromJson(Map<String, dynamic> j) => NotificationItem(
        id: toI(j['id']),
        kind: s(j['kind']),
        title: s(j['title']),
        body: s(j['body']),
        orderId: toI(j['order_id']),
        orderNo: s(j['order_no']),
        isRead: toB(j['is_read']),
        createdAt: DateTime.tryParse(s(j['created_at']))?.toLocal(),
      );

  NotificationItem asRead() => NotificationItem(
        id: id,
        kind: kind,
        title: title,
        body: body,
        orderId: orderId,
        orderNo: orderNo,
        isRead: true,
        createdAt: createdAt,
      );

  bool get hasOrder => orderId > 0;
  bool get isOffer => kind == 'offer';
}

/// One page of the inbox.
class NotificationListData {
  final List<NotificationItem> items;
  final int page;
  final bool hasMore;
  final int unreadCount;

  const NotificationListData({
    required this.items,
    required this.page,
    required this.hasMore,
    required this.unreadCount,
  });

  factory NotificationListData.fromJson(Map<String, dynamic> j) => NotificationListData(
        items: listOfMaps(j['items']).map(NotificationItem.fromJson).toList(),
        page: toI(j['page'], 1),
        hasMore: toB(j['has_more']),
        unreadCount: toI(j['unread_count']),
      );
}

/// Alert preferences (on the server).
class NotificationPrefs {
  final bool orderUpdates;
  final bool offers;
  const NotificationPrefs({required this.orderUpdates, required this.offers});

  factory NotificationPrefs.fromJson(Map<String, dynamic> j) => NotificationPrefs(
        orderUpdates: j.containsKey('order_updates') ? toB(j['order_updates']) : true,
        offers: j.containsKey('offers') ? toB(j['offers']) : true,
      );

  NotificationPrefs copyWith({bool? orderUpdates, bool? offers}) =>
      NotificationPrefs(orderUpdates: orderUpdates ?? this.orderUpdates, offers: offers ?? this.offers);
}

class FaqItem {
  final String q;
  final String a;
  const FaqItem({required this.q, required this.a});
}

/// Help data: contact + FAQ.
class SupportInfo {
  final String name;
  final String phone;
  final String email;
  final bool whatsappAvailable;
  final String whatsappUrl;
  final String orderNo; // empty = no order
  final String orderWhatsappUrl; // pre-written message about this order
  final List<FaqItem> faq;

  const SupportInfo({
    required this.name,
    required this.phone,
    required this.email,
    required this.whatsappAvailable,
    required this.whatsappUrl,
    required this.orderNo,
    required this.orderWhatsappUrl,
    required this.faq,
  });

  factory SupportInfo.fromJson(Map<String, dynamic> j) => SupportInfo(
        name: s(j['name']),
        phone: s(j['phone']),
        email: s(j['email']),
        whatsappAvailable: toB(j['whatsapp_available']),
        whatsappUrl: s(j['whatsapp_url']),
        orderNo: s(j['order_no']),
        orderWhatsappUrl: s(j['order_whatsapp_url']),
        faq: listOfMaps(j['faq']).map((f) => FaqItem(q: s(f['q']), a: s(f['a']))).where((f) => f.q.isNotEmpty).toList(),
      );

  /// The message for this order if there is a separate one, otherwise the general message.
  String get bestWhatsappUrl => orderWhatsappUrl.isNotEmpty ? orderWhatsappUrl : whatsappUrl;
  bool get hasContact => whatsappAvailable || phone.isNotEmpty || email.isNotEmpty;
}
