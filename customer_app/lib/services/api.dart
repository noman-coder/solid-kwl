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
import 'integrity.dart';

/// The server is fixed (never shown anywhere in the app; the customer cannot change it).
/// Only a developer can change it at build time:  --dart-define=API_BASE=https://...
const String kDefaultServer =
    String.fromEnvironment('API_BASE', defaultValue: 'https://khanewalconnect.store');

/// Where "Update now" takes the customer (Google Play page of this app). The server may send its own `store_url`.
const String kPlayStoreUrl = String.fromEnvironment('PLAY_URL',
    defaultValue: 'https://play.google.com/store/apps/details?id=com.khanewal.customer.app');

class ApiException implements Exception {
  final String message;
  final int status;

  /// The server's `code`: auth / locked / bad_login / phone_exists / wait ... ('network' when there is no connection).
  final String code;

  /// The rest of the server response (e.g. `resend_after`).
  final Map<String, dynamic> data;

  ApiException(this.message, this.status, {this.code = 'error', this.data = const {}});

  /// Token invalid / expired / password changed -> the user must log in again.
  bool get authExpired => status == 401 && code == 'auth';

  /// Could not reach the internet / server.
  bool get isNetwork => code == 'network';

  /// The server blocked too many requests / attempts (429).
  bool get rateLimited => status == 429;

  @override
  String toString() => message;
}

/// The Customer app's connection to the server (Bearer token, JSON). Customer API: `/api/customer/...`.
class Api {
  static const String server = kDefaultServer;
  static const String playStoreUrl = kPlayStoreUrl;

  /// Token issued after login (30 days). Null = guest.
  static String? token;

  /// Customer saved on the phone (to show the name as soon as the app opens, even without internet).
  static Customer? cachedCustomer;

  // ---- Browse (Phase C4): the customer's chosen area + GPS location. Also for guests (saved on the phone).
  /// Chosen area ('' = all areas). If `areaChosen` is false, the server uses the city of the logged-in customer's default address.
  static String area = '';
  static bool areaChosen = false;

  /// Has the area picker been shown once? (It is not forced again.)
  static bool areaPrompted = false;

  /// GPS location (only when the customer taps 'My location' themselves). Sent to the server to calculate distances.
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

  /// No connection to the internet / server (the last request failed) - the shell shows an 'offline' banner.
  /// Switches off automatically as soon as any request succeeds.
  static final ValueNotifier<bool> offline = ValueNotifier<bool>(false);

  /// Called when the token is invalid / expired (set by AppState): turn the customer into a guest + show a message.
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
      // corrupted saved data: start as a guest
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

