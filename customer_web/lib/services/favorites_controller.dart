import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/favorites.dart';
import 'api.dart';

/// Result of tapping the heart (`FavoritesController.setProduct / setStore`).
class FavoriteOutcome {
  final bool ok;
  final bool saved;
  final String message;

  const FavoriteOutcome({required this.ok, required this.saved, this.message = ''});
}

/// IDs of favorite products and stores (to fill the heart icons). Only for logged-in customers; empty for guests.
/// - The heart changes immediately when tapped (optimistic); if the server returns an error, it goes back to the old state + a message.
/// - The server always receives `saved: true/false` directly (not a toggle), so resending does not reverse the effect.
/// - If an action is already running for an id, a second tap is ignored (double-tap safe).
class FavoritesController extends ChangeNotifier {
  final Set<int> _products = <int>{};
  final Set<int> _stores = <int>{};
  final Set<int> _busyProducts = <int>{};
  final Set<int> _busyStores = <int>{};
  int _seq = 0;
  bool _disposed = false;

  /// A refresh was cancelled because of a heart tap (the old response could have shown wrong data): it runs again as soon as the heart action finishes.
  bool _dropped = false;

  bool isProduct(int id) => _products.contains(id);
  bool isStore(int id) => _stores.contains(id);

  /// A key built from the favorite store IDs (to reload the Home strip).
  String get storesKey {
    final ids = _stores.toList()..sort();
    return ids.join(',');
  }

  int get productCount => _products.length;
  int get storeCount => _stores.length;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// IDs from the server (if logged in). Without internet, what is on the phone stays. IDs with a heart action in progress
  /// keep their own state.
  Future<void> refresh() async {
    if (Api.token == null) return;
    final seq = ++_seq;
    try {
      final r = await Future.wait<Set<int>>([Api.wishlistIds(), Api.favoriteStoreIds()]);
      if (_disposed || Api.token == null) return;
      if (seq != _seq) {
        _dropped = true;
        return;
      }
      _merge(_products, r[0], _busyProducts);
      _merge(_stores, r[1], _busyStores);
      _notify();
    } catch (_) {
      // internet / server problem: keep the old state
    }
  }

  static void _put(Set<int> set, int id, bool on) {
    if (on) {
      set.add(id);
    } else {
      set.remove(id);
    }
  }

  static void _merge(Set<int> local, Set<int> fresh, Set<int> busy) {
    final keep = busy.where(local.contains).toSet();
    local
      ..clear()
      ..addAll(fresh)
      ..addAll(keep);
    for (final id in busy) {
      if (!keep.contains(id)) local.remove(id);
    }
  }

  /// Logout / session ended: clear everything.
  void reset() {
    _seq++;
    _products.clear();
    _stores.clear();
    _busyProducts.clear();
    _busyStores.clear();
    _notify();
  }

  /// The store's `is_favorite` from the server (from the Store page) - fixes the IDs if they are not loaded yet or are stale.
  void seedStore(int id, bool saved) {
    if (_busyStores.contains(id) || _stores.contains(id) == saved) return;
    _put(_stores, id, saved);
    _notify();
  }

  Future<FavoriteOutcome> setProduct(int id, bool saved) => _set(
        id: id,
        saved: saved,
        local: _products,
        busy: _busyProducts,
        call: Api.setWishlist,
      );

  Future<FavoriteOutcome> setStore(int id, bool saved) => _set(
        id: id,
        saved: saved,
        local: _stores,
        busy: _busyStores,
        call: Api.setFavoriteStore,
      );

  Future<FavoriteOutcome> _set({
    required int id,
    required bool saved,
    required Set<int> local,
    required Set<int> busy,
    required Future<FavoriteToggleResult> Function(int, bool) call,
  }) async {
    if (busy.contains(id)) {
      return FavoriteOutcome(ok: false, saved: local.contains(id), message: 'Please wait a moment and tap again.');
    }
    final before = local.contains(id);
    _seq++; // so that the old response of a running refresh does not overwrite this change
    busy.add(id);
    _put(local, id, saved);
    _notify();
    try {
      final r = await call(id, saved);
      _put(local, id, r.saved);
      return FavoriteOutcome(ok: true, saved: r.saved, message: r.message);
    } on ApiException catch (e) {
      _put(local, id, before);
      return FavoriteOutcome(ok: false, saved: before, message: e.message);
    } catch (_) {
      _put(local, id, before);
      return FavoriteOutcome(ok: false, saved: before, message: 'Something went wrong. Please try again.');
    } finally {
      busy.remove(id);
      _notify();
      if (_dropped && _busyProducts.isEmpty && _busyStores.isEmpty && Api.token != null) {
        _dropped = false;
        unawaited(refresh());
      }
    }
  }
}
