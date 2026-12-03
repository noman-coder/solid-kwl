import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/coupons.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';

/// Coupon ka card (Phase C13): bara label, shartein, code (dabane par copy), expiry. Teeno tab (available / used / expired)
/// aur checkout ka picker yahi use karte hain. `action` (jaise "Lagayen" button) picker mein aata hai.
/// Chhoti screen / bare text size par Wrap / Flexible se kabhi overflow nahi hota.
class CouponTile extends StatelessWidget {
  final CouponEntry coupon;

  /// Khatam / istemal ho chuka: dhundla, copy nahi.
  final bool dim;
  final Widget? action;
  final VoidCallback? onTap;

  const CouponTile({super.key, required this.coupon, this.dim = false, this.action, this.onTap});

  Future<void> _copy(BuildContext context) async {
    HapticFeedback.selectionClick();
    await Clipboard.setData(ClipboardData(text: coupon.code));
    if (context.mounted) AppScope.read(context).say('Code "${coupon.code}" copy ho gaya.');
  }

  String _expiry() {
    final u = coupon.validUntil;
    if (u == null) return 'Koi expiry nahi';
    final left = u.difference(DateTime.now());
    final date = dateText('${u.year.toString().padLeft(4, '0')}-${u.month.toString().padLeft(2, '0')}-${u.day.toString().padLeft(2, '0')}');
    if (left.inSeconds <= 0) return 'Expire: $date';
    return left.inDays < 3 ? '${timeLeftText(left)} ($date tak)' : '$date tak';
  }

  @override
  Widget build(BuildContext context) {
    final c = coupon;
    final color = dim ? kMuted : kGreen;
    final soft = dim ? const Color(0xFFF3F4F6) : kGreenSoft;
    final blocked = c.usable == false;
    final left = c.validUntil?.difference(DateTime.now());
    final urgent = !dim && left != null && left.inSeconds > 0 && left.inHours < 24;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: dim ? kBorder : color.withValues(alpha: 0.35)),
        boxShadow: dim ? null : kSoftShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(c.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: color, height: 1.15)),
                          if (c.title.isNotEmpty && c.title != c.label)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(c.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontWeight: FontWeight.w700, color: dim ? kMuted : kInk)),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    InkWell(
                      onTap: dim ? null : () => _copy(context),
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(color: soft, borderRadius: BorderRadius.circular(10)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(c.code,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.6,
                                      color: dim ? kMuted : kInk,
                                      decoration: dim ? TextDecoration.lineThrough : null)),
                            ),
                            if (!dim) ...[
                              const SizedBox(width: 6),
                              Icon(Icons.copy_rounded, size: 15, color: color),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (c.terms.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final t in c.terms)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(Icons.check_rounded, size: 14, color: kMuted),
                          ),
                          const SizedBox(width: 6),
                          Expanded(child: Text(t, style: const TextStyle(color: kMuted, fontSize: 12.5, height: 1.25))),
                        ],
                      ),
                    ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.schedule_rounded, size: 15, color: urgent ? Colors.red.shade700 : kMuted),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(_expiry(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: urgent ? FontWeight.w800 : FontWeight.w500,
                              color: urgent ? Colors.red.shade700 : kMuted)),
                    ),
                  ],
                ),
                if (c.usedAt != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Istemal: ${dateTimeText(c.usedAt)}${c.orderNo.isNotEmpty ? ' - Order #${c.orderNo}' : ''}'
                      '${c.cancelled || c.saving <= 0 ? '' : ' - bachat ${rs(c.saving)}'}',
                      style: const TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                  ),
                if (c.note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(c.note,
                        style: TextStyle(
                            color: c.cancelled ? kGreen : kMuted, fontSize: 12.5, fontWeight: FontWeight.w600)),
                  ),
                if (c.usable == true && c.saving > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Is cart par ${rs(c.saving)} ki bachat',
                        style: const TextStyle(color: kGreen, fontWeight: FontWeight.w800, fontSize: 13)),
                  ),
                if (blocked && c.reason.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(c.reason, style: TextStyle(color: Colors.red.shade700, fontSize: 12.5, height: 1.25)),
                  ),
                if (action != null) ...[
                  const SizedBox(height: 10),
                  Align(alignment: Alignment.centerRight, child: action!),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
