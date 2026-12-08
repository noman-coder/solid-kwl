import 'package:flutter/material.dart';

import '../models/orders.dart';
import '../theme.dart';
import '../utils.dart';
import 'net_image.dart';

/// Order state color: (background, text) - delivered = green, cancelled / rejected = red, the rest orange.
({Color bg, Color fg}) stageColors(String stage) {
  switch (stage) {
    case OrderStage.delivered:
      return (bg: kGreenSoft, fg: kGreen);
    case OrderStage.cancelled:
    case OrderStage.rejected:
      return (bg: const Color(0xFFFEE2E2), fg: const Color(0xFFB91C1C));
    default:
      return (bg: kOrangeSoft, fg: kOrangeDark);
  }
}

IconData stageIcon(String stage) {
  switch (stage) {
    case 'accepted':
      return Icons.thumb_up_alt_outlined;
    case 'preparing':
      return Icons.soup_kitchen_outlined;
    case 'ready':
      return Icons.inventory_2_outlined;
    case 'rider_assigned':
      return Icons.two_wheeler_outlined;
    case 'on_way':
      return Icons.local_shipping_outlined;
    case OrderStage.delivered:
      return Icons.check_circle_outline;
    case OrderStage.cancelled:
    case OrderStage.rejected:
      return Icons.cancel_outlined;
    default:
      return Icons.hourglass_top_rounded;
  }
}

/// Small colored status badge ("Rider is on the way").
class StatusBadge extends StatelessWidget {
  final String stage;
  final String label;
  const StatusBadge({super.key, required this.stage, required this.label});

  @override
  Widget build(BuildContext context) {
    final c = stageColors(stage);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: c.bg, borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(stageIcon(stage), size: 15, color: c.fg),
          const SizedBox(width: 5),
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: c.fg)),
          ),
        ],
      ),
    );
  }
}

/// One card in the Orders tab: store, order no, items, total, status badge, time.
class OrderCard extends StatelessWidget {
  final OrderRow order;
  final VoidCallback onTap;
  const OrderCard({super.key, required this.order, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final o = order;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  NetImage(
                    path: o.store.logo.isNotEmpty ? o.store.logo : o.thumb,
                    width: 52,
                    height: 52,
                    radius: 12,
                    fallbackIcon: Icons.storefront_outlined,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(o.store.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: kInk)),
                        const SizedBox(height: 2),
                        Text('#${o.orderNo}  •  ${dateTimeText(o.createdAt)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, color: kMuted)),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded, color: kMuted),
                ],
              ),
              const SizedBox(height: 10),
              Text(o.itemsPreview,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kInk, height: 1.3)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Flexible(child: StatusBadge(stage: o.stage, label: o.statusLabel)),
                  const SizedBox(width: 8),
                  Text(rs(o.total), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: kInk)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
