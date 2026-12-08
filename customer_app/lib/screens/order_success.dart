import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/checkout.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';

/// Phase C8-B: order placed. Order number, estimated time, amount, payment message.
/// "Track order" opens the Orders tab (order list / status; the live map joins in Phase C10).
/// If `duplicate` is true (the same order again) this same screen is shown: only one order appears.
class OrderSuccessScreen extends StatelessWidget {
  final PlaceResult result;
  const OrderSuccessScreen({super.key, required this.result});

  void _goTab(BuildContext context, int tab) {
    final state = AppScope.read(context);
    Navigator.of(context).popUntil((r) => r.isFirst);
    state.goTab(tab);
  }

  @override
  Widget build(BuildContext context) {
    final o = result.order;
    final online = o.paymentMethod.isNotEmpty && o.paymentMethod != 'cod';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goTab(context, 0);
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ContentWidth(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0.4, end: 1),
                        duration: const Duration(milliseconds: 450),
                        curve: Curves.elasticOut,
                        builder: (context, v, child) => Transform.scale(scale: v, child: child),
                        child: const CircleAvatar(
                          radius: 48,
                          backgroundColor: kGreenSoft,
                          child: Icon(Icons.check_circle_rounded, size: 64, color: kGreen),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Text('Order received!',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: kInk)),
                    const SizedBox(height: 6),
                    Text(
                      result.duplicate
                          ? 'This order had already been placed. It was not created again.'
                          : (o.storeName.isEmpty ? 'Thank you!' : 'Your order has been sent to ${o.storeName}.'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: kMuted),
                    ),
                    const SizedBox(height: 20),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                const Expanded(child: Text('Order number', style: TextStyle(color: kMuted))),
                                Flexible(
                                  child: Text(o.orderNo,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.w900, color: kInk)),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: 'Copy',
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: o.orderNo));
                                    AppScope.read(context).say('Order number copied.');
                                  },
                                  icon: const Icon(Icons.copy_rounded, size: 18, color: kOrange),
                                ),
                              ],
                            ),
                            const Divider(height: 18),
                            _Line('Items', '${o.itemsCount}'),
                            if (o.eta.isNotEmpty) _Line('Estimated time', o.eta),
                            _Line('Payment', online ? o.paymentMethod : 'Cash on Delivery'),
                            if (o.discount > 0) _Line('Coupon ${o.couponCode}', '- ${rs(o.discount)}', color: kGreen),
                            _Line('Delivery', o.deliveryFee <= 0 ? 'Free' : rs(o.deliveryFee)),
                            const Divider(height: 18),
                            _Line('Total', rs(o.total), big: true),
                          ],
                        ),
                      ),
                    ),
                    if (online) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: kOrangeSoft,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Text(
                          'Send the payment to the company number. The store will confirm your order.',
                          style: TextStyle(color: kOrangeDark, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    FilledButton.icon(
                      onPressed: () => _goTab(context, 3),
                      icon: const Icon(Icons.local_shipping_outlined),
                      label: const Text('Track order'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: () => _goTab(context, 0),
                      child: const Text('Continue shopping'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  final String label;
  final String value;
  final bool big;
  final Color? color;
  const _Line(this.label, this.value, {this.big = false, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: big ? kInk : kMuted, fontWeight: big ? FontWeight.w800 : FontWeight.w500))),
          const SizedBox(width: 8),
          Flexible(
            child: Text(value,
                textAlign: TextAlign.end,
                style: TextStyle(
                    fontSize: big ? 18 : 14.5,
                    fontWeight: big ? FontWeight.w900 : FontWeight.w700,
                    color: color ?? kInk)),
          ),
        ],
      ),
    );
  }
}
