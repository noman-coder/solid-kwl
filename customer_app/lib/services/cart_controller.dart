import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/cart.dart';
import '../utils.dart';
import 'api.dart';

/// One line of the guest's local cart (saved on the phone). Nothing is sent to the server until login + merge.
class GuestLine {
  final int productId;
  final int qty;
  final int storeId;
  final String storeName;

  const GuestLine({required this.productId, required this.qty, required this.storeId, required this.storeName});

  GuestLine withQty(int q) => GuestLine(productId: productId, qty: q, storeId: storeId, storeName: storeName);

  Map<String, dynamic> toJson() => {'id': productId, 'q': qty, 's': storeId, 'sn': storeName};

  static GuestLine? fromJson(dynamic j) {
    if (j is! Map) return null;
    final id = toI(j['id']);
    final q = toI(j['q']);
    if (id <= 0 || q <= 0) return null;
    return GuestLine(productId: id, qty: q, storeId: toI(j['s']), storeName: s(j['sn']));
  }
}

/// Result of `CartController.add`.
class CartAddOutcome {
  final bool ok;
  final String message;

  /// Items from another store: ask the customer (clear the old cart?).
  final bool conflict;
  final String currentStore;
  final String newStore;

  const CartAddOutcome({
    required this.ok,
    this.message = '',
    this.conflict = false,
    this.currentStore = '',
    this.newStore = '',
  });
}

/// Full cart state: the logged-in customer's server cart or the guest's local cart (both look the same).
/// - Logged in: every action goes to the server API (the server checks price / stock).
/// - Guest: stored on the phone (shared_preferences); prices come from the server `cart/preview/` for display.
/// - On login, the guest cart is merged into the server cart via `cart/merge/`.
class CartController extends ChangeNotifier {
  static const String _kGuest = 'guest_cart_v1';
  static const int _maxQty = 1000;

  CartData? data;
  bool loading = false;

  /// The last refresh failed (internet / server) - the data may be old.
  ApiException? error;

  /// IDs of products currently being updated (the stepper stays disabled).
  final Set<int> busy = <int>{};

  List<GuestLine> _guest = <GuestLine>[];
  int _count = 0;
  int _seq = 0;
  bool _disposed = false;

  /// Count for the tab badge.
  int get count => _count;

  bool get _loggedIn => Api.token != null;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  int get _guestCount => _guest.fold<int>(0, (a, l) => a + l.qty);

  // ------------------------------------------------------------------ start / login / logout

  /// When the app opens: the guest cart from the phone, or from the server if logged in.
  Future<void> init() async {
    await _loadGuest();
    _count = _loggedIn ? _count : _guestCount;
    _notify();
    unawaited(refresh(silent: true));
  }

  /// Logout / session ended: clear the cart (the guest cart too - it was already merged at login).
  Future<void> reset() async {
    _seq++;
    data = null;
    error = null;
    busy.clear();
    _guest = <GuestLine>[];
    _count = 0;
    await _saveGuest();
    _notify();
  }

  /// After login: merge the guest cart into the server cart if there is one. Returns a message (if any).
  Future<String> onLogin() async {
    var message = '';
    if (_guest.isNotEmpty) {
      try {
        final r = await Api.cartMerge(_guest.map((l) => {'product_id': l.productId, 'quantity': l.qty}).toList());
        _guest = <GuestLine>[];
        await _saveGuest();
        _seq++;                                   // so that the old response of a refresh started before the merge is ignored
        data = r.cart;
        _count = r.cart.count;
        error = null;
        if (r.skipped > 0) {
          message = 'Some items could not be added to the cart (out of stock or from another store).';
        } else if (r.merged > 0) {
          message = 'Your cart has been saved.';
        }
        _notify();
        return message;
      } on ApiException {
        // merge failed: keep the guest cart on the phone and show the server cart
      } catch (_) {}
    }
    await refresh(silent: true);
    return message;
  }

  // ------------------------------------------------------------------ refresh

  /// Refresh the cart. `silent`: do not show the skeleton (data already exists / runs in the background).
  Future<void> refresh({bool silent = false}) async {
    final my = ++_seq;
    if (!silent || data == null) {
      loading = data == null;
      _notify();
    }
    try {
      CartResult r;
      if (_loggedIn) {
        r = await Api.cart();
      } else if (_guest.isEmpty) {
        if (my != _seq) return;
        data = CartData.empty;
        _count = 0;
        error = null;
        loading = false;
        _notify();
        return;
      } else {
        r = await Api.cartPreview(_guest.map((l) => {'product_id': l.productId, 'quantity': l.qty}).toList());
      }
      if (my != _seq) return;
      data = r.cart;
      _count = r.cart.count;
      error = null;
    } on ApiException catch (e) {
      if (my != _seq) return;
      error = e;
    } catch (_) {
      if (my != _seq) return;
      error = ApiException('Could not load the cart. Please try again.', 0, code: 'network');
    }
    loading = false;
    _notify();
  }

  // ------------------------------------------------------------------ add

  /// Add to cart. `maxQty` (>0) is the stock limit for guests (for logged-in customers the server checks it).
  Future<CartAddOutcome> add({
    required int productId,
    required int storeId,
    required String storeName,
    int qty = 1,
    int maxQty = 0,
    bool replace = false,
  }) async {
    if (qty < 1) return const CartAddOutcome(ok: false, message: 'Quantity must be at least 1.');
    if (_loggedIn) {
      try {
        final r = await Api.cartAdd(productId, qty, replace: replace);
        _seq++;
        data = r.cart;
        _count = r.cart.count;
        error = null;
        _notify();
        return CartAddOutcome(ok: true, message: r.message.isNotEmpty ? r.message : 'Added to cart.');
      } on ApiException catch (e) {
        if (e.code == 'cart_conflict') {
          return CartAddOutcome(
            ok: false,
            conflict: true,
            message: e.message,
            currentStore: s(e.data['current_store']),
            newStore: s(e.data['new_store']),
          );
        }
        return CartAddOutcome(ok: false, message: e.message);
      } catch (_) {
        return const CartAddOutcome(ok: false, message: 'Could not add to cart. Please try again.');
      }
    }
    return _addGuest(productId, storeId, storeName, qty, maxQty, replace);
  }

