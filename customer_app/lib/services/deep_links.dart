import 'api.dart';

/// A shared link that the app can open itself:
///   <server>/shop/stores/12/   -> store 12
///   <server>/shop/product/34/  -> product 34
///   <server>/shop/stores/      -> the store list
class DeepLink {
  final bool isStore;
  final int? id; // null = the store list

  const DeepLink({required this.isStore, this.id});

  static DeepLink? parse(Uri uri) {
    if (uri.scheme != 'https' || uri.host != Uri.parse(Api.server.trim()).host) return null;
    final p = uri.pathSegments.where((e) => e.isNotEmpty).toList();
    if (p.length < 2 || p.length > 3 || p[0] != 'shop') return null;
    final isStore = p[1] == 'stores';
    if (!isStore && p[1] != 'product') return null;
    if (p.length == 2) return isStore ? const DeepLink(isStore: true) : null;
    final id = int.tryParse(p[2]);
    if (id == null || id <= 0) return null;
    return DeepLink(isStore: isStore, id: id);
  }
}
