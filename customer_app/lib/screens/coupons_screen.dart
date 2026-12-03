import 'package:flutter/material.dart';

import '../models/coupons.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/content_width.dart';
import '../widgets/coupon_tile.dart';
import '../widgets/empty_state.dart';
import '../widgets/skeleton.dart';
import 'login.dart';
import 'order_detail.dart';

/// Mere coupons (Phase C13): teen tab - Available / Used / Expired. Account aur Home se khulta hai.
/// Pull-to-refresh, skeleton, error + retry, khali halat, scroll par agla page. Guest ko login ka prompt.
class CouponsScreen extends StatefulWidget {
  const CouponsScreen({super.key});

  @override
  State<CouponsScreen> createState() => _CouponsScreenState();
}

class _CouponsScreenState extends State<CouponsScreen> {
  final ValueNotifier<Map<String, int>> _counts = ValueNotifier<Map<String, int>>(const {});

  @override
  void dispose() {
    _counts.dispose();
    super.dispose();
  }

  String _title(String name, Map<String, int> c, String key) {
    final n = c[key];
    return n == null ? name : '$name ($n)';
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    if (!state.loggedIn) {
      return Scaffold(
        appBar: AppBar(title: const Text('Mere coupons')),
        body: EmptyState(
          icon: Icons.local_offer_outlined,
          title: 'Login karein',
          message: 'Apne coupons dekhne ke liye account mein login karein.',
          action: FilledButton(
            onPressed: () => Navigator.of(context)
                .push<bool>(MaterialPageRoute<bool>(builder: (_) => const LoginScreen())),
            child: const Text('Login'),
          ),
        ),
      );
    }
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Mere coupons'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(kTextTabBarHeight),
            child: ValueListenableBuilder<Map<String, int>>(
              valueListenable: _counts,
              builder: (_, c, __) => TabBar(
                isScrollable: false,
                labelColor: kOrangeDark,
                indicatorColor: kOrange,
                unselectedLabelColor: kMuted,
                labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                tabs: [
                  Tab(text: _title('Available', c, 'available')),
                  Tab(text: _title('Used', c, 'used')),
                  Tab(text: _title('Expired', c, 'expired')),
                ],
              ),
            ),
          ),
        ),
        body: TabBarView(
          children: [
            for (final t in const ['available', 'used', 'expired'])
              _CouponTab(tab: t, onCounts: (m) => _counts.value = m),
          ],
        ),
      ),
    );
  }
}

class _CouponTab extends StatefulWidget {
  final String tab;
  final void Function(Map<String, int>) onCounts;
  const _CouponTab({required this.tab, required this.onCounts});

  @override
  State<_CouponTab> createState() => _CouponTabState();
}

class _CouponTabState extends State<_CouponTab> with AutomaticKeepAliveClientMixin {
  final ScrollController _scroll = ScrollController();
  List<CouponEntry> _items = [];
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _moreFailed = false;
  ApiException? _error;
  int _seq = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 360) _loadMore();
  }

  /// `silent`: purani list dikhti rahe (pull-to-refresh), skeleton nahi.
  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent && _items.isEmpty) setState(() => _loading = true);
    CouponListData? fresh;
    ApiException? err;
    try {
      fresh = await Api.coupons(widget.tab);
    } on ApiException catch (e) {
      err = e;
    } catch (_) {
      err = ApiException('Kuch masla aa gaya. Dobara koshish karein.', 0);
    }
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      if (fresh != null) {
        _items = fresh.items;
        _page = fresh.page;
        _hasMore = fresh.hasMore;
        _moreFailed = false;
        _error = null;
      } else if (_items.isEmpty) {
        _error = err;
      }
    });
    if (fresh != null) widget.onCounts(fresh.counts);
    if (fresh == null && _items.isNotEmpty && err != null && !err.authExpired) {
      AppScope.read(context).say(err.message);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loading || !_hasMore) return;
    final seq = _seq;
    setState(() {
      _loadingMore = true;
      _moreFailed = false;
    });
    try {
      final d = await Api.coupons(widget.tab, page: _page + 1);
      if (!mounted || seq != _seq) return;
      setState(() {
        _items = [..._items, ...d.items];
        _page = d.page;
        _hasMore = d.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loadingMore = false;
        _moreFailed = true;
      });
    }
  }

  ({IconData icon, String title, String message}) _emptyText() {
    switch (widget.tab) {
      case 'used':
        return (
          icon: Icons.receipt_long_outlined,
          title: 'Abhi koi coupon istemal nahi hua',
          message: 'Order par coupon lagayenge to yahan nazar aayega.',
        );
      case 'expired':
        return (
          icon: Icons.history_toggle_off_rounded,
          title: 'Koi expire coupon nahi',
          message: 'Haal hi mein khatam hone wale coupons yahan dikhte hain.',
        );
      default:
        return (
          icon: Icons.local_offer_outlined,
          title: 'Abhi koi coupon nahi',
          message: 'Naye coupons aate hi yahan dikhenge. Offers bhi dekhna na bhoolein.',
        );
    }
  }

  void _openOrder(CouponEntry c) {
    if (c.orderId <= 0) return;
    Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => OrderDetailScreen(orderId: c.orderId, orderNo: c.orderNo)));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    Widget body;
    if (_loading) {
      body = const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 4, height: 120));
    } else if (_error != null && _items.isEmpty) {
      final e = _error!;
      body = EmptyState(
        icon: e.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: 'Coupons nahi aa sake',
        message: e.message,
        action: FilledButton(onPressed: _load, child: const Text('Dobara koshish karein')),
      );
    } else if (_items.isEmpty) {
      final t = _emptyText();
      body = EmptyState(icon: t.icon, title: t.title, message: t.message);
    } else {
      final isAvailable = widget.tab == 'available';
      final isUsed = widget.tab == 'used';
      body = ListView.builder(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        itemCount: _items.length + 2,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                isAvailable
                    ? 'Code dabayein to copy ho jayega. Checkout par "Mere coupons dekhein" se chunein ya code likhein.'
                    : (isUsed
                        ? 'Order par dabayein to uski tafseel khulegi.'
                        : 'Yeh coupons ab nahi lagte.'),
                style: const TextStyle(color: kMuted, fontSize: 12.5, height: 1.3),
              ),
            );
          }
          if (i == _items.length + 1) return _footer();
          final c = _items[i - 1];
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: CouponTile(
              coupon: c,
              dim: !isAvailable,
              onTap: isUsed && c.orderId > 0 ? () => _openOrder(c) : null,
            ),
          );
        },
      );
    }
    return RefreshIndicator(
      color: kOrange,
      onRefresh: () => _load(silent: true),
      child: ContentWidth(maxWidth: 720, child: body),
    );
  }

  Widget _footer() {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3))),
      );
    }
    if (_moreFailed) {
      return Center(
        child: TextButton.icon(
          onPressed: _loadMore,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Aur coupons nahi aa sake - dobara'),
        ),
      );
    }
    return const SizedBox(height: 8);
  }
}

