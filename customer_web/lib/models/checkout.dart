import '../utils.dart';
import 'cart.dart';

/// Parts of the server's `api/customer/checkout/`, `coupon/...` and `orders/place/` responses (Phase C8).
/// All fields are parsed safely (no crash on null / wrong type).

class CheckoutAddress {
  final int id;
  final String type;
  final String fullName;
  final String phone;
  final String line1;
  final String city;
  final String landmark;
  final bool isDefault;
  final String fullAddress;

  const CheckoutAddress({
    required this.id,
    required this.type,
    required this.fullName,
    required this.phone,
    required this.line1,
    required this.city,
    required this.landmark,
    required this.isDefault,
    required this.fullAddress,
  });

  factory CheckoutAddress.fromJson(Map<String, dynamic> j) => CheckoutAddress(
        id: toI(j['id']),
        type: s(j['type']),
        fullName: s(j['full_name']),
        phone: s(j['phone']),
        line1: s(j['address_line_1']),
        city: s(j['city']),
        landmark: s(j['landmark']),
        isDefault: toB(j['is_default']),
        fullAddress: s(j['full_address']),
      );

  String get typeLabel => type == 'office' ? 'Office' : (type == 'other' ? 'Other' : 'Home');
}

class DeliveryOption {
  final String type;
  final String label;
  final double charges;
  final String time;
  final bool isFree;

  const DeliveryOption({
    required this.type,
    required this.label,
    required this.charges,
    required this.time,
    required this.isFree,
  });

  factory DeliveryOption.fromJson(Map<String, dynamic> j) => DeliveryOption(
        type: s(j['type']),
        label: s(j['label']),
        charges: toD(j['charges']),
        time: s(j['time']),
        isFree: toB(j['is_free']),
      );
}

class PaymentMethod {
  final String value;
  final String label;
  final String description;
  final String number;

  const PaymentMethod({required this.value, required this.label, required this.description, required this.number});

  factory PaymentMethod.fromJson(Map<String, dynamic> j) => PaymentMethod(
        value: s(j['value']),
        label: s(j['label']),
        description: s(j['description']),
        number: s(j['number']),
      );

  bool get isCod => value == 'cod';
}

class CouponInfo {
  final String code;
  final bool applied;
  final String error;
  final String title;
  final String message;
  final double saving;
  final double discount;
  final bool freeDelivery;

  const CouponInfo({
    required this.code,
    required this.applied,
    required this.error,
    required this.title,
    required this.message,
    required this.saving,
    required this.discount,
    required this.freeDelivery,
  });

  static const CouponInfo none = CouponInfo(
      code: '', applied: false, error: '', title: '', message: '', saving: 0, discount: 0, freeDelivery: false);

  factory CouponInfo.fromJson(Map<String, dynamic> j) => CouponInfo(
        code: s(j['code']),
        applied: toB(j['applied']),
        error: s(j['error']),
        title: s(j['title']),
        message: s(j['message']),
        saving: toD(j['saving']),
        discount: toD(j['discount']),
        freeDelivery: toB(j['free_delivery']),
      );
}

class CheckoutBill {
  final double subtotal;
  final double deliveryFee;
  final double discount;
  final double deliveryWaived;
  final double total;
  final bool deliveryIsFree;

  const CheckoutBill({
    required this.subtotal,
    required this.deliveryFee,
    required this.discount,
    required this.deliveryWaived,
    required this.total,
    required this.deliveryIsFree,
  });

  static const CheckoutBill empty = CheckoutBill(
      subtotal: 0, deliveryFee: 0, discount: 0, deliveryWaived: 0, total: 0, deliveryIsFree: false);

  factory CheckoutBill.fromJson(Map<String, dynamic> j) => CheckoutBill(
        subtotal: toD(j['subtotal']),
        deliveryFee: toD(j['delivery_fee']),
        discount: toD(j['discount']),
        deliveryWaived: toD(j['delivery_waived']),
        total: toD(j['total']),
        deliveryIsFree: toB(j['delivery_is_free']),
      );

  /// The delivery amount the customer has to pay (0 after a free-delivery coupon).
  double get deliveryPayable => (deliveryFee - deliveryWaived).clamp(0, double.infinity).toDouble();
}

