import '../utils.dart';
import 'products.dart';

/// Parts of the server's `api/customer/coupons/` and `api/customer/offers/` responses (Phase C13). All fields are parsed safely.

/// One coupon (the same shape in all three tabs: available / used / expired; unused fields stay empty).
class CouponEntry {
  final int id;
  final String code;
  final String title;
  final String label; // '10% off (max Rs. 50)'
  final String discountType;
  final double minOrder;
  final DateTime? validUntil;
  final bool firstOrderOnly;
  final String scope; // shop / store
  final int storeId;
  final String storeName;
  final List<String> terms;

  /// Only with `for_cart=1`: null = cart is empty (unknown), true = applies, false = does not apply (the reason is in `reason`).
  final bool? usable;
  final String reason;
  final double saving;

  /// Used tab: on which order, when, and whether it was cancelled.
  final DateTime? usedAt;
  final int orderId;
  final String orderNo;
  final bool cancelled;

  /// Short message for the Used / Expired tab, and the reason it expired (expired / used_up).
  final String note;
  final String expiredReason;

  const CouponEntry({
    required this.id,
    required this.code,
    required this.title,
    required this.label,
    required this.discountType,
    required this.minOrder,
    required this.validUntil,
    required this.firstOrderOnly,
    required this.scope,
    required this.storeId,
    required this.storeName,
    required this.terms,
    required this.usable,
    required this.reason,
    required this.saving,
    required this.usedAt,
    required this.orderId,
    required this.orderNo,
    required this.cancelled,
    required this.note,
    required this.expiredReason,
  });

  factory CouponEntry.fromJson(Map<String, dynamic> j) => CouponEntry(
        id: toI(j['id']),
        code: s(j['code']),
        title: s(j['title']),
        label: s(j['label']),
        discountType: s(j['discount_type']),
        minOrder: toD(j['min_order']),
        validUntil: DateTime.tryParse(s(j['valid_until']))?.toLocal(),
        firstOrderOnly: toB(j['first_order_only']),
        scope: s(j['scope']),
        storeId: toI(j['store_id']),
        storeName: s(j['store_name']),
        terms: (j['terms'] is List) ? (j['terms'] as List).map((e) => s(e)).where((e) => e.isNotEmpty).toList() : <String>[],
        usable: j['usable'] == null ? null : toB(j['usable']),
        reason: s(j['reason']),
        saving: toD(j['saving']),
        usedAt: DateTime.tryParse(s(j['used_at']))?.toLocal(),
        orderId: toI(j['order_id']),
        orderNo: s(j['order_no']),
        cancelled: toB(j['cancelled']),
        note: s(j['note']),
        expiredReason: s(j['reason']),
      );

  bool get isFreeDelivery => discountType == 'free_delivery';
}

class CouponListData {
  final String tab;
  final Map<String, int> counts;
  final List<CouponEntry> items;
  final int page;
  final int total;
  final bool hasMore;
  final bool cartChecked;
  final bool cartEmpty;

  const CouponListData({
    required this.tab,
    required this.counts,
    required this.items,
    required this.page,
    required this.total,
    required this.hasMore,
    required this.cartChecked,
    required this.cartEmpty,
  });

  factory CouponListData.fromJson(Map<String, dynamic> j) {
    final c = asMap(j['counts']);
    return CouponListData(
      tab: s(j['tab']),
      counts: {for (final k in const ['available', 'used', 'expired']) k: toI(c[k])},
      items: listOfMaps(j['items']).map(CouponEntry.fromJson).toList(),
      page: toI(j['page'], 1),
      total: toI(j['total']),
      hasMore: toB(j['has_more']),
      cartChecked: toB(j['cart_checked']),
      cartEmpty: toB(j['cart_empty']),
    );
  }
}

/// A product with an offer: the normal product card + offer % + the end time.
class OfferItem {
  final ProductItem item;
  final double offerPercent;
  final int maxQty;

  /// The end time. Computed from the server's `ends_in_seconds` against the phone's clock (so it is correct even if the phone clock is wrong).
  final DateTime? endsAt;

  const OfferItem({required this.item, required this.offerPercent, required this.maxQty, required this.endsAt});

  factory OfferItem.fromJson(Map<String, dynamic> j) {
    DateTime? ends;
    if (j['ends_in_seconds'] != null) {
      ends = DateTime.now().add(Duration(seconds: toI(j['ends_in_seconds'])));
    } else {
      ends = DateTime.tryParse(s(j['offer_ends_at']))?.toLocal();
    }
    return OfferItem(
      item: ProductItem.fromJson(j),
      offerPercent: toD(j['offer_percent']),
      maxQty: toI(j['max_qty']),
      endsAt: ends,
    );
  }

  /// Time left, e.g. "2 days left" (null if it has ended).
  Duration? get left {
    final e = endsAt;
    if (e == null) return null;
    return e.difference(DateTime.now());
  }
}

class OfferStore {
  final int id;
  final String name;
  final int count;

  const OfferStore({required this.id, required this.name, required this.count});

  factory OfferStore.fromJson(Map<String, dynamic> j) =>
      OfferStore(id: toI(j['id']), name: s(j['name']), count: toI(j['count']));
}

class OfferListData {
  final List<OfferItem> items;
  final List<OfferStore> stores;
  final int? store;
  final int page;
  final int total;
  final bool hasMore;

  const OfferListData({
    required this.items,
    required this.stores,
    required this.store,
    required this.page,
    required this.total,
    required this.hasMore,
  });

  factory OfferListData.fromJson(Map<String, dynamic> j) => OfferListData(
        items: listOfMaps(j['items']).map(OfferItem.fromJson).toList(),
        stores: listOfMaps(j['stores']).map(OfferStore.fromJson).toList(),
        store: j['store'] == null ? null : toI(j['store']),
        page: toI(j['page'], 1),
        total: toI(j['total']),
        hasMore: toB(j['has_more']),
      );
}
