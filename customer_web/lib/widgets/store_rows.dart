import 'package:flutter/material.dart';

import '../models/home.dart';
import '../theme.dart';
import '../utils.dart';
import 'fav_heart.dart';
import 'net_image.dart';

/// Stores on Home: horizontally scrolling rows (2 rows when there are 4 or more stores).
/// The scroll bar is always visible and the next card peeks in slightly, so it's clear there are more stores.
class StoreRows extends StatefulWidget {
  final List<StoreCard> stores;
  final void Function(StoreCard) onTap;
  const StoreRows({super.key, required this.stores, required this.onTap});

  @override
  State<StoreRows> createState() => _StoreRowsState();
}

class _StoreRowsState extends State<StoreRows> {
  final ScrollController _ctrl = ScrollController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.3).toDouble();
    final width = MediaQuery.sizeOf(context).width;
    final cardW = (width * 0.74).clamp(240.0, 300.0).toDouble(); // so the next card peeks in
    final cardH = 104.0 * scale;
    final rows = widget.stores.length >= 4 ? 2 : 1;
    const gap = 10.0;
    final height = rows * cardH + (rows - 1) * gap + 14; // 14 = space for the scroll bar
    return SizedBox(
      height: height,
      child: Scrollbar(
        controller: _ctrl,
        thumbVisibility: true,
        trackVisibility: true,
        interactive: true,
        thickness: 4,
        radius: const Radius.circular(4),
        child: GridView.builder(
          controller: _ctrl,
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: rows,
            mainAxisExtent: cardW,
            mainAxisSpacing: gap,
            crossAxisSpacing: gap,
          ),
          itemCount: widget.stores.length,
          itemBuilder: (_, i) => _StoreMini(store: widget.stores[i], onTap: () => widget.onTap(widget.stores[i])),
        ),
      ),
    );
  }
}

class _StoreMini extends StatelessWidget {
  final StoreCard store;
  final VoidCallback onTap;
  const _StoreMini({required this.store, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final st = store;
    final closed = !st.isOpen;
    final sub = [st.type, st.city].where((e) => e.isNotEmpty).join(' - ');
    final chips = <String>[
      if (st.rating != null) '★ ${st.rating}',
      if (st.timeText.isNotEmpty) st.timeText,
      st.freeDelivery ? 'Delivery free' : rs(st.deliveryFee),
    ].join('  •  ');
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Row(
                children: [
                  Opacity(
                    opacity: closed ? 0.5 : 1,
                    child: NetImage(path: st.logo, width: 54, height: 54, radius: 14, fallbackIcon: Icons.storefront_rounded),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 26),
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(st.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 15, fontWeight: FontWeight.w800, color: closed ? kMuted : kInk)),
                              ),
                              if (st.verified) ...[
                                const SizedBox(width: 3),
                                const Icon(Icons.verified_rounded, size: 14, color: Color(0xFF2563EB)),
                              ],
                            ],
                          ),
                        ),
                        if (sub.isNotEmpty)
                          Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 12)),
                        const SizedBox(height: 3),
                        Text(chips,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: st.freeDelivery ? kGreen : kInk)),
                        if (closed)
                          Text(st.closedMessage.isNotEmpty ? st.closedMessage : 'Currently closed',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: Colors.red.shade700)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(top: 0, right: 0, child: FavHeart(kind: FavKind.store, id: st.id, name: st.name)),
          ],
        ),
      ),
    );
  }
}
