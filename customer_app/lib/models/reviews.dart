import '../utils.dart';

/// Server ke `orders/<id>/rate/` aur `stores/<id>/reviews/` jawab ke hisse (Phase C14).

/// Customer ki apni di hui rating (aur vendor ka jawab agar diya ho).
class MyReview {
  final int? vendorRating;
  final String vendorComment;
  final int? riderRating;
  final String riderComment;
  final String reply;
  final DateTime? createdAt;

  const MyReview({
    required this.vendorRating,
    required this.vendorComment,
    required this.riderRating,
    required this.riderComment,
    required this.reply,
    required this.createdAt,
  });

  factory MyReview.fromJson(Map<String, dynamic> j) => MyReview(
        vendorRating: j['vendor_rating'] == null ? null : toI(j['vendor_rating']),
        vendorComment: s(j['vendor_comment']),
        riderRating: j['rider_rating'] == null ? null : toI(j['rider_rating']),
        riderComment: s(j['rider_comment']),
        reply: s(j['reply']),
        createdAt: DateTime.tryParse(s(j['created_at']))?.toLocal(),
      );
}

/// Rating ka form: kis ko rate kar sakte hain ya pehle di hui rating.
class OrderRateForm {
  final int orderId;
  final String orderNo;
  final bool canRate;
  final bool rated;
  final String message;
  final String storeName; // khali = is order mein store nahi
  final bool hasStore;
  final String riderName; // khali = rider nahi
  final bool hasRider;
  final MyReview? review;

  const OrderRateForm({
    required this.orderId,
    required this.orderNo,
    required this.canRate,
    required this.rated,
    required this.message,
    required this.storeName,
    required this.hasStore,
    required this.riderName,
    required this.hasRider,
    required this.review,
  });

  factory OrderRateForm.fromJson(Map<String, dynamic> j) => OrderRateForm(
        orderId: toI(j['order_id']),
        orderNo: s(j['order_no']),
        canRate: toB(j['can_rate']),
        rated: toB(j['rated']),
        message: s(j['message']),
        storeName: s(asMap(j['store'])['name']),
        hasStore: j['store'] is Map,
        riderName: s(asMap(j['rider'])['name']),
        hasRider: j['rider'] is Map,
        review: j['review'] is Map ? MyReview.fromJson(asMap(j['review'])) : null,
      );
}

class StoreReviewItem {
  final int id;
  final int stars;
  final String comment;
  final String name;
  final DateTime? date;
  final String reply;

  const StoreReviewItem({
    required this.id,
    required this.stars,
    required this.comment,
    required this.name,
    required this.date,
    required this.reply,
  });

  factory StoreReviewItem.fromJson(Map<String, dynamic> j) => StoreReviewItem(
        id: toI(j['id']),
        stars: toI(j['stars']),
        comment: s(j['comment']),
        name: s(j['name']),
        date: DateTime.tryParse(s(j['date']))?.toLocal(),
        reply: s(j['reply']),
      );
}

class StoreBar {
  final int stars;
  final int count;
  final int pct;
  const StoreBar({required this.stars, required this.count, required this.pct});

  factory StoreBar.fromJson(Map<String, dynamic> j) =>
      StoreBar(stars: toI(j['stars']), count: toI(j['count']), pct: toI(j['pct']));
}

class StoreReviewsData {
  final String storeName;
  final double? rating;
  final int ratingCount;
  final List<StoreBar> bars;
  final List<StoreReviewItem> items;
  final int page;
  final bool hasMore;

  const StoreReviewsData({
    required this.storeName,
    required this.rating,
    required this.ratingCount,
    required this.bars,
    required this.items,
    required this.page,
    required this.hasMore,
  });

  factory StoreReviewsData.fromJson(Map<String, dynamic> j) => StoreReviewsData(
        storeName: s(j['store_name']),
        rating: j['rating'] == null ? null : toD(j['rating']),
        ratingCount: toI(j['rating_count']),
        bars: listOfMaps(j['bars']).map(StoreBar.fromJson).toList(),
        items: listOfMaps(j['items']).map(StoreReviewItem.fromJson).toList(),
        page: toI(j['page'], 1),
        hasMore: toB(j['has_more']),
      );
}
