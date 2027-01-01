import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../services/review_prompt.dart';

import '../models/checkout.dart';
import '../models/orders.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/net_image.dart';
import '../widgets/notice_card.dart';
import '../widgets/order_card.dart';
import '../widgets/skeleton.dart';
import 'help_screen.dart';
import 'order_chat.dart';
import 'order_track.dart';
import 'rate_order_screen.dart';
import '../widgets/stars.dart';

/// Full order details (Phase C9): status, timeline, rider, store (call), items, bill, payment, address,
/// cancel (with a reason), reorder (into the cart), change address, share receipt.
/// While an order is active it refreshes itself every 20 seconds. On going back it returns `true` if anything changed
/// (so the list can refresh).
class OrderDetailScreen extends StatefulWidget {
  final int orderId;
  final String orderNo;
  const OrderDetailScreen({super.key, required this.orderId, this.orderNo = ''});

  @override
  State<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends State<OrderDetailScreen> {
  OrderDetail? _d;
  ApiException? _error;
  bool _loading = true;
  bool _busy = false; // cancel / reorder / address change in progress
  bool _changed = false;
  Timer? _timer;
  int _seq = 0;
  int _seenVersion = -1; // AppState.ordersVersion: quietly refresh the detail when a push arrives

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      final d = _d;
      if (mounted && !_busy && d != null && !OrderStage.isEnd(d.stage)) _load(silent: true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final v = AppScope.of(context).ordersVersion;
    if (_seenVersion >= 0 && v != _seenVersion && !_busy && _d != null) _load(silent: true);
    _seenVersion = v;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final d = await Api.orderDetail(widget.orderId);
      if (!mounted || seq != _seq) return;
      if (_d != null && _d!.status != d.status) _changed = true; // the status in the list must have changed too
      setState(() {
        _d = d;
        _loading = false;
        _error = null;
      });
      if (d.stage == OrderStage.delivered) unawaited(ReviewPrompt.afterDelivery());
    } on ApiException catch (e) {
      if (!mounted || seq != _seq) return;
      if (e.authExpired) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _loading = false;
        if (_d == null) _error = e; // keep showing the old detail if it is a network problem
      });
    }
  }

  void _say(String m) => AppScope.read(context).say(m);

  // ------------------------------------------------------------------ actions

  Future<void> _cancel() async {
    final d = _d;
    if (d == null || _busy) return;
    final reason = await showDialog<String>(context: context, builder: (_) => const _CancelDialog());
    if (reason == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final nd = await Api.cancelOrder(d.id, reason: reason);
      if (!mounted) return;
      setState(() {
        _d = nd;
        _changed = true;
      });
      _say('Order #${nd.orderNo} cancelled.');
    } on ApiException catch (e) {
      if (!mounted) return;
      _say(e.message);
      _load(silent: true); // the status may have changed
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reorder() async {
    final d = _d;
    if (d == null || _busy) return;
    setState(() => _busy = true);
    try {
      ReorderResult r;
      try {
        r = await Api.reorder(d.id);
      } on ApiException catch (e) {
        if (e.code != 'cart_not_empty') rethrow;
        if (!mounted) return;
        final replace = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Your cart already has items'),
            content: const Text('Replace the old cart with the items from this order?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(90, 44)),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Yes, replace'),
              ),
            ],
          ),
        );
        if (replace != true || !mounted) return;
        r = await Api.reorder(d.id, replace: true);
      }
      if (!mounted) return;
      final state = AppScope.read(context);
      state.cart.refresh(silent: true);
      if (r.skipped.isNotEmpty || r.reduced.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Items added to your cart: ${r.added}'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Some items were reduced or unavailable:', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  for (final line in [...r.skipped, ...r.reduced])
                    Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('• $line')),
                  const SizedBox(height: 6),
                  const Text('Prices are as of today.', style: TextStyle(color: kMuted)),
                ],
              ),
            ),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
          ),
        );
        if (!mounted) return;
      } else {
        _say(r.message);
      }
      Navigator.of(context).popUntil((route) => route.isFirst);
      state.goTab(2); // Cart tab
    } on ApiException catch (e) {
      if (mounted) _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeAddress() async {
    final d = _d;
    if (d == null || _busy) return;
    final picked = await showModalBottomSheet<CheckoutAddress>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AddressSheet(addresses: d.addresses, current: d.address),
    );
    if (picked == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final nd = await Api.changeOrderAddress(d.id, picked.id);
      if (!mounted) return;
      setState(() {
        _d = nd;
        _changed = true;
      });
      _say('Delivery address changed.');
    } on ApiException catch (e) {
      if (!mounted) return;
      _say(e.message);
      _load(silent: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openTrack() async {
    final d = _d;
    if (d == null) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => OrderTrackScreen(orderId: d.id, orderNo: d.orderNo)),
    );
    if (mounted) _load(silent: true); // the order may have been delivered: refresh the detail
  }

  Future<void> _openChat() async {
    final d = _d;
    if (d == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => OrderChatScreen(orderId: d.id, orderNo: d.orderNo)),
    );
    if (mounted) _load(silent: true); // badge for unread messages
  }

  Future<void> _call(String phone) async {
    final ok = await openUrl('tel:$phone');
    if (!ok && mounted) _say('Could not place the call. Number: $phone');
  }

  Future<void> _share() async {
    final d = _d;
    if (d == null) return;
    final b = StringBuffer()
      ..writeln('${d.store.name} - Order #${d.orderNo}')
      ..writeln('Time: ${dateTimeText(d.createdAt)}')
      ..writeln('Status: ${d.statusLabel}')
      ..writeln('');
    for (final i in d.items) {
      b.writeln('${i.qtyText} x ${i.name}  =  ${rs(i.lineTotal)}');
    }
    b
      ..writeln('')
      ..writeln('Items: ${rs(d.bill.subtotal)}');
    if (d.bill.discount > 0) b.writeln('Coupon ${d.bill.couponCode}: - ${rs(d.bill.discount)}');
    b
      ..writeln('Delivery: ${d.bill.deliveryFee <= 0 ? 'Free' : rs(d.bill.deliveryFee)}')
      ..writeln('Total: ${rs(d.bill.total)}')
      ..writeln('Payment: ${d.payment.label}');
    if (d.address.isNotEmpty) b.writeln('Address: ${d.address}');
    try {
      await Share.share(b.toString().trim(), subject: 'Order #${d.orderNo}');
    } catch (_) {
      if (mounted) _say('Could not share.');
    }
  }

  // ------------------------------------------------------------------ screen

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(d != null ? '#${d.orderNo}' : (widget.orderNo.isNotEmpty ? '#${widget.orderNo}' : 'Order')),
          actions: [
            if (d != null)
              IconButton(
                tooltip: 'Help',
                onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(
                    builder: (_) => HelpScreen(orderId: d.id, orderNo: d.orderNo))),
                icon: const Icon(Icons.support_agent_rounded),
              ),
            if (d != null)
              IconButton(tooltip: 'Share receipt', onPressed: _share, icon: const Icon(Icons.ios_share_rounded)),
          ],
        ),
        body: _body(),
        bottomNavigationBar: d == null ? null : _actions(d),
      ),
    );
  }

  Widget _body() {
    final d = _d;
    if (_loading && d == null) {
      return const Padding(
        padding: EdgeInsets.all(14),
        child: ContentWidth(
          child: SingleChildScrollView(physics: NeverScrollableScrollPhysics(), child: SkeletonList(count: 4, height: 110)),
        ),
      );
    }
    if (d == null) {
      final e = _error;
      final notFound = e != null && e.status == 404;
      return EmptyState(
        icon: notFound ? Icons.search_off_rounded : (e?.isNetwork == true ? Icons.wifi_off_rounded : Icons.error_outline_rounded),
        title: notFound ? 'Order not found' : (e?.isNetwork == true ? 'No internet connection' : 'Could not load order'),
        message: e?.message,
        action: notFound
            ? FilledButton(onPressed: () => Navigator.of(context).pop(_changed), child: const Text('Go back'))
            : FilledButton(onPressed: _load, child: const Text('Try again')),
      );
    }
    return RefreshIndicator(
      color: kOrange,
      onRefresh: () => _load(silent: true),
      child: ContentWidth(
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
          children: [
            _statusCard(d),
            if (d.deliveryPin.isNotEmpty) _pinCard(d.deliveryPin),
            const SizedBox(height: 12),
            _helpRow(d),
            const SizedBox(height: 12),
            if (d.canRate || d.rated) ...[_rateCard(d), const SizedBox(height: 12)],
            if (d.rejected || d.stage == OrderStage.cancelled) ...[_endNotice(d), const SizedBox(height: 12)],
            _timelineCard(d),
            if (d.rider != null) ...[const SizedBox(height: 12), _riderCard(d.rider!)],
            const SizedBox(height: 12),
            _storeCard(d),
            const SizedBox(height: 12),
            _itemsCard(d),
            const SizedBox(height: 12),
            _billCard(d),
            const SizedBox(height: 12),
            _paymentCard(d),
            if (d.address.isNotEmpty || d.isPickup) ...[const SizedBox(height: 12), _addressCard(d)],
            if (!d.canCancel && d.cancelHint.isNotEmpty && d.isActive) ...[
              const SizedBox(height: 12),
              NoticeCard(
                text: d.cancelHint,
                level: NoticeLevel.info,
                actionLabel: d.store.phone.isNotEmpty ? 'Call' : null,
                onAction: d.store.phone.isNotEmpty ? () => _call(d.store.phone) : null,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _statusCard(OrderDetail d) {
    final c = stageColors(d.stage);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(radius: 28, backgroundColor: c.bg, child: Icon(stageIcon(d.stage), size: 30, color: c.fg)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(d.statusLabel, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: c.fg)),
                  const SizedBox(height: 3),
                  Text(
                    d.eta.isNotEmpty ? 'Estimated time: ${d.eta}' : dateTimeText(d.createdAt),
                    style: const TextStyle(color: kMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pinCard(String pin) => Card(
        color: const Color(0xFFFFF4D6),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              const Text('Delivery PIN', style: TextStyle(fontWeight: FontWeight.w700, color: Colors.black87)),
              Text(pin, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: 10, color: Colors.black)),
              const Text('Share this code only after you receive your items.',
                  textAlign: TextAlign.center, style: TextStyle(color: Colors.black54)),
            ],
          ),
        ),
      );

  /// Live map (when the rider is on the way) and support chat buttons.
  Widget _helpRow(OrderDetail d) {
    final chat = OutlinedButton.icon(
      onPressed: _openChat,
      icon: Badge(
        isLabelVisible: d.chatUnread > 0,
        label: Text(d.chatUnread > 9 ? '9+' : '${d.chatUnread}'),
        child: const Icon(Icons.chat_bubble_outline_rounded, size: 20),
      ),
      label: const Text('Chat with support'),
    );
    if (!d.trackable) return SizedBox(width: double.infinity, child: chat);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: _openTrack,
          icon: const Icon(Icons.map_rounded),
          label: const Text('See rider on map'),
        ),
        const SizedBox(height: 8),
        chat,
      ],
    );
  }

  Widget _endNotice(OrderDetail d) {
    if (d.rejected) {
      final why = d.rejectReason.isNotEmpty ? 'Reason: ${d.rejectReason}. ' : '';
      return NoticeCard(level: NoticeLevel.error, text: '$why${d.refundNote}'.trim());
    }
    return const NoticeCard(level: NoticeLevel.warn, text: 'This order has been cancelled.');
  }

  /// Delivered order: "Rate" or "Your rating" (Phase C14).
  Widget _rateCard(OrderDetail d) {
    final rated = d.rated;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: rated ? Colors.white : kOrangeSoft,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: rated ? kBorder : kOrange.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.star_rounded, color: kStarColor, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(rated ? 'You have rated this order' : 'How was your order?',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5, color: kInk)),
                Text(rated ? 'Thank you! You can view your rating.' : 'Rate the store and the rider.',
                    style: const TextStyle(color: kMuted, fontSize: 12.5)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          rated
              ? OutlinedButton(onPressed: () => _openRate(d), child: const Text('View'))
              : FilledButton(onPressed: () => _openRate(d), child: const Text('Rate')),
        ],
      ),
    );
  }

  Future<void> _openRate(OrderDetail d) async {
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => RateOrderScreen(orderId: d.id, orderNo: d.orderNo)),
    );
    if (!mounted) return;
    // Rating was given (or given earlier on the web): quietly refresh the detail (the rated flag changes).
    _load(silent: true);
    if (done == true) _changed = true;
  }

  Widget _timelineCard(OrderDetail d) {
    final steps = d.timeline;
    if (steps.isEmpty) return const SizedBox.shrink();
    final end = d.stage == OrderStage.cancelled || d.stage == OrderStage.rejected;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Order progress', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: kInk)),
            const SizedBox(height: 10),
            for (var i = 0; i < steps.length; i++)
              _StepRow(step: steps[i], last: i == steps.length - 1, bad: end && steps[i].current),
          ],
        ),
      ),
    );
  }

  Widget _riderCard(OrderRider r) {
    return Card(
      child: ListTile(
        leading: const CircleAvatar(backgroundColor: kOrangeSoft, child: Icon(Icons.two_wheeler_rounded, color: kOrange)),
        title: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(r.vehicle.isEmpty ? 'Rider' : 'Rider  •  ${r.vehicle}'),
        trailing: r.phone.isEmpty
            ? null
            : IconButton.filled(
                tooltip: 'Call rider',
                style: IconButton.styleFrom(backgroundColor: kGreen),
                onPressed: () => _call(r.phone),
                icon: const Icon(Icons.call_rounded),
              ),
      ),
    );
  }

  Widget _storeCard(OrderDetail d) {
    return Card(
      child: ListTile(
        leading: NetImage(path: d.store.logo, width: 44, height: 44, radius: 12, fallbackIcon: Icons.storefront_outlined),
        title: Text(d.store.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: d.store.city.isEmpty ? null : Text(d.store.city),
        trailing: d.store.phone.isEmpty
            ? null
            : OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 12)),
                onPressed: () => _call(d.store.phone),
                icon: const Icon(Icons.call_outlined, size: 18),
                label: const Text('Store'),
              ),
      ),
    );
  }

  Widget _itemsCard(OrderDetail d) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Items (${d.itemsCount})', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: kInk)),
            const SizedBox(height: 10),
            for (final i in d.items)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    NetImage(path: i.image, width: 46, height: 46, radius: 10),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(i.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, color: kInk)),
                          Text('${i.qtyText} x ${rs(i.price)}', style: const TextStyle(color: kMuted, fontSize: 13)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(rs(i.lineTotal), style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _billCard(OrderDetail d) {
    final b = d.bill;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            _BillLine('Items', rs(b.subtotal)),
            if (b.discount > 0) _BillLine(b.couponCode.isEmpty ? 'Discount' : 'Coupon ${b.couponCode}', '- ${rs(b.discount)}', color: kGreen),
            _BillLine('Delivery', b.deliveryFee <= 0 ? 'Free' : rs(b.deliveryFee), color: b.deliveryFee <= 0 ? kGreen : null),
            const Divider(height: 18),
            _BillLine('Total', rs(b.total), big: true),
          ],
        ),
      ),
    );
  }

  Widget _paymentCard(OrderDetail d) {
    final p = d.payment;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(p.isOnline ? Icons.account_balance_wallet_outlined : Icons.payments_outlined, color: kOrange),
                const SizedBox(width: 10),
                const Text('Payment', style: TextStyle(color: kMuted)),
                const Spacer(),
                Flexible(child: Text(p.label, textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w800, color: kInk))),
              ],
            ),
            if (p.isOnline && p.number.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                decoration: BoxDecoration(color: kOrangeSoft, borderRadius: BorderRadius.circular(12)),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('Send the payment to this number: ${p.number}',
                          style: const TextStyle(color: kOrangeDark, fontWeight: FontWeight.w700)),
                    ),
                    IconButton(
                      tooltip: 'Copy',
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: p.number));
                        _say('Number copied.');
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18, color: kOrange),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _addressCard(OrderDetail d) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(d.isPickup ? Icons.store_mall_directory_outlined : Icons.location_on_outlined, color: kOrange),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(d.isPickup ? 'Store pickup' : 'Delivery address',
                      style: const TextStyle(fontWeight: FontWeight.w900, color: kInk)),
                  const SizedBox(height: 3),
                  Text(d.isPickup ? 'You will pick up the order from the store yourself.' : d.address, style: const TextStyle(color: kMuted, height: 1.3)),
                ],
              ),
            ),
            if (d.canEditAddress && d.addresses.isNotEmpty)
              TextButton(onPressed: _busy ? null : _changeAddress, child: const Text('Change')),
          ],
        ),
      ),
    );
  }

  Widget? _actions(OrderDetail d) {
    if (!d.canReorder && !d.canCancel) return null;
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: kBorder)),
        ),
        child: ContentWidth(
          shrinkHeight: true,
          child: Row(
            children: [
              if (d.canCancel) ...[
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB91C1C), side: const BorderSide(color: Color(0xFFFCA5A5))),
                    onPressed: _busy ? null : _cancel,
                    child: const Text('Cancel order'),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              if (d.canReorder)
                Expanded(
                  flex: d.canCancel ? 1 : 2,
                  child: BusyButton(label: 'Order again', icon: Icons.replay_rounded, busy: _busy, onPressed: _reorder),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------- small parts

class _StepRow extends StatelessWidget {
  final OrderTimelineStep step;
  final bool last;
  final bool bad;
  const _StepRow({required this.step, required this.last, required this.bad});

  @override
  Widget build(BuildContext context) {
    final Color color = bad ? const Color(0xFFB91C1C) : (step.done ? kGreen : kBorder);
    final dot = Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: step.done ? color : Colors.white,
        border: Border.all(color: step.current && !bad ? kOrange : color, width: step.current ? 3 : 2),
      ),
      child: step.done ? Icon(bad ? Icons.close_rounded : Icons.check_rounded, size: 15, color: Colors.white) : null,
    );
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 26,
            child: Column(
              children: [
                dot,
                if (!last) Expanded(child: Container(width: 2, color: step.done ? kGreen : kBorder)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(step.label,
                      style: TextStyle(
                          fontWeight: step.current ? FontWeight.w900 : FontWeight.w600,
                          color: step.done || step.current ? kInk : kMuted)),
                  if (step.time != null) Text(dateTimeText(step.time), style: const TextStyle(fontSize: 12.5, color: kMuted)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BillLine extends StatelessWidget {
  final String label;
  final String value;
  final bool big;
  final Color? color;
  const _BillLine(this.label, this.value, {this.big = false, this.color});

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
          Text(value,
              style: TextStyle(fontSize: big ? 18 : 14.5, fontWeight: big ? FontWeight.w900 : FontWeight.w700, color: color ?? kInk)),
        ],
      ),
    );
  }
}

/// Dialog for choosing a cancel reason. Returns the reason (text); null on "Go back".
class _CancelDialog extends StatefulWidget {
  const _CancelDialog();

  @override
  State<_CancelDialog> createState() => _CancelDialogState();
}

class _CancelDialogState extends State<_CancelDialog> {
  static const List<String> _reasons = [
    'Ordered by mistake',
    'Wrong address',
    'Cannot wait',
    'Did not like the price',
    'Other reason',
  ];
  String _picked = _reasons.first;
  final TextEditingController _other = TextEditingController();

  @override
  void dispose() {
    _other.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final other = _picked == _reasons.last;
    return AlertDialog(
      title: const Text('Cancel order?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Tell us why:', style: TextStyle(color: kMuted)),
            for (final r in _reasons)
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _picked = r),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Icon(_picked == r ? Icons.radio_button_checked : Icons.radio_button_off,
                          size: 22, color: _picked == r ? kOrange : kMuted),
                      const SizedBox(width: 10),
                      Expanded(child: Text(r)),
                    ],
                  ),
                ),
              ),
            if (other)
              TextField(
                controller: _other,
                maxLength: 150,
                maxLines: 2,
                decoration: const InputDecoration(hintText: 'Enter a reason (optional)'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Go back')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB91C1C), minimumSize: const Size(120, 44)),
          onPressed: () {
            final text = other && _other.text.trim().isNotEmpty ? _other.text.trim() : _picked;
            Navigator.pop(context, text);
          },
          child: const Text('Cancel order'),
        ),
      ],
    );
  }
}

