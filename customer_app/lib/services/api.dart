import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/cart.dart';
import '../models/checkout.dart';
import '../models/account.dart';
import '../models/coupons.dart';
import '../models/reviews.dart';
import '../models/customer.dart';
import '../models/favorites.dart';
import '../models/home.dart';
import '../models/notifications.dart';
import '../models/orders.dart';
import '../models/products.dart';
import '../models/stores.dart';
import '../models/track.dart';
import '../utils.dart';

/// Server fixed hai (app mein kahin dikhaya nahi jata, customer badal nahi sakta).
/// Sirf developer build ke waqt badal sakta hai:  --dart-define=API_BASE=https://...
const String kDefaultServer =
    String.fromEnvironment('API_BASE', defaultValue: 'https://khanewalconnect.store');

class ApiException implements Exception {
  final String message;
  final int status;

  /// Server ka `code`: auth / locked / bad_login / phone_exists / wait ... (net na ho to 'network').
  final String code;

  /// Server ke jawab ki baqi cheezen (jaise `resend_after`).
  final Map<String, dynamic> data;

  ApiException(this.message, this.status, {this.code = 'error', this.data = const {}});

  /// Token ghalat / expire / password badal gaya -> dobara login chahiye.
  bool get authExpired => status == 401 && code == 'auth';

  /// Net / server se rabta nahi hua.
  bool get isNetwork => code == 'network';

  /// Server ne bohat zyada requests / koshishon par rok diya (429).
  bool get rateLimited => status == 429;

  @override
  String toString() => message;
}

/// Customer app ka server se rabta (Bearer token, JSON). Customer API: `/api/customer/...`.
class Api {
  static const String server = kDefaultServer;

  /// Login ke baad ka token (30 din). Null = guest.
  static String? token;

  /// Phone mein save kiya hua customer (app khulte hi naam dikhane ke liye, net ke baghair bhi).
  static Customer? cachedCustomer;

  // ---- Browse (Phase C4): customer ka chuna hua area + GPS location. Guest ke liye bhi (phone mein save).
  /// Chuna hua area ('' = sab areas). `areaChosen` false ho to server login customer ke default address ka shehar leta hai.
  static String area = '';
  static bool areaChosen = false;

  /// Pehli dafa area picker dikha diya? (dobara zabardasti nahi dikhta)
  static bool areaPrompted = false;

  /// GPS location (sirf tab jab customer ne khud 'Meri location' dabaya). Server ko faasle ke liye jati hai.
  static double? lat;
  static double? lng;

  static const String _kArea = 'browse_area';
  static const String _kAreaChosen = 'browse_area_chosen';
  static const String _kAreaPrompted = 'browse_area_prompted';
  static const String _kLat = 'browse_lat';
  static const String _kLng = 'browse_lng';
  static const String _kHomeCache = 'home_cache_v1';
  static const String _kStoresCache = 'stores_cache_v1';
  static const String _kRecentSearches = 'recent_searches_v1';
  static const String _kOrdersCache = 'orders_cache_v1_'; // + tab (active / past)

  /// Internet / server se rabta nahi (aakhri request fail hui) - shell par 'offline' patti dikhti hai.
  /// Kisi bhi request ke kamyab hote hi khud band.
  static final ValueNotifier<bool> offline = ValueNotifier<bool>(false);

  /// Token ghalat / expire hone par (AppState lagata hai): customer ko guest bana do + message.
  static void Function()? onAuthExpired;

