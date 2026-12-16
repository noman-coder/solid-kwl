import 'dart:math' show Random;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/checkout.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/net_image.dart';
import '../widgets/notice_card.dart';
import '../widgets/skeleton.dart';
import 'addresses_screen.dart';
import 'coupons_screen.dart';
import 'order_success.dart';
import 'otp.dart';

/// Phase C8-B: checkout. 4 steps: Address -> Delivery -> Payment -> Review (coupon + bill + order).
/// The server does the calculations (`api/customer/checkout/`); the app only displays them. The Place order button is disabled as soon as it is tapped
/// (a double tap does not create two orders), and every attempt reuses the same `idempotency_key` until a response arrives / the network drops:
/// even a retry creates only one order.
class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({super.key});

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  static const List<String> _stepNames = ['Address', 'Delivery', 'Payment', 'Review'];

  CheckoutData? _data;
  ApiException? _loadError;
  bool _loading = true;
  int _step = 0;

  int? _addressId;
  String _delivery = 'standard';
  String _payment = 'cod';
  String _couponCode = '';

  String? _key; // order key: stays the same until the order outcome is known
  bool _placing = false;
  String? _placeError;
  bool _netRetry = false;

  final TextEditingController _couponCtl = TextEditingController();
  bool _couponBusy = false;
  String? _couponError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _couponCtl.dispose();
    super.dispose();
  }

  void _toast(String m) {
    if (mounted) AppScope.read(context).say(m);
  }

  static String _newKey() {
    final r = Random.secure();
    final b = StringBuffer();
    for (var i = 0; i < 16; i++) {
      b.write(r.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return b.toString();
  }

  /// Any selection changed: drop the old key (new intent) and clear the old error.
  void _changed() {
    _key = null;
    _placeError = null;
    _netRetry = false;
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final d = await Api.checkout(deliveryType: _delivery, coupon: _couponCode, addressId: _addressId);
      if (!mounted) return;
      _apply(d);
      setState(() {
        _loading = false;
        _loadError = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.authExpired) {
        Navigator.of(context).maybePop();
        return;
      }
      if (e.code == 'address_not_found') {
        _addressId = null; // the selected address no longer exists: back to default
        if (!silent) return _load();
      }
      setState(() {
        _loading = false;
        if (!silent || _data == null) _loadError = e;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = ApiException('Could not load checkout. Please try again.', 0, code: 'network');
      });
    }
  }

  /// Apply the server response: correct the selections to match the server.
  void _apply(CheckoutData d) {
    _data = d;
    _addressId = d.address?.id;
    _delivery = d.deliverySelected;
    if (!d.methods.any((m) => m.value == _payment)) _payment = d.defaultPayment;
    if (_couponCode.isNotEmpty && !d.coupon.applied) {
      if (d.coupon.error.isNotEmpty) _couponError = d.coupon.error;
      _couponCode = '';
    }
  }

  // ------------------------------------------------------------------ selection

  /// Add / edit addresses (C15). On return, checkout reloads: the new address appears in the list right away.
  Future<void> _manageAddresses() async {
    final changed = await Navigator.of(context)
        .push<bool>(MaterialPageRoute<bool>(builder: (_) => const AddressesScreen()));
    if (changed == true && mounted) {
      _addressId = null; // back to default (the previously selected address may have been removed)
      _changed();
      await _load(silent: true);
    }
  }

  Future<void> _pickAddress(CheckoutAddress a) async {
    if (a.id == _addressId) return;
    setState(() {
      _addressId = a.id;
      _changed();
    });
    await _load(silent: true);
  }

  Future<void> _pickDelivery(DeliveryOption o) async {
    if (o.type == _delivery) return;
    setState(() {
      _delivery = o.type;
      _changed();
    });
    await _load(silent: true);
  }

  void _pickPayment(PaymentMethod m) {
    setState(() {
      _payment = m.value;
      _changed();
    });
  }

  Future<void> _applyCoupon() async {
    final code = _couponCtl.text.trim();
    if (code.isEmpty) {
      setState(() => _couponError = 'Enter a coupon code');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _couponBusy = true;
      _couponError = null;
    });
    try {
      final r = await Api.couponApply(code, deliveryType: _delivery, addressId: _addressId);
      if (!mounted) return;
      _couponCode = r.coupon.code;
      _couponCtl.clear();
      _changed();
      await _load(silent: true);
      if (mounted) _toast(r.message.isEmpty ? 'Coupon applied' : r.message);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _couponError = e.message);
    }
    if (mounted) setState(() => _couponBusy = false);
  }

  /// Apply a coupon chosen from "My coupons" directly (no need to type the code).
  Future<void> _pickCoupon() async {
    final code = await showCouponPicker(context);
    if (!mounted || code == null || code.isEmpty) return;
    _couponCtl.text = code;
    await _applyCoupon();
  }

  Future<void> _removeCoupon() async {
    setState(() {
      _couponCode = '';
      _couponError = null;
      _changed();
    });
    await _load(silent: true);
  }

  // ------------------------------------------------------------------ next / back

  void _next() {
    final d = _data;
    if (d == null) return;
    if (_step == 0 && d.address == null && _delivery != 'pickup') {
      _toast('Please choose a delivery address first.');
      return;
    }
    if (_step < _stepNames.length - 1) {
      HapticFeedback.selectionClick();
      FocusScope.of(context).unfocus();
      setState(() => _step++);
    }
  }

  void _back() {
    if (_step > 0) setState(() => _step--);
  }

  // ------------------------------------------------------------------ place order

  Future<void> _place() async {
    if (_placing) return;
    final d = _data;
    if (d == null) return;
    if (!d.canPlace) {
      _toast(d.message.isNotEmpty ? d.message : 'Please fix your cart and try again.');
      return;
    }
    if (d.otpRequired && !d.otpVerified) {
      final ok = await Navigator.of(context)
          .push<bool>(MaterialPageRoute<bool>(builder: (_) => const OtpScreen()));
      if (ok != true || !mounted) return;
      await _load(silent: true);
      if (!mounted) return;
    }
    final cur = _data ?? d;
    HapticFeedback.mediumImpact();
    setState(() {
      _placing = true;
      _placeError = null;
      _netRetry = false;
    });
    _key ??= _newKey();
    final state = AppScope.read(context);
    try {
      final r = await Api.placeOrder(
        idempotencyKey: _key!,
        addressId: cur.address?.id,
        deliveryType: _delivery,
        paymentMethod: _payment,
        coupon: _couponCode,
        expectedTotal: cur.bill.total,
      );
      _key = null;
      state.cart.refresh(silent: true); // the server emptied the cart
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      await Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(builder: (_) => OrderSuccessScreen(result: r)));
      return;
    } on ApiException catch (e) {
      if (!mounted) return;
      await _onPlaceError(e);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _placeError = 'We could not confirm your order. Tap again - the order will not be placed twice.';
        _netRetry = true;
      });
    }
    if (mounted) setState(() => _placing = false);
  }

  Future<void> _onPlaceError(ApiException e) async {
    if (e.authExpired) {
      Navigator.of(context).maybePop();
      return;
    }
    // Network dropped or server 5xx: the order may have been created. Keep the same key: tapping again returns that same order.
    if (e.isNetwork || e.status >= 500) {
      setState(() {
        _placeError = '${e.message}\nTap again: if the order already went through, it will not be placed twice.';
        _netRetry = true;
      });
      return;
    }
    // The server clearly refused: no order was created, new intent.
    _key = null;
    if (e.code == 'price_changed') {
      final c = e.data['checkout'];
      if (c is Map) {
        setState(() {
          _apply(CheckoutData.fromJson(asMap(c)));
          _placeError = 'Prices have changed. The new total is ${rs(_data!.bill.total)}. Please review and place your order again.';
        });
        return;
      }
    }
    if (e.code == 'duplicate_recent') {
      setState(() => _placeError = e.message);
      AppScope.read(context).cart.refresh(silent: true);
      return;
    }
    setState(() => _placeError = e.message);
    if (const {'cart_invalid', 'out_of_stock', 'empty_cart', 'coupon_invalid'}.contains(e.code)) {
      AppScope.read(context).cart.refresh(silent: true);
      await _load(silent: true);
    }
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return PopScope(
      canPop: _step == 0 && !_placing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_placing) _back();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Checkout')),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(child: _body(d)),
              if (d != null) _BottomBar(
                step: _step,
                last: _stepNames.length - 1,
                total: d.bill.total,
                busy: _placing,
                canPlace: d.canPlace,
                onBack: _placing ? null : _back,
                onNext: _next,
                onPlace: _place,
                retry: _netRetry,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(CheckoutData? d) {
    if (d == null) {
      if (_loadError != null && !_loading) {
        return EmptyState(
          icon: _loadError!.isNetwork ? Icons.wifi_off_rounded : Icons.receipt_long_outlined,
          title: 'Could not load checkout',
          message: _loadError!.message,
          action: FilledButton(onPressed: _load, child: const Text('Try again')),
        );
      }
      return const _CheckoutSkeleton();
    }
    if (d.cart.isEmpty && !_placing) {
      return EmptyState(
        icon: Icons.shopping_cart_outlined,
        title: 'Your cart is empty',
        message: 'Add some items to your cart first.',
        action: FilledButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Go back')),
      );
    }
    return RefreshIndicator(
      color: kOrange,
      onRefresh: () => _load(silent: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          ContentWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _StepHeader(names: _stepNames, current: _step),
                const SizedBox(height: 16),
                if (!d.canPlace && d.message.isNotEmpty && _step == _stepNames.length - 1) ...[
                  NoticeCard(text: d.message, level: NoticeLevel.warn),
                  const SizedBox(height: 12),
                ],
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: KeyedSubtree(key: ValueKey<int>(_step), child: _stepBody(d)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepBody(CheckoutData d) {
    switch (_step) {
      case 0:
        return _AddressStep(data: d, selectedId: _addressId, onPick: _pickAddress, onManage: _manageAddresses);
      case 1:
        return _DeliveryStep(data: d, selected: _delivery, onPick: _pickDelivery);
      case 2:
        return _PaymentStep(data: d, selected: _payment, onPick: _pickPayment, onCopy: _copyNumber);
      default:
        return _ReviewStep(
          data: d,
          payment: _payment,
          couponCtl: _couponCtl,
          couponBusy: _couponBusy,
          couponError: _couponError,
          placeError: _placeError,
          onApplyCoupon: _applyCoupon,
          onPickCoupon: _pickCoupon,
          onRemoveCoupon: _removeCoupon,
          onEdit: (i) => setState(() => _step = i),
        );
    }
  }

  void _copyNumber(String number) {
    Clipboard.setData(ClipboardData(text: number));
    _toast('Number copied.');
  }
}

// ---------------------------------------------------------------- step bar

class _StepHeader extends StatelessWidget {
  final List<String> names;
  final int current;
  const _StepHeader({required this.names, required this.current});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < names.length; i++) ...[
          Expanded(
            child: Column(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  height: 30,
                  width: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i <= current ? kOrange : Colors.white,
                    border: Border.all(color: i <= current ? kOrange : kBorder, width: 1.5),
                  ),
                  alignment: Alignment.center,
                  child: i < current
                      ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
                      : Text('${i + 1}',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                              color: i == current ? Colors.white : kMuted)),
                ),
                const SizedBox(height: 4),
                Text(names[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: i == current ? FontWeight.w800 : FontWeight.w500,
                        color: i == current ? kOrangeDark : kMuted)),
              ],
            ),
          ),
          if (i < names.length - 1)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Container(height: 2, color: i < current ? kOrange : kBorder),
              ),
            ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------- 1) address