// ---------------------------------------------------------------- checkout ka coupon picker

/// Checkout par "Mere coupons" dabane par neeche se khulne wali list. Har coupon par bataya jata hai ke is cart par
/// lagta hai ya nahi (aur wajah). "Lagayen" dabane par coupon ka code wapas (null = kuch nahi chuna).
Future<String?> showCouponPicker(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: kBg,
    builder: (_) => const _CouponPickerSheet(),
  );
}

class _CouponPickerSheet extends StatefulWidget {
  const _CouponPickerSheet();

  @override
  State<_CouponPickerSheet> createState() => _CouponPickerSheetState();
}

class _CouponPickerSheetState extends State<_CouponPickerSheet> {
  final ScrollController _scroll = ScrollController();
  List<CouponEntry> _items = [];
  bool _cartEmpty = false;
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels >= _scroll.position.maxScrollExtent - 300) _loadMore();
    });
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await Api.coupons('available', forCart: true);
      if (!mounted) return;
      setState(() {
        _items = d.items;
        _cartEmpty = d.cartEmpty;
        _page = d.page;
        _hasMore = d.hasMore;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = ApiException('Kuch masla aa gaya. Dobara koshish karein.', 0);
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loading || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final d = await Api.coupons('available', page: _page + 1, forCart: true);
      if (!mounted) return;
      setState(() {
        _items = [..._items, ...d.items];
        _page = d.page;
        _hasMore = d.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.78;
    Widget body;
    if (_loading) {
      body = const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 3, height: 120));
    } else if (_error != null) {
      body = EmptyState(
        icon: _error!.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: 'Coupons nahi aa sake',
        message: _error!.message,
        action: FilledButton(onPressed: _load, child: const Text('Dobara koshish karein')),
      );
    } else if (_items.isEmpty) {
      body = const EmptyState(
        icon: Icons.local_offer_outlined,
        title: 'Abhi koi coupon nahi',
        message: 'Code aap ke paas ho to checkout par khud likh sakte hain.',
      );
    } else {
      body = ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        itemCount: _items.length + 1,
        itemBuilder: (context, i) {
          if (i == _items.length) {
            return _loadingMore
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3))),
                  )
                : const SizedBox(height: 4);
          }
          final c = _items[i];
          final canUse = c.usable != false;
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: CouponTile(
              coupon: c,
              dim: !canUse,
              action: FilledButton(
                onPressed: canUse ? () => Navigator.of(context).pop(c.code) : null,
                child: const Text('Lagayen'),
              ),
            ),
          );
        },
      );
    }
    return SizedBox(
      height: height,
      child: ContentWidth(
        maxWidth: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text('Mere coupons',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: kInk)),
            ),
            if (!_loading && _error == null && _items.isNotEmpty && !_cartEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text('Jo coupon is cart par lagta hai woh upar hai.',
                    style: TextStyle(color: kMuted, fontSize: 12.5)),
              ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}