  /// Save the latest customer data on the phone (after me()).
  static Future<void> saveCustomer(Customer c) async {
    cachedCustomer = c;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kCustomer, jsonEncode(c.raw));
    } catch (_) {}
  }

  /// Clear the token + saved customer (logout / session ended).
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

  /// Turn a server-relative path (/media/...) into a full URL (for images / the privacy page). A full URL is returned unchanged.
  static String absUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final base = server.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base${path.startsWith('/') ? '' : '/'}$path';
  }

  /// On a timeout or dropped connection, a GET is retried automatically (on slow / VPN connections the second attempt often works).
  /// A POST is never resent automatically (to avoid double actions / double orders).
  /// Cloudflare / gateway 52x and 502-504: the server could not be reached (often 522 without a VPN).
  static bool _gateway(int s) => s == 502 || s == 503 || s == 504 || (s >= 520 && s <= 524);

  /// These APIs need a Play Integrity token (login / signup / password reset / place order).
  static const Set<String> _integrityPaths = {
    '/api/customer/login/',
    '/api/customer/register/',
    '/api/customer/forgot-password/',
    '/api/customer/reset-password/',
    '/api/customer/orders/place/',
    '/api/customer/parchi/accept/',
  };

  /// Get a fresh nonce, get a token from Google, send both as headers. Empty map if anything fails (server decides).
  static Future<Map<String, String>> _integrityHeaders() async {
    try {
      final r = await http
          .post(_u('/api/customer/integrity/nonce/'), headers: {'Content-Type': 'application/json'}, body: '{}')
          .timeout(const Duration(seconds: 10));
      final m = jsonDecode(utf8.decode(r.bodyBytes));
      final nonce = (m is Map && m['ok'] == true) ? s(m['nonce']) : '';
      if (nonce.isEmpty) return {};
      final tok = await Integrity.token(nonce);
      if (tok == null) return {};
      return {'X-Integrity-Nonce': nonce, 'X-Integrity-Token': tok};
    } catch (_) {
      return {};
    }
  }

  static Future<Map<String, dynamic>> _req(String method, String path,
      {Map<String, dynamic>? body, bool notifyAuth = true}) async {
    final sentToken = token;
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (sentToken != null) 'Authorization': 'Bearer $sentToken',
      if (method != 'GET' && _integrityPaths.contains(path)) ...await _integrityHeaders(),
    };
    final attempts = method == 'GET' ? 3 : 1;   // only GET is retried (not POST / DELETE)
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
          throw ApiException('Could not reach the server. Please try again in a little while.', e.status, code: 'network');
        }
        if (offline.value) offline.value = false; // the server responded = the connection is working
        // The request was sent with this token and the server said "log in again": session ended
        if (e.authExpired && notifyAuth && sentToken != null && token == sentToken) {
          await clearSession();
          onAuthExpired?.call();
        }
        rethrow; // the server responded (wrong password, 404 ...) - resending would not help
      } on TimeoutException {
        timedOut = true;
      } catch (_) {
        timedOut = false;
      }
    }
    offline.value = true;
    throw ApiException(
      timedOut
          ? 'The server is taking too long to respond. Please check your internet / VPN and try again.'
          : 'Cannot connect to the internet or the server. Please check your internet / VPN.',
      0,
      code: 'network',
    );
  }

  /// Parse the server response as JSON; throw an ApiException on error.
  static Map<String, dynamic> _decode(http.Response r) {
    var data = <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is Map) data = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (r.statusCode >= 400 || data['ok'] == false) {
      final msg = s(data['message'] ?? data['error']);
      throw ApiException(
        msg.isEmpty ? 'Something went wrong (${r.statusCode}). Please try again.' : msg,
        r.statusCode,
        code: s(data['code']).isEmpty ? 'error' : s(data['code']),
        data: data,
      );
    }
    return data;
  }

  // ------------------------------------------------------------------ parchi order
  static Future<Map<String, dynamic>> parchiList() => _req('GET', '/api/customer/parchi/');
  static Future<void> parchiCancel(int id) async => _req('POST', '/api/customer/parchi/cancel/', body: {'id': id});
  static Future<void> parchiAccept(int id) async => _req('POST', '/api/customer/parchi/accept/', body: {'id': id});

  static Future<void> parchiSend({required int vendorId, required String imagePath, String note = ''}) async {
    final req = http.MultipartRequest('POST', _u('/api/customer/parchi/send/'))
      ..headers['Accept'] = 'application/json'
      ..fields['vendor_id'] = '$vendorId'
      ..fields['note'] = note
      ..files.add(await http.MultipartFile.fromPath('image', imagePath));
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    http.Response r;
    try {
      r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 90)));
    } catch (_) {
      throw ApiException('Could not upload the photo. Please check your internet and try again.', 0, code: 'network');
    }
    _decode(r);
  }

  static Customer _customerOf(Map<String, dynamic> d) {
    final c = d['customer'];
    if (c is! Map) throw ApiException('The server sent an invalid response. Please try again.', 500);
    return Customer.fromJson(Map<String, dynamic>.from(c));
  }

  static AuthResult _authResult(Map<String, dynamic> d) {
    final tok = s(d['token']);
    if (tok.isEmpty) throw ApiException('The server sent an invalid response. Please try again.', 500);
    final c = _customerOf(d);
    unawaited(_saveSession(tok, c)); // token / customer are set immediately; saving to the phone happens in the background
    return AuthResult(c, s(d['message']));
  }

  // ------------------------------------------------------------------ auth (Phase C1 API)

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

  /// The customer for the token (+ order OTP state). If the token is invalid: ApiException (authExpired) and the session ends.
  static Future<MeResult> me() async {
    final d = await _req('GET', '/api/customer/me/');
    final c = _customerOf(d);
    await saveCustomer(c);
    return MeResult(c, toB(d['order_otp_required']), toB(d['order_verified']));
  }

  /// Logout: tell the server (so this phone's push token is removed there), then clear the token from the phone.
  /// Even without internet, the logout still happens on the phone.
  static Future<void> logout({String? pushToken}) async {
    if (token != null) {
      try {
        await _req('POST', '/api/customer/logout/',
            body: {if (pushToken != null && pushToken.isNotEmpty) 'push_token': pushToken}, notifyAuth: false);
      } catch (_) {}
    }
    await clearSession();
  }

  /// Send the order OTP (by email). A trusted customer gets `skip` = true.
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

  /// Verify the 6-digit OTP. If correct, returns the updated customer (phone_verified true).
  static Future<Customer> otpVerify(String code) async {
    final d = await _req('POST', '/api/customer/otp/verify/', body: {'code': code});
    final c = _customerOf(d);
    await saveCustomer(c);
    return c;
  }

  /// Forgot password: send a code to the phone. The response is always the same (whether or not the phone is registered).
  static Future<String> forgotPassword(String phone) async {
    final d = await _req('POST', '/api/customer/forgot-password/', body: {'phone': phone});
    return s(d['message']);
  }

  /// Code + new password. Returns the server message on success; all old logins are signed out.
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

  /// Register the push token on the server (Phase C11 will use this).
  /// Usage time ping (UsageTracker har 30 sec, sirf jab app screen par ho). Khamosh: dobara try nahi,
  /// offline banner / logout par asar nahi, koi error nahi phenkta.
  static Future<void> usagePing() async {
    final t = token;
    if (t == null) return;
    try {
      await http
          .post(_u('/api/customer/usage/ping/'),
              headers: {'Content-Type': 'application/json', 'Accept': 'application/json', 'Authorization': 'Bearer $t'},
              body: jsonEncode({'app_version': kAppVersion}))
          .timeout(const Duration(seconds: 15));
    } catch (_) {}
  }

  /// Newest version info (works for guests too): {latest_code, latest_version, min_code, message, store_url}.
  static Future<Map<String, dynamic>> appVersionInfo(int build) async =>
      _req('GET', '/api/customer/app-version/?build=$build', notifyAuth: false);

  static Future<void> registerPushToken(String pushToken) async {
    await _req('POST', '/api/customer/push-token/', body: {'token': pushToken, 'platform': 'android'});
  }

  // ------------------------------------------------------------------ area / location / home (Phase C4 API)

  /// Choose an area (empty = all areas) and save it on the phone.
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

  /// The area picker has been shown once - it will not open again by itself.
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

  /// Home data. If `master` is given, the sub-categories of that main category. A successful response (without master) is saved on the phone,
  /// so the old data can be shown when the internet is down.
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

  /// The last Home saved on the phone (when offline). Null if missing / corrupted.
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

  /// List of areas (city -> areas).
  static Future<List<AreaGroup>> areas() async {
    final d = await _req('GET', '/api/customer/areas/');
    return listOfMaps(d['groups']).map(AreaGroup.fromJson).toList();
  }

  /// Send the GPS location to the server (saved in the logged-in customer's profile + a nearby-area suggestion).
  static Future<LocationResult> sendLocation(double la, double lo) async {
    final d = await _req('POST', '/api/customer/location/', body: {'lat': la, 'lng': lo});
    return LocationResult.fromJson(d);
  }

  /// Remove the saved location (also on the server, if logged in).
  static Future<void> clearLocation() async {
    await clearLocationLocal();
    if (token != null) {
      try {
        await _req('DELETE', '/api/customer/location/', notifyAuth: false);
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------------ stores (Phase C5 API)

  /// Area / location params (like Home): the chosen area and GPS (if any).
  static Map<String, String> _browseParams() => {
        if (areaChosen) 'area': area,
        if (lat != null && lng != null) 'lat': lat!.toStringAsFixed(5),
        if (lat != null && lng != null) 'lng': lng!.toStringAsFixed(5),
      };

  /// List of stores (filters + sort + page). A successful first page without filter / sort is saved on the phone,
  /// so it can be shown when the internet is down.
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

  /// The last first page (no filter) saved on the phone. Null if missing / corrupted.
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

  /// The full page of one store. `category`: null = all, 0 = uncategorized.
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

  // ------------------------------------------------------------------ products (Phase C6 API)

  /// Product list / search (filters + sort + page). Guests can use it too.
  /// `perPage`: how many products per page (empty = server default 24).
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

  /// The full page of one product (images, price + offer, stock, store, similar items).
  static Future<ProductDetailData> productDetail(int id) async {
    final params = _browseParams();
    final path = Uri(path: '/api/customer/products/$id/', queryParameters: params.isEmpty ? null : params).toString();
    final d = await _req('GET', path);
    return ProductDetailData.fromJson(d);
  }

  /// Lightweight suggestions while typing (products / stores / categories).
  static Future<SuggestData> suggest(String q) async {
    final params = <String, String>{..._browseParams(), 'q': q};
    final path = Uri(path: '/api/customer/search/suggest/', queryParameters: params).toString();
    final d = await _req('GET', path);
    return SuggestData.fromJson(d);
  }

  // ------------------------------------------------------------------ cart (Phase C7 API)

  /// The logged-in customer's server cart (with fresh price / stock).
  static Future<CartResult> cart() async => CartResult.fromJson(await _req('GET', '/api/customer/cart/'));

  /// To show the guest's local cart (price, total, warning). Nothing is saved on the server.
  static Future<CartResult> cartPreview(List<Map<String, int>> items) async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/preview/', body: {'items': items}));

  /// Add to cart. If items from another store are in the cart: ApiException (code `cart_conflict`); `replace` clears the old cart.
  static Future<CartResult> cartAdd(int productId, int quantity, {bool replace = false}) async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/add/', body: {
        'product_id': productId,
        'quantity': quantity,
        if (areaChosen) 'area': area,
        if (replace) 'replace_cart': true,
      }));

  /// Change the quantity (0 = remove).
  static Future<CartResult> cartUpdate(int productId, int quantity) async => CartResult.fromJson(
      await _req('POST', '/api/customer/cart/update/', body: {'product_id': productId, 'quantity': quantity}));

  static Future<CartResult> cartRemove(int productId) async => CartResult.fromJson(
      await _req('POST', '/api/customer/cart/remove/', body: {'product_id': productId}));

  static Future<CartResult> cartClear() async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/clear/'));

  /// The 'Price changed' alert has been seen.
  static Future<CartResult> cartAck() async => CartResult.fromJson(await _req('POST', '/api/customer/cart/ack/'));

  /// Merge the guest's local cart into the server cart after login.
  static Future<CartResult> cartMerge(List<Map<String, int>> items) async =>
      CartResult.fromJson(await _req('POST', '/api/customer/cart/merge/', body: {'items': items}));

  // ------------------------------------------------------------------ checkout (Phase C8 API)

  static String _q(Map<String, String?> p) {
    final parts = <String>[];
    p.forEach((k, v) {
      if (v != null && v.isNotEmpty) parts.add('$k=${Uri.encodeQueryComponent(v)}');
    });
    return parts.isEmpty ? '' : '?${parts.join('&')}';
  }

  /// The full checkout summary: addresses, delivery, payment, coupon, bill. Nothing is saved.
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

  /// Validate a coupon. If invalid: ApiException (code `coupon_invalid`).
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

  /// Place an order. Resending the same `idempotencyKey` does not create a new order (`duplicate: true`).
  /// A POST is never resent automatically; if the connection drops, the caller should resend with the same key.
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

  /// List of orders. `tab`: 'active' (in progress) or 'past' (older). A successful first page is saved on the phone
  /// (to show when offline); it is cleared on logout.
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

  /// The first page saved on the phone. Null if missing / corrupted / not logged in.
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

  /// Cancel an order (only in allowed statuses; otherwise ApiException, code `not_cancellable`). Returns the new detail.
  static Future<OrderDetail> cancelOrder(int id, {String reason = ''}) async {
    final d = await _req('POST', '/api/customer/orders/$id/cancel/', body: {if (reason.isNotEmpty) 'reason': reason});
    return OrderDetail.fromJson(asMap(d['order']));
  }

  /// Put the items of an old order into the cart. If the cart already has items: ApiException code `cart_not_empty`
  /// (ask the user, then retry with `replace: true`). If nothing is available: code `nothing_available`.
  static Future<ReorderResult> reorder(int id, {bool replace = false}) async =>
      ReorderResult.fromJson(await _req('POST', '/api/customer/orders/$id/reorder/',
          body: {if (replace) 'replace_cart': true}));

  /// Change the delivery address of an order (only while the store has not accepted it). Returns the new detail.
  static Future<OrderDetail> changeOrderAddress(int id, int addressId) async {
    final d = await _req('POST', '/api/customer/orders/$id/address/', body: {'address_id': addressId});
    return OrderDetail.fromJson(asMap(d['order']));
  }

  // ------------------------------------------------------------------ live tracking + chat (Phase C10)

  /// The rider's latest location. If `active` is false the map is off (delivered / cancelled / rider not on the way).
  static Future<TrackData> orderTrack(int id) async =>
      TrackData.fromJson(await _req('GET', '/api/customer/orders/$id/track/'));

  /// The order's (support) chat. `afterId` 0 = latest messages; otherwise new messages after that id.
  static Future<ChatData> orderChat(int id, {int afterId = 0}) async =>
      ChatData.fromJson(await _req('GET', '/api/customer/orders/$id/chat/${_q({if (afterId > 0) 'after_id': '$afterId'})}'));

  /// Send a message. A POST is never resent automatically (to avoid duplicate messages).
  static Future<ChatMsg> sendChat(int id, String text) async {
    final d = await _req('POST', '/api/customer/orders/$id/chat/send/', body: {'message': text});
    return ChatMsg.fromJson(asMap(d['message']));
  }

  /// Count of unread messages (only for that order if orderId is given).
  static Future<int> chatUnread({int? orderId}) async {
    final d = await _req('GET', '/api/customer/chat/unread/${_q({if (orderId != null) 'order': '$orderId'})}');
    return toI(d['unread']);
  }

  // ------------------------------------------------------------------ profile, addresses, account (Phase C15)

  static Future<ProfileData> profile() async =>
      ProfileData.fromJson(asMap((await _req('GET', '/api/customer/profile/'))['profile']));

  /// Save the profile. Only the fields that are given are sent (gender / dob empty string = clear).
  static Future<ProfileData> saveProfile({String? name, String? email, String? gender, String? dateOfBirth}) async {
    final d = await _req('POST', '/api/customer/profile/', body: {
      if (name != null) 'name': name,
      if (email != null) 'email': email,
      if (gender != null) 'gender': gender,
      if (dateOfBirth != null) 'date_of_birth': dateOfBirth,
    });
    final p = ProfileData.fromJson(asMap(d['profile']));
    await saveCustomer(p.customer); // also save the latest name / email on the phone
    return p;
  }

  static Future<AddressListData> addresses() async =>
      AddressListData.fromJson(await _req('GET', '/api/customer/addresses/'));

  /// `id` null = new address, otherwise edit that one (the server merges).
  static Future<AddressListData> saveAddress(Map<String, dynamic> body, {int? id}) async => AddressListData.fromJson(
      await _req('POST', id == null ? '/api/customer/addresses/' : '/api/customer/addresses/$id/', body: body));

  static Future<AddressListData> deleteAddress(int id) async =>
      AddressListData.fromJson(await _req('DELETE', '/api/customer/addresses/$id/'));

  static Future<AddressListData> setDefaultAddress(int id) async =>
      AddressListData.fromJson(await _req('POST', '/api/customer/addresses/$id/default/'));

  /// Change the password. On success the server issues a new token (this phone stays signed in, other phones are logged out).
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

  /// Delete the account (password + confirmation). On success the session is also cleared from the phone.
  static Future<String> deleteAccount(String password) async {
    final d = await _req('POST', '/api/customer/delete-account/',
        body: {'password': password, 'confirm': true}, notifyAuth: false);
    await clearSession();
    return s(d['message']);
  }

  // ------------------------------------------------------------------ notification inbox, settings, support (Phase C16)

  /// One page of the inbox (newest first). `unreadOnly` = only unread.
  static Future<NotificationListData> notifications({int page = 1, bool unreadOnly = false}) async =>
      NotificationListData.fromJson(await _req('GET',
          '/api/customer/notifications/${_q({if (page > 1) 'page': '$page', if (unreadOnly) 'unread': '1'})}'));

  /// Unread count (bell badge). Lightweight.
  static Future<int> notificationsUnread() async =>
      toI((await _req('GET', '/api/customer/notifications/unread/'))['unread']);

  /// Mark some entries as read; returns the new unread count.
  static Future<int> markNotificationsRead(List<int> ids) async =>
      toI((await _req('POST', '/api/customer/notifications/read/', body: {'ids': ids}))['unread']);

  static Future<void> markAllNotificationsRead() async {
    await _req('POST', '/api/customer/notifications/read-all/');
  }

  static Future<NotificationPrefs> notificationPrefs() async =>
      NotificationPrefs.fromJson(asMap((await _req('GET', '/api/customer/notifications/prefs/'))['prefs']));

  /// Changes only what is given.
  static Future<NotificationPrefs> saveNotificationPrefs({bool? orderUpdates, bool? offers}) async =>
      NotificationPrefs.fromJson(asMap((await _req('POST', '/api/customer/notifications/prefs/', body: {
        if (orderUpdates != null) 'order_updates': orderUpdates,
        if (offers != null) 'offers': offers,
      }))['prefs']));

  /// Help (guests too). If `orderId` is given (logged in): the pre-written WhatsApp message for that order.
  static Future<SupportInfo> support({int? orderId}) async => SupportInfo.fromJson(asMap(
      (await _req('GET', '/api/customer/support/${_q({if (orderId != null) 'order': '$orderId'})}'))['support']));

  // ------------------------------------------------------------------ reviews + ratings (Phase C14)

  /// The rating form (login): who can be rated, or the rating already given + the vendor reply.
  static Future<OrderRateForm> orderRateForm(int orderId) async =>
      OrderRateForm.fromJson(await _req('GET', '/api/customer/orders/$orderId/rate/'));

  /// Submit a rating (delivered order, once). If already rated: ApiException code `already_rated`.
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

  /// Store rating and reviews (guests too).
  static Future<StoreReviewsData> storeReviews(int storeId, {int page = 1}) async {
    final path = Uri(
      path: '/api/customer/stores/$storeId/reviews/',
      queryParameters: page > 1 ? {'page': '$page'} : null,
    ).toString();
    return StoreReviewsData.fromJson(await _req('GET', path));
  }

  // ------------------------------------------------------------------ coupons + offers (Phase C13)

  /// List of coupons (login required). `tab`: available / used / expired. With `forCart`, each coupon also says "applies to this cart
  /// or not" (the checkout coupon picker).
  static Future<CouponListData> coupons(String tab, {int page = 1, bool forCart = false}) async {
    final q = <String, String>{
      'tab': tab,
      if (page > 1) 'page': '$page',
      if (forCart) 'for_cart': '1',
    };
    final path = Uri(path: '/api/customer/coupons/', queryParameters: q).toString();
    return CouponListData.fromJson(await _req('GET', path));
  }

  /// Products with running offers (guests too). `store`: offers of one store.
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

  /// List of favorite products (logged-in customers only; 401 for guests).
  static Future<WishlistData> wishlist() async =>
      WishlistData.fromJson(await _req('GET', '/api/customer/wishlist/'));

  /// IDs of favorite products (to fill the heart icons; lightweight).
  static Future<Set<int>> wishlistIds() async {
    final d = await _req('GET', '/api/customer/wishlist/?ids_only=1');
    return _idSet(d['ids']);
  }

  /// Set the product heart directly (saved true/false). Resending is safe (it is not a toggle, so a double tap does not reverse it).
  static Future<FavoriteToggleResult> setWishlist(int productId, bool saved) async =>
      FavoriteToggleResult.fromJson(
          await _req('POST', '/api/customer/wishlist/', body: {'product_id': productId, 'saved': saved}));

  /// List of favorite stores (GPS is sent for distances, if available).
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

  // ---- recent searches (only on the phone, not on the server)

  static const int _maxRecentSearches = 8;

  static Future<List<String>> recentSearches() async {
    try {
      final p = await SharedPreferences.getInstance();
      return (p.getStringList(_kRecentSearches) ?? <String>[]).where((e) => e.trim().isNotEmpty).toList();
    } catch (_) {
      return <String>[];
    }
  }

  /// Put the search term at the top (removing duplicates, 8 in total).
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
