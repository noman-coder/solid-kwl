import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/coupons.dart';
import '../models/reviews.dart';
import '../models/offers.dart';
import '../models/dashboard.dart';
import '../models/order_detail.dart';
import '../models/orders.dart';
import '../models/products.dart';
import '../models/profile.dart';
import '../models/rider_cash.dart';
import '../models/sales.dart';
import '../models/stock.dart';
import '../models/store_settings.dart';
import '../models/vendor.dart';
import '../utils.dart';

/// Server fixed hai (app mein kahin dikhaya nahi jata, vendor badal nahi sakta).
/// Sirf developer build ke waqt badal sakta hai:  --dart-define=API_BASE=https://...
const String kDefaultServer =
    String.fromEnvironment('API_BASE', defaultValue: 'https://khanewalconnect.store');

class ApiException implements Exception {
  final String message;
  final int status;

  /// Server ka `code`: auth / pending / locked / bad_login / error ... (net na ho to 'network').
  final String code;

  /// Form ki saari ghaltiyan (server `errors` bheje to; warna khali). `message` mein pehli hoti hai.
  final List<String> errors;

  ApiException(this.message, this.status, {this.code = 'error', this.errors = const []});

  /// Token ghalat / expire / password badal gaya -> dobara login chahiye.
  bool get authExpired => status == 401 && code == 'auth';

  /// Account ki approval baqi hai.
  bool get pending => code == 'pending';

  /// Server ne bohat zyada requests par rok diya (429) - thori der ruk kar dobara.
  bool get rateLimited => status == 429 && code == 'rate_limited';

  @override
  String toString() => message;
}

/// Login ka natija: vendor + (agar approval baqi ho to) server ka message.
class LoginResult {
  final Vendor vendor;
  final String? message;
  const LoginResult(this.vendor, this.message);
}

/// Multipart request jo upload ke dauran bheje gaye bytes ka haal batata hai (progress bar ke liye).
class _ProgressMultipartRequest extends http.MultipartRequest {
  final void Function(int sent, int total)? onProgress;
  _ProgressMultipartRequest(super.method, super.url, {this.onProgress});

  @override
  http.ByteStream finalize() {
    final stream = super.finalize();
    final cb = onProgress;
    if (cb == null) return stream;
    final total = contentLength;
    var sent = 0;
    return http.ByteStream(stream.transform(StreamTransformer<List<int>, List<int>>.fromHandlers(
      handleData: (data, sink) {
        sent += data.length;
        cb(sent, total);
        sink.add(data);
      },
    )));
  }
}

class Api {
  static const String server = kDefaultServer;
  static String? token;

