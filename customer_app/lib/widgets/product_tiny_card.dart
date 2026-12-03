import 'package:flutter/material.dart';

import '../models/products.dart';
import '../theme.dart';
import '../utils.dart';
import 'net_image.dart';

/// Home ke neeche wale products ka chhota card: ek row mein 3. Tasveer, naam, qeemat aur chhota "+" button.
class ProductTinyCard extends StatelessWidget {
  final ProductItem item;
  final VoidCallback? onTap;
  final VoidCallback? onAdd;
  const ProductTinyCard({super.key, required this.item, this.onTap, this.onAdd});

  static const double spacing = 8;
  static const int columns = 3;

  /// Card ki chaurai (3 column) aur kul unchai (text scale ke hisab se, taake overflow na ho).
  static double tileWidth(double available) => (available - spacing * (columns - 1)) / columns;

  static double extentFor(BuildContext context, double tile) {
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.3).toDouble();
    return tile * 0.86 + 62 * scale; // tasveer + naam (2 lines) + qeemat
  }

  @override
  Widget build(BuildContext context) {
    final p = item.card;
    final unavailable = !item.canAdd;
    final badge = !p.storeOpen ? 'Band' : (!p.inStock ? 'Khatam' : '');
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1 / 0.86,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Opacity(
                    opacity: unavailable ? 0.5 : 1,
                    child: NetImage(path: p.image, fallbackIcon: Icons.fastfood_outlined),
                  ),
                  if (p.discountPercent != null)
                    Positioned(
                      top: 4,
                      left: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(color: kGreen, borderRadius: BorderRadius.circular(6)),
                        child: Text('${p.discountPercent}%',
                            style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                      ),
                    ),
                  if (badge.isNotEmpty)
                    Positioned(
                      bottom: 4,
                      left: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                        child: Text(badge,
                            style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  if (!unavailable)
                    Positioned(
                      bottom: 3,
                      right: 3,
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: IconButton.filled(
                          onPressed: onAdd,
                          tooltip: 'Cart mein dalein',
                          padding: EdgeInsets.zero,
                          style: IconButton.styleFrom(backgroundColor: kOrange, foregroundColor: Colors.white),
                          icon: const Icon(Icons.add_rounded, size: 18),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 5, 6, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          height: 1.15,
                          color: unavailable ? kMuted : kInk)),
                  const SizedBox(height: 2),
                  Text(rs(p.price),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, color: kOrangeDark)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
