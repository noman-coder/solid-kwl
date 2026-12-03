import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/favorites.dart';
import 'api.dart';

/// Dil dabane ka nateeja (`FavoritesController.setProduct / setStore`).
class FavoriteOutcome {
  final bool ok;
  final bool saved;
  final String message;

  const FavoriteOutcome({required this.ok, required this.saved, this.message = ''});
}

/// Pasandida products aur stores ki ids (dil bharne ke liye). Sirf login customer ke liye; guest ke liye khali.
/// - Dil dabate hi foran badalta hai (optimistic); server ghalti de to wapas purani halat + paigham.
/// - Server ko hamesha seedha `saved: true/false` jata hai (toggle nahi), is liye dobara bhejna ulta asar nahi karta.
/// - Ek id par kaam chal raha ho to dusra tap ignore (double tap safe).
class FavoritesController extends ChangeNotifier {
  final Set<int> _products = <int>{};
  final Set<int> _stores = <int>{};
  final Set<int> _busyProducts = <int>{};
  final Set<int> _busyStores = <int>{};
  int _seq = 0;
  bool _disposed = false;

  /// Koi refresh dil dabne ki wajah se radd hua (purana jawab ghalat dikha sakta tha): dil ka kaam khatam hote hi dobara.
  bool _dropped = false;

  bool isProduct(int id) => _products.contains(id);
  bool isStore(int id) => _stores.contains(id);

  /// Pasandida stores ki ids ka nishan (Home ki patti ko dobara load karne ke liye).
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

  /// Server se ids (login ho to). Net na ho to jo phone mein hai wahi rehta hai. Jin ids par abhi dil ka kaam
  /// chal raha hai un ki apni halat bani rehti hai.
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
      // net / server masla: purani halat rehne do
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

  /// Logout / session khatam: sab saaf.
  void reset() {
    _seq++;
    _products.clear();
    _stores.clear();
    _busyProducts.clear();
    _busyStores.clear();
    _notify();
  }

  /// Store ka server wala `is_favorite` (Store page se) - ids abhi load na hui hon ya purani hon to theek kar do.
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
      return FavoriteOutcome(ok: false, saved: local.contains(id), message: 'Thori dair ruk kar dobara dabayein.');
    }
    final before = local.contains(id);
    _seq++; // chalti hui refresh ka purana jawab is badlav ko na mitaye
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
      return FavoriteOutcome(ok: false, saved: before, message: 'Kuch masla aa gaya. Dobara koshish karein.');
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