  static const String _kToken = 'customer_token';
  static const String _kCustomer = 'customer_cache';

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      area = p.getString(_kArea) ?? '';
      areaChosen = p.getBool(_kAreaChosen) ?? false;
      areaPrompted = p.getBool(_kAreaPrompted) ?? false;
      lat = p.getDouble(_kLat);
      lng = p.getDouble(_kLng);
      token = p.getString(_kToken);
      final raw = p.getString(_kCustomer);
      if (token != null && raw != null) {
        final m = jsonDecode(raw);
        if (m is Map) cachedCustomer = Customer.fromJson(Map<String, dynamic>.from(m));
      }
    } catch (_) {
      // kharab save kiya hua data: guest ki tarah shuru
      token = null;
      cachedCustomer = null;
    }
  }

  static Future<void> _saveSession(String tok, Customer c) async {
    token = tok;
    cachedCustomer = c;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kToken, tok);
      await p.setString(_kCustomer, jsonEncode(c.raw));
    } catch (_) {}
  }

  /// Customer ka taza data phone mein save (me() ke baad).
  static Future<void> saveCustomer(Customer c) async {
    cachedCustomer = c;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kCustomer, jsonEncode(c.raw));
    } catch (_) {}
  }

  /// Token + save kiya hua customer mita do (logout / session khatam).
  static Future<void> clearSession() async {
    token = null;
    cachedCustomer = null;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kToken);
      await p.remove(_kCustomer);
      await p.remove('${_kOrdersCache}active');
      await p.remove('${_kOrdersCache}past');
    } catch (_) {}
  }

  static Uri _u(String path) {
    final base = server.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path');
  }

  /// Server ke relative path (/media/...) ko poora link banao (image / privacy page ke liye). Poora link ho to waise hi.
  static String absUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final base = server.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base${path.startsWith('/') ? '' : '/'}$path';
  }

  /// Timeout ya net toot'ne par GET ek dafa khud dobara try hota hai (sust / VPN wale net par aksar dusri koshish chal jati hai).
  /// POST kabhi khud dobara nahi bheja jata (double action / double order na ho).
  /// Cloudflare / gateway ke 52x aur 502-504: server tak raasta nahi bana (VPN ke baghair aksar 522).
  static bool _gateway(int s) => s == 502 || s == 503 || s == 504 || (s >= 520 && s <= 524);

  static Future<Map<String, dynamic>> _req(String method, String path,
      {Map<String, dynamic>? body, bool notifyAuth = true}) async {
    final sentToken = token;
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (sentToken != null) 'Authorization': 'Bearer $sentToken',
    };
    final attempts = method == 'GET' ? 3 : 1;   // sirf GET dobara (POST / DELETE nahi)
    var timedOut = false;
    for (var i = 0; i < attempts; i++) {
      try {
        http.Response r;
        if (method == 'GET') {
          r = await http.get(_u(path), headers: headers).timeout(const Duration(seconds: 25));
        } else if (method == 'DELETE') {
          r = await http.delete(_u(path), headers: headers).timeout(const Duration(seconds: 25));
        } else {
          r = await http
              .post(_u(path), headers: headers, body: jsonEncode(body ?? <String, dynamic>{}))
              .timeout(const Duration(seconds: 25));
        }
        final out = _decode(r);
        if (offline.value) offline.value = false;
        return out;
      } on ApiException catch (e) {
        if (_gateway(e.status)) {
          if (i < attempts - 1) { await Future.delayed(Duration(seconds: i + 1)); continue; }
          offline.value = true;
          throw ApiException('Server tak raasta nahi ban raha. Thori dair baad dobara koshish karein.', e.status, code: 'network');
        }
        if (offline.value) offline.value = false; // server ne jawab diya = net chal raha hai
        // Is token se request gayi aur server ne kaha "dobara login": session khatam
        if (e.authExpired && notifyAuth && sentToken != null && token == sentToken) {
          await clearSession();
          onAuthExpired?.call();
        }
        rethrow; // server ne jawab de diya (ghalat password, 404 ...) - dobara bhejne ka faida nahi
      } on TimeoutException {
        timedOut = true;
      } catch (_) {
        timedOut = false;
      }
    }
    offline.value = true;
    throw ApiException(
      timedOut
          ? 'Server se jawab bohat dair se aa raha hai. Net / VPN check karke dobara koshish karein.'
          : 'Internet ya server se rabta nahi ho raha. Net / VPN check karein.',
      0,
      code: 'network',
    );
  }

  /// Server ka jawab JSON mein kholo; galti ho to ApiException.
  static Map<String, dynamic> _decode(http.Response r) {
    var data = <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is Map) data = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (r.statusCode >= 400 || data['ok'] == false) {
      final msg = s(data['message'] ?? data['error']);
      throw ApiException(
        msg.isEmpty ? 'Kuch masla aa gaya (${r.statusCode}). Dobara koshish karein.' : msg,
        r.statusCode,
        code: s(data['code']).isEmpty ? 'error' : s(data['code']),
        data: data,
      );
    }
    return data;
  }

  static Customer _customerOf(Map<String, dynamic> d) {
    final c = d['customer'];
    if (c is! Map) throw ApiException('Server ka jawab theek nahi aaya. Dobara koshish karein.', 500);
    return Customer.fromJson(Map<String, dynamic>.from(c));
  }

  static AuthResult _authResult(Map<String, dynamic> d) {
    final tok = s(d['token']);
    if (tok.isEmpty) throw ApiException('Server ka jawab theek nahi aaya. Dobara koshish karein.', 500);
    final c = _customerOf(d);
    unawaited(_saveSession(tok, c)); // token / customer foran set hota hai, phone mein save peeche chalta hai
    return AuthResult(c, s(d['message']));
  }

  // ------------------------------------------------------------------ auth (Phase C1 ki API)

  static Future<AuthResult> login(String phone, String password) async {
    final d = await _req('POST', '/api/customer/login/', body: {'phone': phone, 'password': password});
    return _authResult(d);
  }

  static Future<AuthResult> register({
    required String fullName,
    required String phone,
    required String email,
    required String city,
    required String address,
    required String password,
    required String confirmPassword,
  }) async {
    final d = await _req('POST', '/api/customer/register/', body: {
      'full_name': fullName,
      'phone': phone,
      'email': email,
      'city': city,
      'address': address,
      'password': password,
      'confirm_password': confirmPassword,
      'accept_privacy': true,
    });
    return _authResult(d);
  }

  /// Token ka customer (+ order OTP ki halat). Token ghalat ho to ApiException (authExpired) aur session khatam.
  static Future<MeResult> me() async {
    final d = await _req('GET', '/api/customer/me/');
    final c = _customerOf(d);
    await saveCustomer(c);
    return MeResult(c, toB(d['order_otp_required']), toB(d['order_verified']));
  }

  /// Logout: server ko batao (is phone ka push token wahan se hat jaye), phir phone se token mita do.
  /// Net na ho to bhi phone se logout ho jata hai.
  static Future<void> logout({String? pushToken}) async {
    if (token != null) {
      try {
        await _req('POST', '/api/customer/logout/',
            body: {if (pushToken != null && pushToken.isNotEmpty) 'push_token': pushToken}, notifyAuth: false);
      } catch (_) {}
    }
    await clearSession();
  }

  /// Order OTP bhejo (email par). Bharosay-mand customer ko `skip` true milta hai.
  static Future<OtpSendResult> otpSend() async {
    final d = await _req('POST', '/api/customer/otp/send/');
    return OtpSendResult(
      skip: toB(d['skip_otp']),
      email: s(d['email']),
      message: s(d['message']),
      resendAfter: toI(d['resend_after'], 60),
      emailSent: d['email_sent'] == null ? true : toB(d['email_sent']),
    );
  }

  /// 6-digit OTP check. Theek ho to taza customer (phone_verified true).
  static Future<Customer> otpVerify(String code) async {
    final d = await _req('POST', '/api/customer/otp/verify/', body: {'code': code});
    final c = _customerOf(d);
    await saveCustomer(c);
    return c;
  }

  /// Password bhool gaye: phone par code bhejo. Jawab hamesha ek jaisa (phone registered ho ya na ho).
  static Future<String> forgotPassword(String phone) async {
    final d = await _req('POST', '/api/customer/forgot-password/', body: {'phone': phone});
    return s(d['message']);
  }

  /// Code + naya password. Kamyabi par server ka message; purane saare login band ho jate hain.
  static Future<String> resetPassword({
    required String phone,
    required String code,
    required String password,
    required String confirmPassword,
  }) async {
    final d = await _req('POST', '/api/customer/reset-password/', body: {
      'phone': phone,
      'code': code,
      'password': password,
      'confirm_password': confirmPassword,
    });
    return s(d['message']);
  }

  /// Push token server par register (Phase C11 yahi use karegi).
  static Future<void> registerPushToken(String pushToken) async {
    await _req('POST', '/api/customer/push-token/', body: {'token': pushToken, 'platform': 'android'});
  }

  // ------------------------------------------------------------------ area / location / home (Phase C4 ki API)

  /// Area chuno (khali = sab areas) aur phone mein save karo.
  static Future<void> saveArea(String value) async {
    area = value.trim();
    areaChosen = true;
    areaPrompted = true;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kArea, area);
      await p.setBool(_kAreaChosen, true);
      await p.setBool(_kAreaPrompted, true);
    } catch (_) {}
  }

  /// Area picker pehli dafa dikha diya - dobara apne aap nahi khulega.
  static Future<void> markAreaPrompted() async {
    areaPrompted = true;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kAreaPrompted, true);
    } catch (_) {}
  }

  static Future<void> saveLocationLocal(double la, double lo) async {
    lat = la;
    lng = lo;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setDouble(_kLat, la);
      await p.setDouble(_kLng, lo);
    } catch (_) {}
  }

  static Future<void> clearLocationLocal() async {
    lat = null;
    lng = null;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kLat);
      await p.remove(_kLng);
    } catch (_) {}
  }

  /// Home ka data. `master` ho to us bari category ki sub-categories. Kamyab (aur master nahi) jawab phone mein save hota hai,
  /// taake net band ho to purana data dikh sake.
  static Future<HomeData> home({int? master}) async {
    final q = <String, String>{
      if (areaChosen) 'area': area,
      if (master != null) 'master': '$master',
      if (lat != null && lng != null) 'lat': lat!.toStringAsFixed(5),
      if (lat != null && lng != null) 'lng': lng!.toStringAsFixed(5),
    };
    final path = Uri(path: '/api/customer/home/', queryParameters: q.isEmpty ? null : q).toString();
    final d = await _req('GET', path);
    if (master == null) {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(_kHomeCache, jsonEncode(d));
      } catch (_) {}
    }
    return HomeData.fromJson(d);
  }

  /// Phone mein save kiya hua aakhri Home (net band ho to). Na ho / kharab ho to null.
  static Future<HomeData?> cachedHome() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kHomeCache);
      if (raw == null) return null;
      final m = jsonDecode(raw);
      return m is Map ? HomeData.fromJson(Map<String, dynamic>.from(m)) : null;
    } catch (_) {
      return null;
    }
  }

  /// Areas ki list (shehar -> areas).
  static Future<List<AreaGroup>> areas() async {
    final d = await _req('GET', '/api/customer/areas/');
    return listOfMaps(d['groups']).map(AreaGroup.fromJson).toList();
  }

  /// GPS location server ko (login customer ki profile mein save + nazdeeki area ka mashwara).
  static Future<LocationResult> sendLocation(double la, double lo) async {
    final d = await _req('POST', '/api/customer/location/', body: {'lat': la, 'lng': lo});
    return LocationResult.fromJson(d);
  }

  /// Saved location hatao (server par bhi, login ho to).
  static Future<void> clearLocation() async {
    await clearLocationLocal();
    if (token != null) {
      try {
        await _req('DELETE', '/api/customer/location/', notifyAuth: false);
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------------ stores (Phase C5 ki API)

  /// Area / location ke params (Home jaise): chuna hua area aur GPS (ho to).
  static Map<String, String> _browseParams() => {
        if (areaChosen) 'area': area,
        if (lat != null && lng != null) 'lat': lat!.toStringAsFixed(5),
        if (lat != null && lng != null) 'lng': lng!.toStringAsFixed(5),
      };

  /// Stores ki list (filters + sort + page). Bina filter / sort ka pehla page kamyab ho to phone mein save hota hai,
  /// taake net band ho to dikh sake.
  static Future<StoreListData> stores(StoreQuery query, {int page = 1}) async {
    final q = <String, String>{
      ..._browseParams(),
      ...query.toParams(),
      if (page > 1) 'page': '$page',
    };
    final path = Uri(path: '/api/customer/stores/', queryParameters: q.isEmpty ? null : q).toString();
    final d = await _req('GET', path);
    if (page == 1 && !query.hasFilters && query.sort.isEmpty) {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(_kStoresCache, jsonEncode(d));
      } catch (_) {}
    }
    return StoreListData.fromJson(d);
  }

  /// Phone mein save kiya hua aakhri (bina filter) pehla page. Na ho / kharab ho to null.
  static Future<StoreListData?> cachedStores() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kStoresCache);
      if (raw == null) return null;
      final m = jsonDecode(raw);
      return m is Map ? StoreListData.fromJson(Map<String, dynamic>.from(m)) : null;
    } catch (_) {
      return null;
    }
  }

  /// Ek store ka poora page. `category`: null = sab, 0 = bina category wale.
  static Future<StoreDetailData> storeDetail(int id, {int? category, String q = '', int page = 1}) async {
    final params = <String, String>{
      ..._browseParams(),
      if (category != null) 'category': '$category',
      if (q.isNotEmpty) 'q': q,
      if (page > 1) 'page': '$page',
    };
    final path =
        Uri(path: '/api/customer/stores/$id/', queryParameters: params.isEmpty ? null : params).toString();
    final d = await _req('GET', path);
    return StoreDetailData.fromJson(d);
  }

  // ------------------------------------------------------------------ products (Phase C6 ki API)

  /// Products ki list / search (filters + sort + page). Guest bhi chalta hai.
  /// `perPage`: ek page mein kitne products (khali = server ka default 24).
  static Future<ProductListData> products(ProductQuery query, {int page = 1, int? perPage}) async {
    final q = <String, String>{
      ..._browseParams(),
      ...query.toParams(),
      if (page > 1) 'page': '$page',
      if (perPage != null) 'per_page': '$perPage',
    };
    final path = Uri(path: '/api/customer/products/', queryParameters: q.isEmpty ? null : q).toString();
    final d = await _req('GET', path);
    return ProductListData.fromJson(d);
  }

  /// Ek product ka poora page (tasveeren, qeemat + offer, stock, store, milte julte).
  static Future<ProductDetailData> productDetail(int id) async {
    final params = _browseParams();
    final path = Uri(path: '/api/customer/products/$id/', queryParameters: params.isEmpty ? null : params).toString();
    final d = await _req('GET', path);
    return ProductDetailData.fromJson(d);
  }

  /// Typing ke waqt halki suggestions (products / stores / categories).
  static Future<SuggestData> suggest(String q) async {
    final params = <String, String>{..._browseParams(), 'q': q};
    final path = Uri(path: '/api/customer/search/suggest/', queryParameters: params).toString();
    final d = await _req('GET', path);
    return SuggestData.fromJson(d);
  }

  // ------------------------------------------------------------------ cart (Phase C7 ki API)

  /// Login customer ka server cart (qeemat / stock taza dekh kar).
  static Future<CartResult> cart() async => CartResult.fromJson(await _req('GET', '/api/customer/cart/'));

  /// Guest ka local cart dikhane ke liye (qeemat, total, warning). Server par kuch save nahi hota.
  static Future<CartResult> cartPreview(List<Map<String, int>> items) async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/preview/', body: {'items': items}));

  /// Cart mein dalo. Doosre store ka maal ho to ApiException (code `cart_conflict`); `replace` se purana cart saaf.
  static Future<CartResult> cartAdd(int productId, int quantity, {bool replace = false}) async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/add/', body: {
        'product_id': productId,
        'quantity': quantity,
        if (areaChosen) 'area': area,
        if (replace) 'replace_cart': true,
      }));

  /// Quantity badlo (0 = hata do).
  static Future<CartResult> cartUpdate(int productId, int quantity) async => CartResult.fromJson(
      await _req('POST', '/api/customer/cart/update/', body: {'product_id': productId, 'quantity': quantity}));

  static Future<CartResult> cartRemove(int productId) async => CartResult.fromJson(
      await _req('POST', '/api/customer/cart/remove/', body: {'product_id': productId}));

  static Future<CartResult> cartClear() async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/clear/'));

  /// 'Qeemat badal gayi' alert dekh liya.
  static Future<CartResult> cartAck() async => CartResult.fromJson(await _req('POST', '/api/customer/cart/ack/'));

  /// Guest ka local cart login ke baad server cart mein jode.
  static Future<CartResult> cartMerge(List<Map<String, int>> items) async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/merge/', body: {'items': items}));

  // ------------------------------------------------------------------ checkout (Phase C8 ki API)

  static String _q(Map<String, String?> p) {
    final parts = <String>[];
    p.forEach((k, v) {
      if (v != null && v.isNotEmpty) parts.add('$k=${Uri.encodeQueryComponent(v)}');
    });
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  /// Checkout ka poora hisaab: addresses, delivery, payment, coupon, bill. Kuch save nahi hota.
  static Future<CheckoutData> checkout({String? deliveryType, String? coupon, int? addressId}) async {
    final d = await _req(
        'GET',
        '/api/customer/checkout/${_q({
          'delivery_type': deliveryType,
          'coupon': coupon,
          'address_id': addressId?.toString(),
        })}');
    return CheckoutData.fromJson(asMap(d['checkout']));
  }

  /// Coupon parkho. Ghalat ho to ApiException (code `coupon_invalid`).
  static Future<CouponResult> couponApply(String code, {String? deliveryType, int? addressId}) async =>
      CouponResult.fromJson(await _req('POST', '/api/customer/coupon/apply/', body: {
        'code': code,
        if (deliveryType != null) 'delivery_type': deliveryType,
        if (addressId != null) 'address_id': addressId,
      }));

  static Future<CouponResult> couponRemove({String? deliveryType, int? addressId}) async =>
      CouponResult.fromJson(await _req('POST', '/api/customer/coupon/remove/', body: {
        if (deliveryType != null) 'delivery_type': deliveryType,
        if (addressId != null) 'address_id': addressId,
      }));

  /// Order place. Wahi `idempotencyKey` dobara bhejne par naya order nahi banta (`duplicate: true`).
  /// POST kabhi khud dobara nahi bheja jata; net toot jaye to caller wahi key se dobara bheje.
  static Future<PlaceResult> placeOrder({
    required String idempotencyKey,
    required int? addressId,
    required String deliveryType,
    required String paymentMethod,
    String? coupon,
    double? expectedTotal,
  }) async =>
      PlaceResult.fromJson(await _req('POST', '/api/customer/orders/place/', body: {
        'idempotency_key': idempotencyKey,
        if (addressId != null) 'address_id': addressId,
        'delivery_type': deliveryType,
        'payment_method': paymentMethod,
        if (coupon != null && coupon.isNotEmpty) 'coupon': coupon,
        if (expectedTotal != null) 'expected_total': expectedTotal,
      }));

  // ------------------------------------------------------------------ orders (Phase C9)

  /// Orders ki list. `tab`: 'active' (chal rahe) ya 'past' (purane). Pehla page kamyab ho to phone mein save hota hai
  /// (net band ho to dikhane ke liye); logout par mit jata hai.
  static Future<OrderListData> orders(String tab, {int page = 1}) async {
    final path = '/api/customer/orders/${_q({'tab': tab, if (page > 1) 'page': '$page'})}';
    final d = await _req('GET', path);
    if (page == 1) {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString('$_kOrdersCache$tab', jsonEncode(d));
      } catch (_) {}
    }
    return OrderListData.fromJson(d);
  }

  /// Phone mein save kiya hua pehla page. Na ho / kharab ho / login nahi to null.
  static Future<OrderListData?> cachedOrders(String tab) async {
    if (token == null) return null;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('$_kOrdersCache$tab');
      if (raw == null) return null;
      final m = jsonDecode(raw);
      return m is Map ? OrderListData.fromJson(Map<String, dynamic>.from(m)) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<OrderDetail> orderDetail(int id) async {
    final d = await _req('GET', '/api/customer/orders/$id/');
    return OrderDetail.fromJson(asMap(d['order']));
  }

  /// Order cancel (sirf allowed status mein; warna ApiException, code `not_cancellable`). Naya detail wapas.
  static Future<OrderDetail> cancelOrder(int id, {String reason = ''}) async {
    final d = await _req('POST', '/api/customer/orders/$id/cancel/', body: {if (reason.isNotEmpty) 'reason': reason});
    return OrderDetail.fromJson(asMap(d['order']));
  }

  /// Purane order ka maal cart mein. Cart mein pehle se maal ho to ApiException code `cart_not_empty`
  /// (puch kar `replace: true` ke sath dobara). Kuch available na ho to code `nothing_available`.
  static Future<ReorderResult> reorder(int id, {bool replace = false}) async =>
      ReorderResult.fromJson(await _req('POST', '/api/customer/orders/$id/reorder/',
          body: {if (replace) 'replace_cart': true}));

  /// Order ka delivery address badlo (sirf jab store ne qubool na kiya ho). Naya detail wapas.
  static Future<OrderDetail> changeOrderAddress(int id, int addressId) async {
    final d = await _req('POST', '/api/customer/orders/$id/address/', body: {'address_id': addressId});
    return OrderDetail.fromJson(asMap(d['order']));
  }

  // ------------------------------------------------------------------ live tracking + chat (Phase C10)

  /// Rider ki taza location. `active` false ho to map band (deliver / cancel / rider raste mein nahi).
  static Future<TrackData> orderTrack(int id) async =>
      TrackData.fromJson(await _req('GET', '/api/customer/orders/$id/track/'));

  /// Order ki (support) chat. `afterId` 0 = aakhri paigham; warna us id ke baad ke naye paigham.
  static Future<ChatData> orderChat(int id, {int afterId = 0}) async =>
      ChatData.fromJson(await _req('GET', '/api/customer/orders/$id/chat/${_q({if (afterId > 0) 'after_id': '$afterId'})}'));

  /// Paigham bhejo. POST khud dobara nahi bheja jata (double paigham na ho).
  static Future<ChatMsg> sendChat(int id, String text) async {
    final d = await _req('POST', '/api/customer/orders/$id/chat/send/', body: {'message': text});
    return ChatMsg.fromJson(asMap(d['message']));
  }

  /// Na-parhe paighamon ki ginti (orderId ho to sirf us order ki).
  static Future<int> chatUnread({int? orderId}) async {
    final d = await _req('GET', '/api/customer/chat/unread/${_q({if (orderId != null) 'order': '$orderId'})}');
    return toI(d['unread']);
  }

  // ------------------------------------------------------------------ profile, addresses, account (Phase C15)

  static Future<ProfileData> profile() async =>
      ProfileData.fromJson(asMap((await _req('GET', '/api/customer/profile/'))['profile']));

  /// Profile save. Sirf wohi cheezen jati hain jo di jayen (gender / dob khali string = hata do).
  static Future<ProfileData> saveProfile({String? name, String? email, String? gender, String? dateOfBirth}) async {
    final d = await _req('POST', '/api/customer/profile/', body: {
      if (name != null) 'name': name,
      if (email != null) 'email': email,
      if (gender != null) 'gender': gender,
      if (dateOfBirth != null) 'date_of_birth': dateOfBirth,
    });
    final p = ProfileData.fromJson(asMap(d['profile']));
    await saveCustomer(p.customer); // phone mein bhi taza naam / email
    return p;
  }

  static Future<AddressListData> addresses() async =>
      AddressListData.fromJson(await _req('GET', '/api/customer/addresses/'));

  /// `id` null = naya address, warna us ko badlo (server merge karta hai).
  static Future<AddressListData> saveAddress(Map<String, dynamic> body, {int? id}) async => AddressListData.fromJson(
      await _req('POST', id == null ? '/api/customer/addresses/' : '/api/customer/addresses/$id/', body: body));

  static Future<AddressListData> deleteAddress(int id) async =>
      AddressListData.fromJson(await _req('DELETE', '/api/customer/addresses/$id/'));

  static Future<AddressListData> setDefaultAddress(int id) async =>
      AddressListData.fromJson(await _req('POST', '/api/customer/addresses/$id/default/'));

  /// Password badlo. Kamyab hone par server naya token deta hai (is phone ka session chalta rahe, baqi phones logout).
  static Future<String> changePassword({
    required String current,
    required String next,
    required String confirm,
    String? pushToken,
  }) async {
    final d = await _req('POST', '/api/customer/password/', body: {
      'current_password': current,
      'new_password': next,
      'confirm_password': confirm,
      if (pushToken != null && pushToken.isNotEmpty) 'push_token': pushToken,
    });
    final tok = s(d['token']);
    final c = cachedCustomer;
    if (tok.isNotEmpty && c != null) await _saveSession(tok, c);
    return s(d['message']);
  }

  /// Account hatao (password + tasdeeq). Kamyab ho to session phone se bhi mit jata hai.
  static Future<String> deleteAccount(String password) async {
    final d = await _req('POST', '/api/customer/delete-account/',
        body: {'password': password, 'confirm': true}, notifyAuth: false);
    await clearSession();
    return s(d['message']);
  }

  // ------------------------------------------------------------------ notification inbox, settings, support (Phase C16)

  /// Inbox ka ek page (nayi pehle). `unreadOnly` = sirf na-parhi.
  static Future<NotificationListData> notifications({int page = 1, bool unreadOnly = false}) async =>
      NotificationListData.fromJson(await _req('GET',
          '/api/customer/notifications/${_q({if (page > 1) 'page': '$page', if (unreadOnly) 'unread': '1'})}'));

  /// Na-parhi ginti (bell ka badge). Halka.
  static Future<int> notificationsUnread() async =>
      toI((await _req('GET', '/api/customer/notifications/unread/'))['unread']);

  /// Kuch entries parhi hui; naye na-parhi ginti wapas.
  static Future<int> markNotificationsRead(List<int> ids) async =>
      toI((await _req('POST', '/api/customer/notifications/read/', body: {'ids': ids}))['unread']);

  static Future<void> markAllNotificationsRead() async {
    await _req('POST', '/api/customer/notifications/read-all/');
  }

  static Future<NotificationPrefs> notificationPrefs() async =>
      NotificationPrefs.fromJson(asMap((await _req('GET', '/api/customer/notifications/prefs/'))['prefs']));

  /// Sirf wohi badalta hai jo diya jaye.
  static Future<NotificationPrefs> saveNotificationPrefs({bool? orderUpdates, bool? offers}) async =>
      NotificationPrefs.fromJson(asMap((await _req('POST', '/api/customer/notifications/prefs/', body: {
        if (orderUpdates != null) 'order_updates': orderUpdates,
        if (offers != null) 'offers': offers,
      }))['prefs']));

  /// Madad (guest bhi). `orderId` ho (login) to us order ka pehle se likha WhatsApp message.
  static Future<SupportInfo> support({int? orderId}) async => SupportInfo.fromJson(asMap(
      (await _req('GET', '/api/customer/support/${_q({if (orderId != null) 'order': '$orderId'})}'))['support']));

  // ------------------------------------------------------------------ reviews + ratings (Phase C14)

  /// Rating ka form (login): kis ko rate kar sakte hain, ya pehle di hui rating + vendor ka jawab.
  static Future<OrderRateForm> orderRateForm(int orderId) async =>
      OrderRateForm.fromJson(await _req('GET', '/api/customer/orders/$orderId/rate/'));

  /// Rating do (delivered order, ek dafa). Pehle de chuke hon to ApiException code `already_rated`.
  static Future<OrderRateForm> rateOrder(
    int orderId, {
    int? vendorRating,
    String vendorComment = '',
    int? riderRating,
    String riderComment = '',
  }) async {
    final body = <String, dynamic>{
      if (vendorRating != null) 'vendor_rating': vendorRating,
      if (vendorRating != null && vendorComment.isNotEmpty) 'vendor_comment': vendorComment,
      if (riderRating != null) 'rider_rating': riderRating,
      if (riderRating != null && riderComment.isNotEmpty) 'rider_comment': riderComment,
    };
    return OrderRateForm.fromJson(await _req('POST', '/api/customer/orders/$orderId/rate/', body: body));
  }

  /// Store ki rating aur reviews (guest bhi).
  static Future<StoreReviewsData> storeReviews(int storeId, {int page = 1}) async {
    final path = Uri(
      path: '/api/customer/stores/$storeId/reviews/',
      queryParameters: page > 1 ? {'page': '$page'} : null,
    ).toString();
    return StoreReviewsData.fromJson(await _req('GET', path));
  }

  // ------------------------------------------------------------------ coupons + offers (Phase C13)

  /// Coupons ki list (login zaroori). `tab`: available / used / expired. `forCart` par har coupon par "is cart par
  /// lagta hai ya nahi" bhi aata hai (checkout ka coupon picker).
  static Future<CouponListData> coupons(String tab, {int page = 1, bool forCart = false}) async {
    final q = <String, String>{
      'tab': tab,
      if (page > 1) 'page': '$page',
      if (forCart) 'for_cart': '1',
    };
    final path = Uri(path: '/api/customer/coupons/', queryParameters: q).toString();
    return CouponListData.fromJson(await _req('GET', path));
  }

  /// Chal rahe offers ke products (guest bhi). `store`: ek store ke offers.
  static Future<OfferListData> offers({int? store, int page = 1}) async {
    final q = <String, String>{
      ..._browseParams(),
      if (store != null) 'store': '$store',
      if (page > 1) 'page': '$page',
    };
    final path = Uri(path: '/api/customer/offers/', queryParameters: q.isEmpty ? null : q).toString();
    return OfferListData.fromJson(await _req('GET', path));
  }

  // ------------------------------------------------------------------ wishlist + favorite stores (Phase C12)

  /// Pasandida products ki list (sirf login customer; guest par 401).
  static Future<WishlistData> wishlist() async =>
      WishlistData.fromJson(await _req('GET', '/api/customer/wishlist/'));

  /// Pasandida products ke ids (dil bharne ke liye, halka).
  static Future<Set<int>> wishlistIds() async {
    final d = await _req('GET', '/api/customer/wishlist/?ids_only=1');
    return _idSet(d['ids']);
  }

  /// Product ka dil seedha set karo (saved true/false). Dobara bhejna safe hai (toggle nahi, is liye double tap par ulta nahi).
  static Future<FavoriteToggleResult> setWishlist(int productId, bool saved) async =>
      FavoriteToggleResult.fromJson(
          await _req('POST', '/api/customer/wishlist/', body: {'product_id': productId, 'saved': saved}));

  /// Pasandida stores ki list (faasle ke liye GPS bheji jati hai, ho to).
  static Future<FavoriteStoresData> favoriteStores() async {
    final q = <String, String>{
      if (lat != null && lng != null) 'lat': lat!.toStringAsFixed(5),
      if (lat != null && lng != null) 'lng': lng!.toStringAsFixed(5),
    };
    final path = Uri(path: '/api/customer/favorites/stores/', queryParameters: q.isEmpty ? null : q).toString();
    return FavoriteStoresData.fromJson(await _req('GET', path));
  }

  static Future<Set<int>> favoriteStoreIds() async {
    final d = await _req('GET', '/api/customer/favorites/stores/?ids_only=1');
    return _idSet(d['ids']);
  }

  static Future<FavoriteToggleResult> setFavoriteStore(int storeId, bool saved) async =>
      FavoriteToggleResult.fromJson(
          await _req('POST', '/api/customer/favorites/stores/', body: {'store_id': storeId, 'saved': saved}));

  static Set<int> _idSet(dynamic v) => v is List ? v.map((e) => toI(e)).where((e) => e > 0).toSet() : <int>{};

  // ---- haal ki talashein (sirf phone mein, server par nahi)

  static const int _maxRecentSearches = 8;

  static Future<List<String>> recentSearches() async {
    try {
      final p = await SharedPreferences.getInstance();
      return (p.getStringList(_kRecentSearches) ?? <String>[]).where((e) => e.trim().isNotEmpty).toList();
    } catch (_) {
      return <String>[];
    }
  }

  /// Talash ka lafz sab se upar (duplicate hata kar, kul 8).
  static Future<List<String>> addRecentSearch(String text) async {
    final t = text.trim();
    final list = await recentSearches();
    if (t.length < 2) return list;
    list.removeWhere((e) => e.toLowerCase() == t.toLowerCase());
    list.insert(0, t);
    if (list.length > _maxRecentSearches) list.removeRange(_maxRecentSearches, list.length);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_kRecentSearches, list);
    } catch (_) {}
    return list;
  }

  static Future<void> removeRecentSearch(String text) async {
    final list = await recentSearches();
    list.removeWhere((e) => e.toLowerCase() == text.trim().toLowerCase());
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_kRecentSearches, list);
    } catch (_) {}
  }

  static Future<void> clearRecentSearches() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_kRecentSearches);
    } catch (_) {}
  }
}
