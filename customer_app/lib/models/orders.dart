import '../utils.dart';
import 'cart.dart';
import 'checkout.dart';

/// Parts of the server's `api/customer/orders/...` responses (Phase C9).
/// All fields are parsed safely (no crash on null / wrong type).

/// Order state (the server's `stage`): placed / accepted / preparing / ready / rider_assigned / on_way /
/// delivered / cancelled / rejected.
class OrderStage {
  static const String delivered = 'delivered';
  static const String cancelled = 'cancelled';
  static const String rejected = 'rejected';
  static const String onWay = 'on_way';

  static bool isEnd(String stage) => stage == delivered || stage == cancelled || stage == rejected;
}

class OrderStoreInfo {
  final int id;
  final String name;
  final String logo;
  final String phone;
  final String city;

  const OrderStoreInfo({required this.id, required this.name, required this.logo, this.phone = '', this.city = ''});

  factory OrderStoreInfo.fromJson(Map<String, dynamic> j) => OrderStoreInfo(
        id: toI(j['id']),
        name: s(j['name']),
        logo: s(j['logo']),
        phone: s(j['phone']),
        city: s(j['city']),
      );
}

/// One card in the orders list.
class OrderRow {
  final int id;
  final String orderNo;
  final String status;
  final String stage;
  final String statusLabel;
  final bool isActive;
  final OrderStoreInfo store;
  final int itemsCount;
  final String itemsPreview;
  final String thumb;
  final double total;
  final String paymentMethod;
  final bool trackable;
  final DateTime? createdAt;

  const OrderRow({
    required this.id,
    required this.orderNo,
    required this.status,
    required this.stage,
    required this.statusLabel,
    required this.isActive,
    required this.store,
    required this.itemsCount,
    required this.itemsPreview,
    required this.thumb,
    required this.total,
    required this.paymentMethod,
    required this.trackable,
    required this.createdAt,
  });

  factory OrderRow.fromJson(Map<String, dynamic> j) => OrderRow(
        id: toI(j['id']),
        orderNo: s(j['order_no']),
        status: s(j['status']),
        stage: s(j['stage']),
        statusLabel: s(j['status_label']),
        isActive: toB(j['is_active']),
        store: OrderStoreInfo.fromJson(asMap(j['store'])),
        itemsCount: toI(j['items_count']),
        itemsPreview: s(j['items_preview']),
        thumb: s(j['thumb']),
        total: toD(j['total']),
        paymentMethod: s(j['payment_method']),
        trackable: toB(j['trackable']),
        createdAt: DateTime.tryParse(s(j['created_at']))?.toLocal(),
      );
}

class OrderListData {
  final String tab;
  final int page;
  final bool hasMore;
  final int activeCount;
  final int pastCount;
  final List<OrderRow> orders;

  const OrderListData({
    required this.tab,
    required this.page,
    required this.hasMore,
    required this.activeCount,
    required this.pastCount,
    required this.orders,
  });

  factory OrderListData.fromJson(Map<String, dynamic> j) {
    final counts = asMap(j['counts']);
    return OrderListData(
      tab: s(j['tab']),
      page: toI(j['page'], 1),
      hasMore: toB(j['has_more']),
      activeCount: toI(counts['active']),
      pastCount: toI(counts['past']),
      orders: listOfMaps(j['orders']).map(OrderRow.fromJson).toList(),
    );
  }
}

class OrderItemLine {
  final int productId;
  final String name;
  final String image;
  final double quantity;
  final double price;
  final double lineTotal;

  const OrderItemLine({
    required this.productId,
    required this.name,
    required this.image,
    required this.quantity,
    required this.price,
    required this.lineTotal,
  });

  factory OrderItemLine.fromJson(Map<String, dynamic> j) => OrderItemLine(
        productId: toI(j['product_id']),
        name: s(j['name']),
        image: s(j['image']),
        quantity: toD(j['quantity']),
        price: toD(j['price']),
        lineTotal: toD(j['line_total']),
      );

  /// 2.0 -> "2", 1.5 -> "1.5"
  String get qtyText => numText(quantity);
}

class OrderTimelineStep {
  final String key;
  final String label;
  final DateTime? time;
  final bool done;
  final bool current;

  const OrderTimelineStep({
    required this.key,
    required this.label,
    required this.time,
    required this.done,
    required this.current,
  });

  factory OrderTimelineStep.fromJson(Map<String, dynamic> j) => OrderTimelineStep(
        key: s(j['key']),
        label: s(j['label']),
        time: DateTime.tryParse(s(j['time']))?.toLocal(),
        done: toB(j['done']),
        current: toB(j['current']),
      );
}

class OrderBill {
  final double subtotal;
  final double discount;
  final double deliveryFee;
  final double total;
  final String couponCode;

  const OrderBill({
    required this.subtotal,
    required this.discount,
    required this.deliveryFee,
    required this.total,
    required this.couponCode,
  });

  factory OrderBill.fromJson(Map<String, dynamic> j) => OrderBill(
        subtotal: toD(j['subtotal']),
        discount: toD(j['discount']),
        deliveryFee: toD(j['delivery_fee']),
        total: toD(j['total']),
        couponCode: s(j['coupon_code']),
      );
}

