import 'package:flutter/material.dart';

import '../models/favorites.dart';
import '../theme.dart';
import '../utils.dart';
import 'fav_heart.dart';
import 'net_image.dart';

/// Pasandida screen ka product (tasveer, naam, unit, qeemat, store, 'Cart mein' button).
/// Khatam stock / band store par button ki jagah saaf nishan; dil se list se hatta hai (undo ke sath).
class WishlistTile extends StatelessWidget {
  final WishlistItem item;
  final VoidCallback? onTap;
  final VoidCallback? onAdd;
  final ValueChanged<bool>? onFavoriteChanged;
  const WishlistTile({super.key, required this.item, this.onTap, this.onAdd, this.onFavoriteChanged});

  @override
  Widget build(BuildContext context) {
    final p = item.card;
    final unavailable = !item.canAdd;
    final note = !p.storeOpen ? 'Store abhi band hai' : (!p.inStock ? 'Abhi available nahi' : '');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  Opacity(
                    opacity: unavailable ? 0.5 : 1,
                    child: NetImage(
                        path: p.image, width: 88, height: 88, radius: 12, fallbackIcon: Icons.fastfood_outlined),
                  ),
                  if (p.discountPercent != null)
                    Positioned(
                      top: 4,
                      left: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: kGreen, borderRadius: BorderRadius.circular(6)),
                        child: Text('${p.discountPercent}% off',
                            style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800)),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(p.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    height: 1.2,
                                    color: unavailable ? kMuted : kInk)),
                          ),
                        ),
                        // dil: list ke andar chhota (kone mein jagah banane ke liye margin kam)
                        Transform.translate(
                          offset: const Offset(6, -6),
                          child: FavHeart(
                              kind: FavKind.product,
                              id: p.id,
                              name: p.name,
                              style: FavStyle.badge,
                              onChanged: onFavoriteChanged),
                        ),
                      ],
                    ),
                    if (p.unit.isNotEmpty)
                      Text(p.unit, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: kMuted)),
                    if (p.storeName.isNotEmpty)
                      Text(p.storeName,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: kMuted)),
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.end,
                            spacing: 6,
                            children: [
                              Text(rs(p.price),
                                  style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w900, color: kOrangeDark)),
                              if (p.oldPrice != null)
                                Text(rs(p.oldPrice),
                                    style: const TextStyle(
                                        fontSize: 12, color: kMuted, decoration: TextDecoration.lineThrough)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (unavailable)
                          const SizedBox(width: 40, height: 40, child: Icon(Icons.block_rounded, color: kMuted, size: 22))
                        else
                          IconButton.filled(
                            onPressed: onAdd,
                            tooltip: 'Cart mein dalein',
                            style: IconButton.styleFrom(
                              backgroundColor: kOrange,
                              foregroundColor: Colors.white,
                              minimumSize: const Size(40, 40),
                            ),
                            icon: const Icon(Icons.add_shopping_cart_rounded, size: 20),
                          ),
                      ],
                    ),
                    if (note.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(note,
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.red.shade700)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
