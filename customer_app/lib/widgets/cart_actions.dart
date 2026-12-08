import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/home.dart';
import '../services/app_state.dart';
import '../theme.dart';

/// Add a product to the cart - Search, Store page and Product page all use this.
/// For guests it is saved on the phone, for logged-in customers on the server. If the cart has items from another store, it asks
/// (\"Clear old cart?\"). Returns `true` on success.
/// `stock`: limit for guests (0 = unknown; for logged-in customers the server checks stock itself).
Future<bool> addProductToCart(
  BuildContext context, {
  required ProductCard card,
  int qty = 1,
  int stock = 0,
}) async {
  final state = AppScope.read(context);
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  HapticFeedback.lightImpact();

  var out = await state.cart.add(
    productId: card.id,
    storeId: card.storeId,
    storeName: card.storeName,
    qty: qty,
    maxQty: stock,
  );

  if (out.conflict) {
    if (!context.mounted) return false;
    final replace = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear old cart?'),
        content: Text(
          'Your cart has items from "${out.currentStore}". You can only order from one store at a time. '
          'To add items from "${out.newStore.isEmpty ? card.storeName : out.newStore}", your current cart will be cleared.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Clear and add')),
        ],
      ),
    );
    if (replace != true) return false;
    out = await state.cart.add(
      productId: card.id,
      storeId: card.storeId,
      storeName: card.storeName,
      qty: qty,
      maxQty: stock,
      replace: true,
    );
  }

  messenger.hideCurrentSnackBar();
  if (!out.ok) {
    messenger.showSnackBar(SnackBar(content: Text(out.message)));
    return false;
  }
  messenger.showSnackBar(SnackBar(
    content: Text('${card.name} added to cart.', maxLines: 2, overflow: TextOverflow.ellipsis),
    action: SnackBarAction(
      label: 'View cart',
      textColor: kOrangeSoft,
      onPressed: () {
        navigator.popUntil((r) => r.isFirst);
        state.goTab(2);
      },
    ),
  ));
  return true;
}