class _AddressStep extends StatelessWidget {
  final CheckoutData data;
  final int? selectedId;
  final ValueChanged<CheckoutAddress> onPick;
  final VoidCallback onManage;
  const _AddressStep({required this.data, required this.selectedId, required this.onPick, required this.onManage});

  @override
  Widget build(BuildContext context) {
    final list = data.addresses;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _StepTitle('Where should we deliver?'),
        if (list.isEmpty)
          const NoticeCard(
            level: NoticeLevel.warn,
            text: 'No saved address yet. Tap "Add new address" below.',
          )
        else
          for (final a in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _ChoiceCard(
                selected: a.id == selectedId,
                onTap: () => onPick(a),
                icon: a.type == 'office' ? Icons.business_rounded : Icons.home_rounded,
                title: '${a.typeLabel} - ${a.fullName}',
                lines: [a.fullAddress, if (a.landmark.isNotEmpty) 'Landmark: ${a.landmark}', a.phone],
              ),
            ),
        OutlinedButton.icon(
          onPressed: onManage,
          icon: const Icon(Icons.add_location_alt_outlined),
          label: Text(list.isEmpty ? 'Add new address' : 'Add / edit addresses'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 2) delivery

class _DeliveryStep extends StatelessWidget {
  final CheckoutData data;
  final String selected;
  final ValueChanged<DeliveryOption> onPick;
  const _DeliveryStep({required this.data, required this.selected, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final store = data.cart.store;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _StepTitle('Delivery method'),
        if (store != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text('Order from ${store.name}', style: const TextStyle(color: kMuted, fontWeight: FontWeight.w600)),
          ),
        if (data.options.isEmpty)
          const NoticeCard(text: 'Standard delivery (as set by the store).')
        else
          for (final o in data.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _ChoiceCard(
                selected: o.type == selected,
                onTap: () => onPick(o),
                icon: o.type == 'pickup'
                    ? Icons.storefront_rounded
                    : (o.type == 'express' ? Icons.bolt_rounded : Icons.delivery_dining_rounded),
                title: o.label,
                lines: [if (o.time.isNotEmpty) o.time],
                trailing: o.isFree || o.charges <= 0 ? 'Free' : rs(o.charges),
                trailingColor: o.isFree || o.charges <= 0 ? kGreen : kInk,
              ),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 3) payment

class _PaymentStep extends StatelessWidget {
  final CheckoutData data;
  final String selected;
  final ValueChanged<PaymentMethod> onPick;
  final ValueChanged<String> onCopy;
  const _PaymentStep({required this.data, required this.selected, required this.onPick, required this.onCopy});

  @override
  Widget build(BuildContext context) {
    final methods = data.methods;
    PaymentMethod? sel;
    for (final m in methods) {
      if (m.value == selected) sel = m;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _StepTitle('How would you like to pay?'),
        for (final m in methods)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _ChoiceCard(
              selected: m.value == selected,
              onTap: () => onPick(m),
              icon: m.isCod ? Icons.payments_rounded : Icons.phone_android_rounded,
              title: m.label,
              lines: [if (m.description.isNotEmpty) m.description],
            ),
          ),
        if (sel != null && !sel.isCod && sel.number.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${sel.label} number',
                            style: const TextStyle(color: kMuted, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text(sel.number,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: kInk)),
                        const SizedBox(height: 4),
                        const Text('After placing the order, send the payment to this number.',
                            style: TextStyle(color: kMuted, fontSize: 12.5)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy',
                    onPressed: () => onCopy(sel!.number),
                    icon: const Icon(Icons.copy_rounded, color: kOrange),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 4) review

class _ReviewStep extends StatelessWidget {
  final CheckoutData data;
  final String payment;
  final TextEditingController couponCtl;
  final bool couponBusy;
  final String? couponError;
  final String? placeError;
  final VoidCallback onApplyCoupon;
  final VoidCallback onPickCoupon;
  final VoidCallback onRemoveCoupon;
  final ValueChanged<int> onEdit;

  const _ReviewStep({
    required this.data,
    required this.payment,
    required this.couponCtl,
    required this.couponBusy,
    required this.couponError,
    required this.placeError,
    required this.onApplyCoupon,
    required this.onPickCoupon,
    required this.onRemoveCoupon,
    required this.onEdit,
  });

  String _paymentLabel() {
    for (final m in data.methods) {
      if (m.value == payment) return m.label;
    }
    return 'Cash on Delivery';
  }

  String _deliveryLabel() {
    for (final o in data.options) {
      if (o.type == data.deliverySelected) return o.label;
    }
    return 'Standard Delivery';
  }

  @override
  Widget build(BuildContext context) {
    final cart = data.cart;
    final store = cart.store;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _StepTitle('Review your order'),
        if (placeError != null) ...[
          NoticeCard(text: placeError!, level: NoticeLevel.error),
          const SizedBox(height: 12),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (store != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        const Icon(Icons.storefront_rounded, size: 18, color: kOrange),
                        const SizedBox(width: 6),
                        Expanded(
                            child: Text(store.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w800, color: kInk))),
                      ],
                    ),
                  ),
                for (final l in cart.items)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      children: [
                        NetImage(path: l.image, width: 44, height: 44, radius: 8),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text('${l.name}  x${l.quantity}',
                              maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kInk)),
                        ),
                        const SizedBox(width: 8),
                        Text(rs(l.lineTotal), style: const TextStyle(fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        _InfoRow(
          icon: Icons.location_on_rounded,
          title: data.deliverySelected == 'pickup' ? 'Pick up from store' : (data.address?.fullName ?? 'Address'),
          text: data.deliverySelected == 'pickup' ? '' : (data.address?.fullAddress ?? 'No address selected'),
          onEdit: () => onEdit(0),
        ),
        const SizedBox(height: 8),
        _InfoRow(
          icon: Icons.delivery_dining_rounded,
          title: _deliveryLabel(),
          text: data.deliveryTime,
          onEdit: () => onEdit(1),
        ),
        const SizedBox(height: 8),
        _InfoRow(icon: Icons.payments_rounded, title: _paymentLabel(), text: '', onEdit: () => onEdit(2)),
        const SizedBox(height: 14),
        _CouponBox(
          info: data.coupon,
          controller: couponCtl,
          busy: couponBusy,
          error: couponError,
          onApply: onApplyCoupon,
          onPick: onPickCoupon,
          onRemove: onRemoveCoupon,
        ),
        const SizedBox(height: 14),
        _BillCard(bill: data.bill, coupon: data.coupon),
      ],
    );
  }
}

class _CouponBox extends StatelessWidget {
  final CouponInfo info;
  final TextEditingController controller;
  final bool busy;
  final String? error;
  final VoidCallback onApply;
  final VoidCallback onPick;
  final VoidCallback onRemove;

  const _CouponBox({
    required this.info,
    required this.controller,
    required this.busy,
    required this.error,
    required this.onApply,
    required this.onPick,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    if (info.applied) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: kGreenSoft,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: kGreen.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            const Icon(Icons.local_offer_rounded, color: kGreen),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(info.code, style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                  Text(
                    info.freeDelivery
                        ? 'Free delivery applied'
                        : 'You save ${rs(info.saving)}',
                    style: const TextStyle(color: kGreen, fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ],
              ),
            ),
            TextButton(onPressed: onRemove, child: const Text('Remove')),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                enabled: !busy,
                textCapitalization: TextCapitalization.characters,
                textInputAction: TextInputAction.done,
                inputFormatters: [LengthLimitingTextInputFormatter(30)],
                onSubmitted: (_) => onApply(),
                decoration: const InputDecoration(
                  hintText: 'Coupon code',
                  prefixIcon: Icon(Icons.local_offer_outlined),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 50,
              child: OutlinedButton(
                onPressed: busy ? null : onApply,
                child: busy
                    ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2.2))
                    : const Text('Apply'),
              ),
            ),
          ],
        ),
        if (error != null && error!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text(error!, style: TextStyle(color: Colors.red.shade700, fontSize: 13)),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: busy ? null : onPick,
            icon: const Icon(Icons.local_offer_outlined, size: 18),
            label: const Text('View my coupons'),
          ),
        ),
      ],
    );
  }
}