class OrderPayment {
  final String method;
  final String label;
  final bool isOnline;
  final String number;

  const OrderPayment({required this.method, required this.label, required this.isOnline, required this.number});

  factory OrderPayment.fromJson(Map<String, dynamic> j) => OrderPayment(
        method: s(j['method']),
        label: s(j['label']),
        isOnline: toB(j['is_online']),
        number: s(j['number']),
      );
}

class OrderRider {
  final String name;
  final String vehicle;
  final String status;
  final String phone;

  const OrderRider({required this.name, required this.vehicle, required this.status, required this.phone});

  factory OrderRider.fromJson(Map<String, dynamic> j) => OrderRider(
        name: s(j['name']),
        vehicle: s(j['vehicle']),
        status: s(j['status']),
        phone: s(j['phone']),
      );
}

/// The full details of one order.
class OrderDetail {
  /// Delivery PIN on ho aur order raaste mein ho to 4 hindse, warna ''.
  final String deliveryPin;
  final int id;
  final String orderNo;
  final String status;
  final String stage;
  final String statusLabel;
  final bool isActive;
  final DateTime? createdAt;
  final String eta;
  final OrderStoreInfo store;
  final List<OrderItemLine> items;
  final int itemsCount;
  final OrderBill bill;
  final OrderPayment payment;
  final String deliveryType;
  final String address;
  final OrderRider? rider;
  final List<OrderTimelineStep> timeline;
  final bool trackable;
  final bool canCancel;
  final String cancelHint;
  final bool canEditAddress;
  final List<CheckoutAddress> addresses;
  final bool canReorder;
  final bool rejected;
  final String rejectReason;
  final String refundNote;
  final bool rated;
  final bool canRate;
  final int chatUnread;

  const OrderDetail({
    required this.id,
    required this.orderNo,
    required this.status,
    required this.stage,
    required this.statusLabel,
    required this.isActive,
    required this.createdAt,
    required this.eta,
    required this.store,
    required this.items,
    required this.itemsCount,
    required this.bill,
    required this.payment,
    required this.deliveryType,
    required this.address,
    required this.rider,
    required this.timeline,
    required this.trackable,
    required this.canCancel,
    required this.cancelHint,
    required this.canEditAddress,
    required this.addresses,
    required this.canReorder,
    required this.rejected,
    required this.rejectReason,
    required this.refundNote,
    required this.rated,
    required this.canRate,
    this.chatUnread = 0,
    this.deliveryPin = '',
  });

  factory OrderDetail.fromJson(Map<String, dynamic> j) {
    final delivery = asMap(j['delivery']);
    return OrderDetail(
      id: toI(j['id']),
      orderNo: s(j['order_no']),
      status: s(j['status']),
      stage: s(j['stage']),
      statusLabel: s(j['status_label']),
      isActive: toB(j['is_active']),
      createdAt: DateTime.tryParse(s(j['created_at']))?.toLocal(),
      eta: s(j['eta']),
      store: OrderStoreInfo.fromJson(asMap(j['store'])),
      items: listOfMaps(j['items']).map(OrderItemLine.fromJson).toList(),
      itemsCount: toI(j['items_count']),
      bill: OrderBill.fromJson(asMap(j['bill'])),
      payment: OrderPayment.fromJson(asMap(j['payment'])),
      deliveryType: s(delivery['type']),
      address: s(delivery['address']),
      rider: j['rider'] is Map ? OrderRider.fromJson(asMap(j['rider'])) : null,
      timeline: listOfMaps(j['timeline']).map(OrderTimelineStep.fromJson).toList(),
      trackable: toB(j['trackable']),
      canCancel: toB(j['can_cancel']),
      cancelHint: s(j['cancel_hint']),
      canEditAddress: toB(j['can_edit_address']),
      addresses: listOfMaps(j['addresses']).map(CheckoutAddress.fromJson).toList(),
      canReorder: toB(j['can_reorder']),
      rejected: toB(j['rejected']),
      rejectReason: s(j['reject_reason']),
      refundNote: s(j['refund_note']),
      rated: toB(j['rated']),
      canRate: toB(j['can_rate']),
      chatUnread: toI(j['chat_unread']),
      deliveryPin: s(j['delivery_pin']),
    );
  }

  bool get isPickup => deliveryType == 'pickup';
}

/// Response of `orders/{id}/reorder/`: what was added to the cart, what was skipped, and which quantities were reduced.
class ReorderResult {
  final String message;
  final int added;
  final List<String> skipped;
  final List<String> reduced;
  final CartData cart;

  const ReorderResult({
    required this.message,
    required this.added,
    required this.skipped,
    required this.reduced,
    required this.cart,
  });

  factory ReorderResult.fromJson(Map<String, dynamic> j) => ReorderResult(
        message: s(j['message']),
        added: toI(j['added']),
        skipped: listOfMaps(j['skipped']).map((e) => '${s(e['name'])}: ${s(e['reason'])}').toList(),
        reduced: listOfMaps(j['reduced'])
            .map((e) => '${s(e['name'])}: ${s(e['got'])} available (${s(e['wanted'])} requested)')
            .toList(),
        cart: CartData.fromJson(asMap(j['cart'])),
      );
}