class CheckoutData {
  final CartData cart;
  final bool canPlace;
  final String message;
  final List<CheckoutAddress> addresses;
  final CheckoutAddress? address;
  final String deliverySelected;
  final String deliveryTime;
  final List<DeliveryOption> options;
  final List<PaymentMethod> methods;
  final String defaultPayment;
  final CouponInfo coupon;
  final CheckoutBill bill;
  final bool otpRequired;
  final bool otpVerified;

  const CheckoutData({
    required this.cart,
    required this.canPlace,
    required this.message,
    required this.addresses,
    required this.address,
    required this.deliverySelected,
    required this.deliveryTime,
    required this.options,
    required this.methods,
    required this.defaultPayment,
    required this.coupon,
    required this.bill,
    required this.otpRequired,
    required this.otpVerified,
  });

  factory CheckoutData.fromJson(Map<String, dynamic> j) {
    final delivery = asMap(j['delivery']);
    final payment = asMap(j['payment']);
    final otp = asMap(j['otp']);
    final addr = j['address'];
    return CheckoutData(
      cart: CartData.fromJson(asMap(j['cart'])),
      canPlace: toB(j['can_place']),
      message: s(j['message']),
      addresses: listOfMaps(j['addresses']).map(CheckoutAddress.fromJson).toList(),
      address: addr is Map ? CheckoutAddress.fromJson(asMap(addr)) : null,
      deliverySelected: s(delivery['selected']).isEmpty ? 'standard' : s(delivery['selected']),
      deliveryTime: s(delivery['time_text']),
      options: listOfMaps(delivery['options']).map(DeliveryOption.fromJson).toList(),
      methods: listOfMaps(payment['methods']).map(PaymentMethod.fromJson).toList(),
      defaultPayment: s(payment['default']).isEmpty ? 'cod' : s(payment['default']),
      coupon: j['coupon'] is Map ? CouponInfo.fromJson(asMap(j['coupon'])) : CouponInfo.none,
      bill: j['bill'] is Map ? CheckoutBill.fromJson(asMap(j['bill'])) : CheckoutBill.empty,
      otpRequired: toB(otp['required']),
      otpVerified: toB(otp['verified']),
    );
  }
}

/// Response of `coupon/apply/` and `coupon/remove/`.
class CouponResult {
  final CouponInfo coupon;
  final CheckoutBill bill;
  final String message;

  const CouponResult({required this.coupon, required this.bill, required this.message});

  factory CouponResult.fromJson(Map<String, dynamic> j) => CouponResult(
        coupon: j['coupon'] is Map ? CouponInfo.fromJson(asMap(j['coupon'])) : CouponInfo.none,
        bill: j['bill'] is Map ? CheckoutBill.fromJson(asMap(j['bill'])) : CheckoutBill.empty,
        message: s(j['message']),
      );
}

/// The order that was created (for the success screen).
class PlacedOrder {
  final int id;
  final String orderNo;
  final String status;
  final double subtotal;
  final double deliveryFee;
  final double discount;
  final double total;
  final String paymentMethod;
  final String couponCode;
  final int itemsCount;
  final String storeName;
  final String eta;

  const PlacedOrder({
    required this.id,
    required this.orderNo,
    required this.status,
    required this.subtotal,
    required this.deliveryFee,
    required this.discount,
    required this.total,
    required this.paymentMethod,
    required this.couponCode,
    required this.itemsCount,
    required this.storeName,
    required this.eta,
  });

  factory PlacedOrder.fromJson(Map<String, dynamic> j) {
    final store = asMap(j['store']);
    return PlacedOrder(
      id: toI(j['id']),
      orderNo: s(j['order_no']),
      status: s(j['status']),
      subtotal: toD(j['subtotal']),
      deliveryFee: toD(j['delivery_fee']),
      discount: toD(j['discount']),
      total: toD(j['total']),
      paymentMethod: s(j['payment_method']),
      couponCode: s(j['coupon_code']),
      itemsCount: toI(j['items_count']),
      storeName: s(store['name']),
      eta: s(j['eta']),
    );
  }
}

class PlaceResult {
  final PlacedOrder order;
  final bool duplicate;
  final String message;

  const PlaceResult({required this.order, required this.duplicate, required this.message});

  factory PlaceResult.fromJson(Map<String, dynamic> j) => PlaceResult(
        order: PlacedOrder.fromJson(asMap(j['order'])),
        duplicate: toB(j['duplicate']),
        message: s(j['message']),
      );
}