class _BillCard extends StatelessWidget {
  final CheckoutBill bill;
  final CouponInfo coupon;
  const _BillCard({required this.bill, required this.coupon});

  @override
  Widget build(BuildContext context) {
    final deliveryFree = bill.deliveryPayable <= 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            _BillRow('Items total', rs(bill.subtotal)),
            const SizedBox(height: 8),
            _BillRow('Delivery', deliveryFree ? 'Free' : rs(bill.deliveryFee),
                valueColor: deliveryFree ? kGreen : null),
            if (bill.discount > 0) ...[
              const SizedBox(height: 8),
              _BillRow('Coupon ${coupon.code}', '- ${rs(bill.discount)}', valueColor: kGreen),
            ],
            const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Divider(height: 1)),
            _BillRow('Total', rs(bill.total), big: true),
          ],
        ),
      ),
    );
  }
}

class _BillRow extends StatelessWidget {
  final String label;
  final String value;
  final bool big;
  final Color? valueColor;
  const _BillRow(this.label, this.value, {this.big = false, this.valueColor});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: big ? 18 : 14.5,
      fontWeight: big ? FontWeight.w900 : FontWeight.w600,
      color: valueColor ?? kInk,
    );
    return Row(
      children: [
        Expanded(
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: big ? 17 : 14.5,
                  fontWeight: big ? FontWeight.w800 : FontWeight.w500,
                  color: big ? kInk : kMuted)),
        ),
        const SizedBox(width: 8),
        Text(value, style: style),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String text;
  final VoidCallback onEdit;
  const _InfoRow({required this.icon, required this.title, required this.text, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          children: [
            Icon(icon, color: kOrange, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                  if (text.isNotEmpty)
                    Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted)),
                ],
              ),
            ),
            TextButton(onPressed: onEdit, child: const Text('Change')),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- small widgets