/// Sheet for choosing the order's delivery address (the customer's saved addresses).
class _AddressSheet extends StatefulWidget {
  final List<CheckoutAddress> addresses;
  final String current;
  const _AddressSheet({required this.addresses, required this.current});

  @override
  State<_AddressSheet> createState() => _AddressSheetState();
}

class _AddressSheetState extends State<_AddressSheet> {
  int? _picked;

  @override
  Widget build(BuildContext context) {
    final list = widget.addresses;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Choose delivery address', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: kInk)),
            const SizedBox(height: 4),
            const Text('You can change it only before the store accepts the order.', style: TextStyle(color: kMuted)),
            const SizedBox(height: 10),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final a in list)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => setState(() => _picked = a.id),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Icon(_picked == a.id ? Icons.radio_button_checked : Icons.radio_button_off,
                                  color: _picked == a.id ? kOrange : kMuted),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('${a.typeLabel}  •  ${a.fullName}', style: const TextStyle(fontWeight: FontWeight.w800)),
                                    Text(a.fullAddress, style: const TextStyle(color: kMuted)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _picked == null ? null : () => Navigator.pop(context, list.firstWhere((a) => a.id == _picked)),
              child: const Text('Use this address'),
            ),
          ],
        ),
      ),
    );
  }
}
