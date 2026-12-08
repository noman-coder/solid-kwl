import '../utils.dart';
import 'home.dart';

/// Parts of the server's `api/customer/wishlist/` and `favorites/stores/` responses (Phase C12). All fields are parsed safely.

/// A favorite product (card + stock state).
class WishlistItem {
  final ProductCard card;
  final int stock;
  final int maxQty;
  final bool canAdd;

  const WishlistItem({required this.card, required this.stock, required this.maxQty, required this.canAdd});

  factory WishlistItem.fromJson(Map<String, dynamic> j) => WishlistItem(
        card: ProductCard.fromJson(j),
        stock: toI(j['stock']),
        maxQty: toI(j['max_qty']),
        canAdd: toB(j['can_add']),
      );
}

class WishlistData {
  final List<WishlistItem> items;
  final int hiddenCount; // no longer live (closed / removed) - not shown

  const WishlistData({required this.items, required this.hiddenCount});

  factory WishlistData.fromJson(Map<String, dynamic> j) => WishlistData(
        items: listOfMaps(j['items']).map(WishlistItem.fromJson).toList(),
        hiddenCount: toI(j['hidden_count']),
      );
}

class FavoriteStoresData {
  final List<StoreCard> stores;

  const FavoriteStoresData({required this.stores});

  factory FavoriteStoresData.fromJson(Map<String, dynamic> j) =>
      FavoriteStoresData(stores: listOfMaps(j['stores']).map(StoreCard.fromJson).toList());
}

/// Response to tapping the heart (POST).
class FavoriteToggleResult {
  final bool saved;
  final int count;
  final String message;

  const FavoriteToggleResult({required this.saved, required this.count, required this.message});

  factory FavoriteToggleResult.fromJson(Map<String, dynamic> j) =>
      FavoriteToggleResult(saved: toB(j['saved']), count: toI(j['count']), message: s(j['message']));
}