class _StepTitle extends StatelessWidget {
  final String text;
  const _StepTitle(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(text, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: kInk)),
      );
}

/// Radio-style card (for choosing address / delivery / payment).
class _ChoiceCard extends StatelessWidget {
  final bool selected;
  final VoidCallback onTap;
  final IconData icon;
  final String title;
  final List<String> lines;
  final String? trailing;
  final Color? trailingColor;

  const _ChoiceCard({
    required this.selected,
    required this.onTap,
    required this.icon,
    required this.title,
    this.lines = const [],
    this.trailing,
    this.trailingColor,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? kOrangeSoft : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? kOrange : kBorder, width: selected ? 1.8 : 1),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: selected ? kOrange : kMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                  for (final l in lines.where((e) => e.isNotEmpty))
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(l, style: const TextStyle(color: kMuted, fontSize: 13.5)),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              Text(trailing!,
                  style: TextStyle(fontWeight: FontWeight.w800, color: trailingColor ?? kInk)),
            ],
            const SizedBox(width: 8),
            Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: selected ? kOrange : kBorder),
          ],
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  final int step;
  final int last;
  final double total;
  final bool busy;
  final bool canPlace;
  final bool retry;
  final VoidCallback? onBack;
  final VoidCallback onNext;
  final VoidCallback onPlace;

  const _BottomBar({
    required this.step,
    required this.last,
    required this.total,
    required this.busy,
    required this.canPlace,
    required this.retry,
    required this.onBack,
    required this.onNext,
    required this.onPlace,
  });

  @override
  Widget build(BuildContext context) {
    final isLast = step == last;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: kBorder)),
        boxShadow: kSoftShadow,
      ),
      child: ContentWidth(
        child: Row(
          children: [
            if (step > 0) ...[
              OutlinedButton(onPressed: onBack, child: const Icon(Icons.arrow_back_rounded)),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: isLast
                  ? BusyButton(
                      label: retry ? 'Try again - ${rs(total)}' : 'Place order - ${rs(total)}',
                      busy: busy,
                      icon: Icons.check_circle_outline_rounded,
                      onPressed: canPlace ? onPlace : null,
                    )
                  : FilledButton(
                      onPressed: onNext,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                              child: Text('Next - ${rs(total)}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 6),
                          const Icon(Icons.arrow_forward_rounded, size: 20),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CheckoutSkeleton extends StatelessWidget {
  const _CheckoutSkeleton();

  @override
  Widget build(BuildContext context) {
    return const SkeletonScope(
      child: Padding(
        padding: EdgeInsets.all(16),
        child: ContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SkeletonBox(height: 52, radius: 14),
              SizedBox(height: 18),
              SkeletonBox(height: 22, width: 180),
              SizedBox(height: 14),
              SkeletonBox(height: 84, radius: 16),
              SizedBox(height: 10),
              SkeletonBox(height: 84, radius: 16),
            ],
          ),
        ),
      ),
    );
  }
}