  Future<CartAddOutcome> _addGuest(
      int productId, int storeId, String storeName, int qty, int maxQty, bool replace) async {
    var lines = List<GuestLine>.from(_guest);
    if (lines.isNotEmpty && lines.first.storeId != storeId) {
      if (!replace) {
        return CartAddOutcome(
          ok: false,
          conflict: true,
          message: 'Your cart has items from "${lines.first.storeName}". Clear the old cart?',
          currentStore: lines.first.storeName,
          newStore: storeName,
        );
      }
      lines = <GuestLine>[];
    }
    final idx = lines.indexWhere((l) => l.productId == productId);
    final have = idx >= 0 ? lines[idx].qty : 0;
    final want = have + qty;
    if (want > _maxQty) {
      return const CartAddOutcome(ok: false, message: 'You cannot order that many at once.');
    }
    if (maxQty > 0 && want > maxQty) {
      return CartAddOutcome(ok: false, message: 'Only $maxQty units are available.');
    }
    if (idx >= 0) {
      lines[idx] = lines[idx].withQty(want);
    } else {
      if (lines.length >= 100) {
        return const CartAddOutcome(ok: false, message: 'The cart cannot hold more different items than this.');
      }
      lines.add(GuestLine(productId: productId, qty: want, storeId: storeId, storeName: storeName));
    }
    _guest = lines;
    _count = _guestCount;
    await _saveGuest();
    _notify();
    unawaited(refresh(silent: true));
    return const CartAddOutcome(ok: true, message: 'Added to cart.');
  }

  // ------------------------------------------------------------------ quantity / remove / clear / ack

  /// Change the quantity. Result: null = OK, otherwise a message (out of stock, internet...).
  Future<String?> setQty(int productId, int qty) async {
    if (qty <= 0) return remove(productId);
    if (busy.contains(productId)) return null;
    busy.add(productId);
    _notify();
    try {
      if (_loggedIn) {
        final r = await Api.cartUpdate(productId, qty);
        _seq++;
        data = r.cart;
        _count = r.cart.count;
        error = null;
      } else {
        final i = _guest.indexWhere((l) => l.productId == productId);
        if (i >= 0) {
          _guest[i] = _guest[i].withQty(qty > _maxQty ? _maxQty : qty);
          await _saveGuest();
        }
        _count = _guestCount;
        await refresh(silent: true);
      }
      return null;
    } on ApiException catch (e) {
      if (e.code == 'stock' || e.code == 'unavailable' || e.code == 'not_in_cart') {
        unawaited(refresh(silent: true));
      }
      return e.message;
    } catch (_) {
      return 'Could not change the quantity. Please try again.';
    } finally {
      busy.remove(productId);
      _notify();
    }
  }

  /// Remove an item (it disappears from the screen immediately, the server follows). Result: null = OK, otherwise a message.
  Future<String?> remove(int productId) async {
    final before = data;
    if (data != null) {
      data = data!.withoutProduct(productId);
      _count = data!.count;
    }
    _notify();
    try {
      if (_loggedIn) {
        final r = await Api.cartRemove(productId);
        _seq++;
        data = r.cart;
        _count = r.cart.count;
        error = null;
      } else {
        _guest = _guest.where((l) => l.productId != productId).toList();
        await _saveGuest();
        _count = _guestCount;
        await refresh(silent: true);
      }
      _notify();
      return null;
    } on ApiException catch (e) {
      data = before;
      _count = before?.count ?? _count;
      _notify();
      return e.message;
    } catch (_) {
      data = before;
      _count = before?.count ?? _count;
      _notify();
      return 'Could not remove the item. Please try again.';
    }
  }

  /// Clear the whole cart.
  Future<String?> clear() async {
    try {
      if (_loggedIn) {
        final r = await Api.cartClear();
        _seq++;
        data = r.cart;
        _count = r.cart.count;
      } else {
        _guest = <GuestLine>[];
        await _saveGuest();
        data = CartData.empty;
        _count = 0;
      }
      error = null;
      _notify();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (_) {
      return 'Could not clear the cart. Please try again.';
    }
  }

  /// The 'Price changed' alert has been seen (logged-in customers; guests get no server alert).
  Future<void> acknowledgePrices() async {
    if (!_loggedIn) return;
    try {
      final r = await Api.cartAck();
      _seq++;
      data = r.cart;
      _count = r.cart.count;
      _notify();
    } catch (_) {
      // the alert will show again - no harm done
    }
  }

  // ------------------------------------------------------------------ guest cart on the phone

  Future<void> _loadGuest() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kGuest);
      if (raw == null || raw.isEmpty) {
        _guest = <GuestLine>[];
        return;
      }
      final j = jsonDecode(raw);
      _guest = j is List ? j.map(GuestLine.fromJson).whereType<GuestLine>().toList() : <GuestLine>[];
    } catch (_) {
      _guest = <GuestLine>[];
    }
  }

  Future<void> _saveGuest() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_guest.isEmpty) {
        await p.remove(_kGuest);
      } else {
        await p.setString(_kGuest, jsonEncode(_guest.map((l) => l.toJson()).toList()));
      }
    } catch (_) {}
  }
}