  /// Phase V17: internet / server se rabta nahi (aakhri request fail hui) - shell par 'offline' patti dikhti hai.
  /// Kisi bhi request ke kamyab hote hi khud band.
  static final ValueNotifier<bool> offline = ValueNotifier<bool>(false);

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    token = p.getString('vendor_token');
  }

  static const String _dashKey = 'vendor_dash_cache';
  static const String _salesKeyPrefix = 'vendor_sales_cache_';
  static const String _couponsKey = 'vendor_coupons_cache';
  static const String _offersKey = 'vendor_offers_cache';
  static const String _reviewsKey = 'vendor_reviews_cache';
  static const String _storeKey = 'vendor_store_cache';
  static const String _profileKey = 'vendor_profile_cache';

  static Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    if (token == null) {
      await p.remove('vendor_token');
    } else {
      await p.setString('vendor_token', token!);
    }
  }

  static Uri _u(String path) {
    final base = server.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path');
  }

  /// Server ke relative path (/media/...) ko poora link banao (image dikhane ke liye). Poora link ho to waise hi.
  static String absUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final base = server.trim().replaceAll(RegExp(r'/+$'), '');
    return '$base${path.startsWith('/') ? '' : '/'}$path';
  }

  /// Timeout ya net toot'ne par GET ek dafa khud dobara try hota hai (sust / VPN wale net par aksar dusri koshish chal jati hai).
  /// POST kabhi khud dobara nahi bheja jata (double action na ho).
  /// Cloudflare / gateway ke 52x aur 502-504: server tak raasta nahi bana (VPN ke baghair aksar 522).
  static bool _gateway(int s) => s == 502 || s == 503 || s == 504 || (s >= 520 && s <= 524);

  static Future<Map<String, dynamic>> _req(String method, String path,
      {Map<String, dynamic>? body}) async {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
    final attempts = method == 'GET' ? 3 : 1;
    var timedOut = false;
    for (var i = 0; i < attempts; i++) {
      try {
        http.Response r;
        if (method == 'GET') {
          r = await http.get(_u(path), headers: headers).timeout(const Duration(seconds: 25));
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

  /// Jab server ka jawab JSON na ho (message khali): asal wajah dhoondne ke liye jawab ka chhota hissa dikhao.
  static String _diag(http.Response r) {
    var t = '';
    try {
      t = utf8.decode(r.bodyBytes, allowMalformed: true);
    } catch (_) {}
    t = t.replaceAll(RegExp(r'<[^>]*>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.length > 100) t = t.substring(0, 100);
    final srv = r.headers['server'] ?? '-';
    final ct = (r.headers['content-type'] ?? '-').split(';').first;
    final ray = r.headers.containsKey('cf-ray') ? 'cf' : 'no-cf';
    return '[$srv | $ct | $ray] $t';
  }

  /// Server ka jawab JSON mein kholo; galti ho to ApiException.
  static Map<String, dynamic> _decode(http.Response r) {
    var data = <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(r.bodyBytes));
      if (decoded is Map) data = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (r.statusCode >= 400 || data['ok'] == false) {
      var msg = s(data['message'] ?? data['error']);
      if (msg.isEmpty && r.statusCode == 413) {
        msg = 'Photo server ke liye bohat bari hai. Chhoti photo chunein.';
      }
      throw ApiException(
        msg.isEmpty ? 'Kuch masla aa gaya (${r.statusCode}). Dobara koshish karein.\n${_diag(r)}' : msg,
        r.statusCode,
        code: s(data['code']).isEmpty ? 'error' : s(data['code']),
        errors: data['errors'] is List
            ? (data['errors'] as List).map((e) => s(e)).where((e) => e.isNotEmpty).toList()
            : const [],
      );
    }
    return data;
  }

  /// Photo ke saath POST (multipart). [onProgress] 0.0 - 1.0 (bheje gaye bytes). Net / time-out par 'network' error.
  static Future<Map<String, dynamic>> _multipart(String path,
      {required Map<String, dynamic> fields, required File file, void Function(double)? onProgress}) async {
    http.Response r;
    try {
      final req = _ProgressMultipartRequest('POST', _u(path), onProgress: (sent, total) {
        if (onProgress != null && total > 0) onProgress((sent / total).clamp(0.0, 1.0).toDouble());
      });
      req.headers['Accept'] = 'application/json';
      if (token != null) req.headers['Authorization'] = 'Bearer $token';
      fields.forEach((k, v) {
        if (v != null) req.fields[k] = v.toString();
      });
      req.files.add(await http.MultipartFile.fromPath('image', file.path, filename: 'photo.jpg'));
      final streamed = await req.send().timeout(const Duration(seconds: 120));
      r = await http.Response.fromStream(streamed).timeout(const Duration(seconds: 120));
    } catch (_) {
      throw ApiException('Internet ya server se rabta nahi ho raha. Photo upload nahi hui.', 0, code: 'network');
    }
    return _decode(r);
  }

  /// Kai files (logo / banner) ke saath POST (multipart). Fields sirf text; files: {field naam: File}.
  static Future<Map<String, dynamic>> _multipartFiles(String path,
      {required Map<String, dynamic> fields, required Map<String, File> files, void Function(double)? onProgress}) async {
    http.Response r;
    try {
      final req = _ProgressMultipartRequest('POST', _u(path), onProgress: (sent, total) {
        if (onProgress != null && total > 0) onProgress((sent / total).clamp(0.0, 1.0).toDouble());
      });
      req.headers['Accept'] = 'application/json';
      if (token != null) req.headers['Authorization'] = 'Bearer $token';
      fields.forEach((k, v) {
        if (v != null) req.fields[k] = v.toString();
      });
      for (final e in files.entries) {
        req.files.add(await http.MultipartFile.fromPath(e.key, e.value.path, filename: '${e.key}.jpg'));
      }
      final streamed = await req.send().timeout(const Duration(seconds: 120));
      r = await http.Response.fromStream(streamed).timeout(const Duration(seconds: 120));
    } catch (_) {
      throw ApiException('Internet ya server se rabta nahi ho raha. Photo upload nahi hui.', 0, code: 'network');
    }
    return _decode(r);
  }

  // ------------------------------------------------------------------
  // Phase V1 / V2 ki API (baqi endpoints aglay phases mein yahin judenge)
  // ------------------------------------------------------------------

  static Future<LoginResult> login(String phone, String password) async {
    token = null;
    await _clearDashCache();
    final d = await _req('POST', '/api/vendor/login/', body: {'phone': phone, 'password': password});
    token = d['token'] as String?;
    await _save();
    final msg = s(d['message']);
    return LoginResult(Vendor.fromJson(asMap(d['vendor'])), msg.isEmpty ? null : msg);
  }

  static Future<void> logout({String? pushToken}) async {
    try {
      await _req('POST', '/api/vendor/logout/',
          body: {if (pushToken != null) 'push_token': pushToken});
    } catch (_) {}
    await clearToken();
  }

  /// Sirf phone se token hatao (server ko bataye baghair) - session khatam hone par.
  static Future<void> clearToken() async {
    token = null;
    await _save();
    await _clearDashCache();
  }

  /// Apna profile / approval status. Approval baqi ho to bhi chalti hai.
  static Future<LoginResult> me() async {
    final d = await _req('GET', '/api/vendor/me/');
    final msg = s(d['message']);
    return LoginResult(Vendor.fromJson(asMap(d['vendor'])), msg.isEmpty ? null : msg);
  }

  // ------------------------------------------------------------------
  // Phase V4: Dashboard
  // ------------------------------------------------------------------

  /// Ek nazar mein poora business. Kamyab jawab phone mein bhi save hota hai (net na ho to purana data dikhane ke liye).
  static Future<DashboardData> dashboard() async {
    final d = await _req('GET', '/api/vendor/dashboard/');
    final data = DashboardData.fromJson(d);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_dashKey, jsonEncode(d));
    } catch (_) {}
    return data;
  }

  /// Phone mein save kiya hua aakhri dashboard (na ho ya kharab ho to null).
  static Future<DashboardData?> cachedDashboard() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_dashKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? DashboardData.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _clearDashCache() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_dashKey);
      await p.remove(_couponsKey); // Phase V13: coupons ki purani list bhi
      await p.remove(_offersKey); // Phase V13-B: offers ki purani list bhi
      await p.remove(_reviewsKey); // Phase V14: reviews ki purani list bhi
      await p.remove(_storeKey); // Phase V15: store settings ki purani copy bhi
      await p.remove(_profileKey); // Phase V16: profile ki purani copy bhi
      for (final k in kSalesPeriods) {
        await p.remove('$_salesKeyPrefix$k'); // Phase V11: sales ka purana data bhi (doosra vendor login kare to)
      }
    } catch (_) {}
  }

  /// Store Open / Closed switch.
  static Future<StoreSwitchResult> setStoreOpen(bool open) async {
    final d = await _req('POST', '/api/vendor/store/open/', body: {'open': open});
    return StoreSwitchResult(
      StoreInfo.fromJson(asMap(d['store'])),
      d['vendor'] is Map ? Vendor.fromJson(asMap(d['vendor'])) : null,
      s(d['message']),
    );
  }

  // ------------------------------------------------------------------
  // Phase V5: Orders
  // ------------------------------------------------------------------

  /// Orders ka ek page. tab: new | active | done, q: order no / customer naam / phone.
  // ---------------- parchi order
  static Future<Map<String, dynamic>> parchiList() => _req('GET', '/api/vendor/parchi/');
  static Future<void> parchiQuote(int id, List<Map<String, String>> items, String note) async =>
      _req('POST', '/api/vendor/parchi/$id/quote/', body: {'items': items, 'note': note});
  static Future<void> parchiReject(int id, String reason) async =>
      _req('POST', '/api/vendor/parchi/$id/reject/', body: {'reason': reason});

  static Future<OrdersPage> orders(String tab, {int page = 1, String q = ''}) async {
    final params = <String, String>{'tab': tab, 'page': '$page'};
    final query = q.trim();
    if (query.isNotEmpty) params['q'] = query;
    final qs = Uri(queryParameters: params).query;
    final d = await _req('GET', '/api/vendor/orders/?$qs');
    return OrdersPage.fromJson(d);
  }

  /// accept | reject | ready | delivered. accept par [prepMinutes], reject par [reasonCode] + [reasonNote].
  static Future<OrderActionResult> orderAction(
    int id,
    String action, {
    int? prepMinutes,
    String? reasonCode,
    String? reasonNote,
    String? pin,
  }) async {
    final body = <String, dynamic>{
      if (pin != null) 'pin': pin,
      if (prepMinutes != null) 'prep_minutes': prepMinutes,
      if (reasonCode != null) 'reason_code': reasonCode,
      if (reasonNote != null && reasonNote.trim().isNotEmpty) 'reason_note': reasonNote.trim(),
    };
    final d = await _req('POST', '/api/vendor/orders/$id/$action/', body: body);
    return OrderActionResult.fromJson(d);
  }

  /// Halka poll: naye orders ki ginti + sab se naya order id.
  static Future<OrdersPoll> ordersPoll() async {
    final d = await _req('GET', '/api/vendor/orders/poll/');
    return OrdersPoll.fromJson(d);
  }

  // ------------------------------------------------------------------
  // Phase V6: Order detail + live track + rider dena
  // ------------------------------------------------------------------

  /// Order ka poora detail (items, customer, steps, rider, commission).
  static Future<OrderDetail> orderDetail(int id) async {
    final d = await _req('GET', '/api/vendor/orders/$id/');
    return OrderDetail.fromJson(asMap(d['order']));
  }

  /// Rider ki taza location. `active == false` ho to map nahi dikhana.
  static Future<TrackData> orderTrack(int id) async {
    final d = await _req('GET', '/api/vendor/orders/$id/track/');
    return TrackData.fromJson(d);
  }

  /// Dene layak riders (online pehle).
  static Future<RiderList> riders(int orderId) async {
    final d = await _req('GET', '/api/vendor/orders/$orderId/assign-rider/');
    return RiderList.fromJson(d);
  }

  /// Rider dena. Kamyab ho to (message, taza detail).
  static Future<({String message, OrderDetail detail})> assignRider(int orderId, int riderId) async {
    final d = await _req('POST', '/api/vendor/orders/$orderId/assign-rider/', body: {'rider_id': riderId});
    return (message: s(d['message']), detail: OrderDetail.fromJson(asMap(d['order'])));
  }

  // ------------------------------------------------------------------
  // Phase V8: Products
  // ------------------------------------------------------------------

  /// Products ka ek page. [filter]: all | approved | pending | rejected | low | out, [q]: naam / barcode.
  static Future<ProductsPage> products(String filter, {int page = 1, String q = ''}) async {
    final params = <String, String>{'page': '$page'};
    if (filter == 'approved' || filter == 'pending' || filter == 'rejected') params['status'] = filter;
    if (filter == 'low' || filter == 'out') params['stock'] = filter;
    final query = q.trim();
    if (query.isNotEmpty) params['q'] = query;
    final qs = Uri(queryParameters: params).query;
    final d = await _req('GET', '/api/vendor/products/?$qs');
    return ProductsPage.fromJson(d);
  }

  /// Product shop par dikhao / chhupao. [active] bheja ho to wahi set hota hai (double tap se ulta nahi hota).
  static Future<ProductChange> toggleProduct(int id, {bool? active}) async {
    final d = await _req('POST', '/api/vendor/products/$id/toggle/',
        body: {if (active != null) 'active': active});
    return ProductChange.fromJson(d);
  }

  /// Rate / discount / naya stock (web quick-update jaisi validation). Sirf wohi cheez bhejein jo badalni ho.
  static Future<ProductChange> quickUpdateProduct(int id,
      {double? price, double? discount, double? addStock}) async {
    final d = await _req('POST', '/api/vendor/products/quick-update/', body: {
      'items': [
        {
          'id': id,
          if (price != null) 'price': price,
          if (discount != null) 'discount': discount,
          if (addStock != null && addStock > 0) 'add': addStock,
        }
      ],
    });
    final results = listOfMaps(d['results']);
    final first = results.isEmpty ? <String, dynamic>{} : results.first;
    return ProductChange(
      s(d['message']),
      first['product'] is Map ? VendorProduct.fromJson(asMap(first['product'])) : null,
      countsFrom(d['counts']),
    );
  }

  // ------------------------------------------------------------------
  // Phase V11: Sales, cash & profit
  // ------------------------------------------------------------------

  static String _q(Map<String, String> params) => Uri(queryParameters: params).query;

  /// Sales summary. Kamyab jawab (custom ke ilawa) phone mein save hota hai - net na ho to purana data dikhane ke liye.
  static Future<SalesData> sales(SalesRange r) async {
    final d = await _req('GET', '/api/vendor/sales/?${_q(r.params)}');
    final data = SalesData.fromJson(d);
    if (!r.isCustom) {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString('$_salesKeyPrefix${r.period}', jsonEncode(d));
      } catch (_) {}
    }
    return data;
  }

  /// Phone mein save kiya hua aakhri sales data (na ho / kharab ho / custom ho to null).
  static Future<SalesData?> cachedSales(SalesRange r) async {
    if (r.isCustom) return null;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('$_salesKeyPrefix${r.period}');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? SalesData.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  /// Din wise kamayi (sirf mukammal orders).
  static Future<StatementData> salesStatement(SalesRange r) async {
    final d = await _req('GET', '/api/vendor/sales/statement/?${_q(r.params)}');
    return StatementData.fromJson(d);
  }

  /// Sales ke number par tap: us hisaab ke orders. [group]: sales | all | done | open | cancelled,
  /// [day]: YYYY-MM-DD, [payment]: cod | online.
  static Future<OrdersPage> salesOrders(SalesRange r,
      {String group = 'sales', String? day, String? payment, int page = 1}) async {
    final params = <String, String>{
      ...r.params,
      'group': group,
      'page': '$page',
      if (day != null && day.isNotEmpty) 'day': day,
      if (payment != null && payment.isNotEmpty) 'payment': payment,
    };
    final d = await _req('GET', '/api/vendor/sales/orders/?${_q(params)}');
    return OrdersPage.fromJson(d);
  }

  /// Sales report file (CSV / PDF) - share sheet ke liye.
  static Future<ExportFile> salesExport(SalesRange r, {String format = 'csv'}) async {
    final fmt = format == 'pdf' ? 'pdf' : 'csv';
    final headers = <String, String>{
      'Accept': '*/*',
      if (token != null) 'Authorization': 'Bearer $token',
    };
    http.Response resp;
    try {
      resp = await http
          .get(_u('/api/vendor/sales/export/?${_q({...r.params, 'format': fmt})}'), headers: headers)
          .timeout(const Duration(seconds: 60));
    } catch (_) {
      throw ApiException('Internet ya server se rabta nahi ho raha', 0, code: 'network');
    }
    if (resp.statusCode >= 400) {
      _decode(resp); // ApiException phenkta hai
      throw ApiException('Report nahi ban saki (${resp.statusCode}). Dobara koshish karein.', resp.statusCode);
    }
    var name = 'sales.$fmt';
    final cd = resp.headers['content-disposition'] ?? '';
    final m = RegExp(r'filename="?([^";]+)"?').firstMatch(cd);
    if (m != null && m.group(1)!.trim().isNotEmpty) name = m.group(1)!.trim();
    return ExportFile(resp.bodyBytes, name, fmt == 'pdf' ? 'application/pdf' : 'text/csv');
  }

  // ------------------------------------------------------------------
  // Phase V12: Rider cash handover
  // ------------------------------------------------------------------

  /// Pending (sirf page 1 par) + history + jod. Sirf is vendor ke handovers.
  static Future<CashPage> riderCash({int page = 1}) async {
    final d = await _req('GET', '/api/vendor/rider-cash/?page=$page');
    return CashPage.fromJson(d);
  }

  /// [action]: confirm | reject. [amount]: jo raqam vendor ne screen par dekhi (badal gayi ho to server rok deta hai).
  /// Reject par [reason] zaroori.
  static Future<CashActionResult> riderCashAction(int id, String action, {double? amount, String? reason}) async {
    final d = await _req('POST', '/api/vendor/rider-cash/$id/$action/', body: {
      if (amount != null) 'amount': amount,
      if (reason != null) 'reason': reason,
    });
    return CashActionResult.fromJson(d);
  }

  // ------------------------------------------------------------------
  // Phase V10: Stock & inventory
  // ------------------------------------------------------------------

  /// Stock ki list. [filter]: need (kam + khatam) | low | out | all, [q]: naam / barcode.
  static Future<StockPage> stock(String filter, {int page = 1, String q = ''}) async {
    final params = <String, String>{'filter': filter, 'page': '$page'};
    final query = q.trim();
    if (query.isNotEmpty) params['q'] = query;
    final d = await _req('GET', '/api/vendor/stock/?${Uri(queryParameters: params).query}');
    return StockPage.fromJson(d);
  }

  /// Stock add / minus. [items]: {id, mode: add|minus, qty, reason, note?}. [requestKey] wahi dobara bhejein to
  /// (net toot kar retry par) stock do dafa nahi badalta.
  static Future<StockAdjustResult> adjustStock(List<Map<String, dynamic>> items, {String? requestKey}) async {
    final d = await _req('POST', '/api/vendor/stock/adjust/', body: {
      'items': items,
      if (requestKey != null) 'request_key': requestKey,
    });
    return StockAdjustResult.fromJson(d);
  }

  /// Kam stock ki hadd (is se kam ya barabar = kam, push alert bhi isi par).
  static Future<StockItem> setStockThreshold(int id, double threshold) async {
    final d = await _req('POST', '/api/vendor/stock/threshold/', body: {'id': id, 'threshold': threshold});
    return StockItem.fromJson(asMap(d['product']));
  }

  /// Stock ki tabdeeliyon ka record. [productId] na ho to poore store ka.
  static Future<StockHistoryPage> stockHistory({int? productId, int page = 1}) async {
    final params = <String, String>{'page': '$page', if (productId != null) 'product': '$productId'};
    final d = await _req('GET', '/api/vendor/stock/history/?${Uri(queryParameters: params).query}');
    return StockHistoryPage.fromJson(d);
  }

  // ------------------------------------------------------------------
  // Phase V9-A: product add / edit
  // ------------------------------------------------------------------

  /// Form ke dropdown (category / brand / unit), hadood, commission %. [productId] dein to edit ki maujooda values bhi.
  static Future<ProductFormData> productFormData({int? productId}) async {
    final d = await _req('GET', '/api/vendor/products/form-data/${productId == null ? '' : '?product=$productId'}');
    return ProductFormData.fromJson(d);
  }

  /// Naya product ([id] null) ya purana edit. [requestKey] dono mein bhejein: double tap / retry par server dobara
  /// product nahi banata / stock dobara jama nahi karta. Edit mein `stock` = naya stock jo jama karna hai.
  ///
  /// Phase V9-B: [photo] dein (compressed JPEG) to multipart mein `image` ke saath jata hai aur [onProgress]
  /// (0.0 - 1.0) upload ka haal batata hai. Photo na ho to purana JSON tareeqa.
  static Future<ProductSaveResult> saveProduct({
    int? id,
    required Map<String, dynamic> fields,
    String? requestKey,
    File? photo,
    void Function(double)? onProgress,
  }) async {
    final body = <String, dynamic>{...fields, if (requestKey != null) 'request_key': requestKey};
    final path = id == null ? '/api/vendor/products/' : '/api/vendor/products/$id/';
    final d = photo == null
        ? await _req('POST', path, body: body)
        : await _multipart(path, fields: body, file: photo, onProgress: onProgress);
    return ProductSaveResult.fromJson(d);
  }

  /// "+" button: naya category / brand / unit ([kind]: category | brand | unit). Wohi naam ho to wohi wapas.
  static Future<NamedItem> createMaster(String kind, String name) async {
    final d = await _req('POST', '/api/vendor/masters/$kind/', body: {'name': name});
    return NamedItem(toI(d['id']), s(d['name']));
  }

  // ------------------------------------------------------------------
  // Phase V13: coupons
  // ------------------------------------------------------------------

  /// Mere saare coupons (+ ginti). Kamyab list phone mein bhi save hoti hai (net na ho to purani dikhane ke liye).
  static Future<CouponsPage> coupons() async {
    final d = await _req('GET', '/api/vendor/coupons/');
    final page = CouponsPage.fromJson(d);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_couponsKey, jsonEncode(d));
    } catch (_) {}
    return page;
  }

  /// Phone mein save ki hui aakhri coupons list (na ho ya kharab ho to null).
  static Future<CouponsPage?> cachedCoupons() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_couponsKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? CouponsPage.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _cacheCouponsFrom(Map<String, dynamic> d) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_couponsKey, jsonEncode({'summary': d['summary'], 'coupons': d['coupons']}));
    } catch (_) {}
  }

  /// Naya coupon ([id] null) ya purana edit. [requestKey]: double tap / retry par dobara coupon na bane.
  static Future<CouponActionResult> saveCoupon({
    int? id,
    required Map<String, dynamic> fields,
    String? requestKey,
  }) async {
    final body = <String, dynamic>{...fields, if (id == null && requestKey != null) 'request_key': requestKey};
    final d = await _req('POST', id == null ? '/api/vendor/coupons/' : '/api/vendor/coupons/$id/', body: body);
    await _cacheCouponsFrom(d);
    return CouponActionResult.fromJson(d);
  }

  /// Chalu / band (seedha value bhejte hain, retry par ulta nahi hota).
  static Future<CouponActionResult> setCouponActive(int id, bool active) async {
    final d = await _req('POST', '/api/vendor/coupons/$id/toggle/', body: {'active': active});
    await _cacheCouponsFrom(d);
    return CouponActionResult.fromJson(d);
  }

  /// Delete. Istemal ho chuka coupon delete nahi hota, sirf band hota hai (`deleted == false`).
  static Future<CouponActionResult> deleteCoupon(int id) async {
    final d = await _req('POST', '/api/vendor/coupons/$id/delete/');
    await _cacheCouponsFrom(d);
    return CouponActionResult.fromJson(d);
  }

  // ------------------------------------------------------------------
  // Phase V13-B: offers
  // ------------------------------------------------------------------

  /// Mere saare offers (+ ginti). Kamyab list phone mein bhi save hoti hai (net na ho to purani dikhane ke liye).
  static Future<OffersPage> offers() async {
    final d = await _req('GET', '/api/vendor/offers/');
    final page = OffersPage.fromJson(d);
    await _cacheOffersFrom(d);
    return page;
  }

  /// Phone mein save ki hui aakhri offers list (na ho ya kharab ho to null).
  static Future<OffersPage?> cachedOffers() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_offersKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? OffersPage.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _cacheOffersFrom(Map<String, dynamic> d) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_offersKey, jsonEncode({'summary': d['summary'], 'offers': d['offers'], 'limits': d['limits']}));
    } catch (_) {}
  }

  /// Offer ke liye products (sirf approved + chalu); [q] naam / barcode.
  static Future<List<OfferPick>> offerProducts({String q = ''}) async {
    final d = await _req('GET', '/api/vendor/offers/products/${q.trim().isEmpty ? '' : '?q=${Uri.encodeQueryComponent(q.trim())}'}');
    return listOfMaps(d['products']).map(OfferPick.fromJson).toList();
  }

  /// Naya offer ([id] null) ya purana edit. [requestKey]: double tap / retry par dobara offer na bane.
  static Future<OfferActionResult> saveOffer({
    int? id,
    required Map<String, dynamic> fields,
    String? requestKey,
  }) async {
    final body = <String, dynamic>{...fields, if (id == null && requestKey != null) 'request_key': requestKey};
    final d = await _req('POST', id == null ? '/api/vendor/offers/' : '/api/vendor/offers/$id/', body: body);
    await _cacheOffersFrom(d);
    return OfferActionResult.fromJson(d);
  }

  /// Chalu / band (seedha value bhejte hain, retry par ulta nahi hota).
  static Future<OfferActionResult> setOfferActive(int id, bool active) async {
    final d = await _req('POST', '/api/vendor/offers/$id/toggle/', body: {'active': active});
    await _cacheOffersFrom(d);
    return OfferActionResult.fromJson(d);
  }

  static Future<OfferActionResult> deleteOffer(int id) async {
    final d = await _req('POST', '/api/vendor/offers/$id/delete/');
    await _cacheOffersFrom(d);
    return OfferActionResult.fromJson(d);
  }

  // ------------------------------------------------------------------
  // Phase V14: reviews & ratings
  // ------------------------------------------------------------------

  /// Reviews ka ek page. [filter]: all | unanswered | replied. [stars]: 0 = sab, 1-5 = sirf itne star.
  /// Sirf "sab, page 1" kamyab ho to phone mein bhi save hota hai (net na ho to purani list dikhane ke liye).
  static Future<ReviewsPage> reviews({String filter = 'all', int stars = 0, int page = 1}) async {
    final q = <String>['filter=$filter', if (stars > 0) 'stars=$stars', 'page=$page'].join('&');
    final d = await _req('GET', '/api/vendor/reviews/?$q');
    final out = ReviewsPage.fromJson(d);
    if (filter == 'all' && stars == 0 && page == 1) {
      try {
        final p = await SharedPreferences.getInstance();
        await p.setString(_reviewsKey, jsonEncode(d));
      } catch (_) {}
    }
    return out;
  }

  /// Phone mein save kiya hua aakhri (sab, page 1) reviews page (na ho ya kharab ho to null).
  static Future<ReviewsPage?> cachedReviews() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_reviewsKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? ReviewsPage.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  /// Jawab dein / badlein. [reply] khali = jawab hata dein. Zyada se zyada 300 akshar (server rokta hai).
  static Future<ReviewReplyResult> replyReview(int id, String reply) async {
    final d = await _req('POST', '/api/vendor/reviews/$id/reply/', body: {'reply': reply});
    return ReviewReplyResult.fromJson(d);
  }

  /// Push notification token (FCM) server par register karo (app side Phase V7 mein use hoga).
  /// Usage time ping (UsageTracker har 30 sec, sirf jab app screen par ho). Khamosh: dobara try nahi,
  /// offline banner / logout par asar nahi, koi error nahi phenkta.
  static Future<void> usagePing() async {
    final t = token;
    if (t == null) return;
    try {
      await http
          .post(_u('/api/vendor/usage/ping/'),
              headers: {'Content-Type': 'application/json', 'Accept': 'application/json', 'Authorization': 'Bearer $t'},
              body: jsonEncode({'app_version': kAppVersion}))
          .timeout(const Duration(seconds: 15));
    } catch (_) {}
  }

  static Future<void> registerPushToken(String pushToken) async {
    await _req('POST', '/api/vendor/push-token/', body: {'token': pushToken, 'platform': 'android'});
  }

  // ------------------------------------------------------------------
  // Phase V15: Store settings (basic / timing / delivery / branding) + location verify
  // ------------------------------------------------------------------

  /// Poori store settings. Kamyab jawab phone mein bhi save hota hai (net na ho to purani settings dikhane ke liye).
  static Future<StorePage> storeSettings() async {
    final d = await _req('GET', '/api/vendor/store/');
    final page = StorePage.fromJson(d);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_storeKey, jsonEncode(d));
    } catch (_) {}
    return page;
  }

  static Future<StorePage?> cachedStoreSettings() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_storeKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? StorePage.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  /// Ek section save: [section] = basic | timing | delivery. Server ghalti par ApiException (errors ki list ke saath).
  static Future<StoreSaveResult> saveStoreSection(String section, Map<String, dynamic> fields) async {
    final d = await _req('POST', '/api/vendor/store/', body: {...fields, 'section': section});
    return _storeSaved(d);
  }

  /// Logo / banner: nayi file dein ya [removeLogo] / [removeCover] se hatayein.
  static Future<StoreSaveResult> saveStoreBranding({
    File? logo,
    File? cover,
    bool removeLogo = false,
    bool removeCover = false,
    void Function(double)? onProgress,
  }) async {
    final d = await _multipartFiles(
      '/api/vendor/store/',
      fields: {
        'section': 'branding',
        if (removeLogo) 'remove_logo': '1',
        if (removeCover) 'remove_cover': '1',
      },
      files: {if (logo != null) 'logo': logo, if (cover != null) 'cover_image': cover},
      onProgress: onProgress,
    );
    return _storeSaved(d);
  }

  /// Store ki location verify (blue tick). Vendor ka ittefaq (consent) zaroori.
  static Future<StoreSaveResult> verifyStoreLocation(double lat, double lng, double? accuracy) async {
    final d = await _req('POST', '/api/vendor/store/location/',
        body: {'lat': lat, 'lng': lng, if (accuracy != null) 'accuracy': accuracy, 'consent': true});
    return _storeSaved(d);
  }

  static Future<StoreSaveResult> _storeSaved(Map<String, dynamic> d) async {
    // taza settings phone mein bhi rakh lo (purani cache na dikhe)
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_storeKey);
      if (raw != null && raw.isNotEmpty) {
        final old = jsonDecode(raw);
        if (old is Map) {
          final merged = Map<String, dynamic>.from(old);
          merged['settings'] = d['settings'];
          merged['store'] = d['store'];
          await p.setString(_storeKey, jsonEncode(merged));
        }
      }
    } catch (_) {}
    return StoreSaveResult.fromJson(d);
  }

  // ------------------------------------------------------------------
  // Phase V16: Profile, password, account delete, madad
  // ------------------------------------------------------------------

  /// Profile + madad (support / privacy links). Kamyab jawab phone mein bhi save hota hai (net na ho to purana dikhane ke liye).
  static Future<ProfilePage> profile() async {
    final d = await _req('GET', '/api/vendor/profile/');
    final page = ProfilePage.fromJson(d);
    await _cacheProfile(d);
    return page;
  }

  static Future<ProfilePage?> cachedProfile() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_profileKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? ProfilePage.fromJson(Map<String, dynamic>.from(decoded)) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _cacheProfile(Map<String, dynamic> d) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_profileKey, jsonEncode(d));
    } catch (_) {}
  }

  /// Sirf jo fields dein wohi badlengi: owner_name, email, city, address. Ghalti par ApiException (errors ki list ke saath).
  static Future<({ProfilePage page, Vendor vendor})> saveProfile(Map<String, dynamic> fields) async {
    final d = await _req('POST', '/api/vendor/profile/', body: fields);
    await _cacheProfile(d);
    return (page: ProfilePage.fromJson(d), vendor: Vendor.fromJson(asMap(d['vendor'])));
  }

  /// Password badlein. Server naya token deta hai (is phone ke liye) - yahin save ho jata hai; doosre phone ke token band ho jate hain.
  /// [pushToken] is phone ka FCM token: wohi server par rehta hai, doosre phones ke hat jate hain.
  static Future<String> changePassword(String oldPassword, String newPassword, {String? pushToken}) async {
    final d = await _req('POST', '/api/vendor/password/', body: {
      'old_password': oldPassword,
      'new_password': newPassword,
      if (pushToken != null && pushToken.isNotEmpty) 'push_token': pushToken,
    });
    final t = s(d['token']);
    if (t.isNotEmpty) {
      token = t;
      await _save();
    }
    return s(d['message']);
  }

  /// Account hamesha ke liye delete (password + tasdeeq ke saath). Kamyab hone par server login band kar deta hai;
  /// token hatana aur login screen par jana [AppState.accountDeleted] ka kaam hai.
  static Future<String> deleteAccount(String password) async {
    final d = await _req('POST', '/api/vendor/account/delete/', body: {'password': password, 'confirm': true});
    return s(d['message']);
  }
}
