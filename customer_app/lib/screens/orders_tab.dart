import 'dart:async';

import 'package:flutter/material.dart';

import '../models/orders.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/order_card.dart';
import '../widgets/skeleton.dart';
import 'login.dart';
import 'order_detail.dart';

/// Ek tab (Chal rahe / Purane) ki list ki halat.
class _Pane {
  List<OrderRow> items = [];
  int page = 1;
  bool hasMore = false;
  bool loading = false; // pehla page aa raha hai (skeleton)
  bool loadingMore = false;
  bool moreFailed = false;
  bool loaded = false;
  ApiException? error;
  int seq = 0; // purane (der se aaye) jawab ignore karne ke liye
}

/// Orders tab (Phase C9): Chal rahe / Purane, order card, neeche scroll par agla page, pull-to-refresh,
/// skeleton, error + retry, net band par aakhri save kiya hua pehla page.
/// Tab khulte hi taza ho jata hai; khula rahe to chal rahe orders har 30 second mein khud taza hote hain.
class OrdersTab extends StatefulWidget {
  const OrdersTab({super.key});

  @override
  State<OrdersTab> createState() => _OrdersTabState();
}

class _OrdersTabState extends State<OrdersTab> {
  static const int _tabIndex = 3; // shell mein Orders ka number
  static const Duration _poll = Duration(seconds: 30);

  final Map<String, _Pane> _panes = {'active': _Pane(), 'past': _Pane()};
  final Map<String, ScrollController> _scrolls = {};
  String _tab = 'active';
  int _activeCount = 0;
  int _pastCount = 0;
  bool _wasVisible = false;
  bool _wasLoggedIn = false;
  int _seenVersion = 0; // AppState.ordersVersion (push aane par barhta hai)
  Timer? _timer;

  _Pane get _pane => _panes[_tab]!;

  @override
  void initState() {
    super.initState();
    for (final t in _panes.keys) {
      _scrolls[t] = ScrollController()..addListener(() => _onScroll(t));
    }
    _timer = Timer.periodic(_poll, (_) {
      if (mounted && _wasVisible && _wasLoggedIn) _load(_tab, silent: true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final st = AppScope.of(context);
    final visible = st.tab == _tabIndex;
    final loggedIn = st.loggedIn;
    final justShown = visible && !_wasVisible;
    final justLoggedIn = loggedIn && !_wasLoggedIn;
    final loggedOut = !loggedIn && _wasLoggedIn;
    final versionChanged = st.ordersVersion != _seenVersion;
    _seenVersion = st.ordersVersion;
    _wasVisible = visible;
    _wasLoggedIn = loggedIn;
    if (loggedOut) {
      _reset();
    } else if (loggedIn && (justShown || (visible && justLoggedIn))) {
      final silent = _pane.items.isNotEmpty;
      // build ke dauran setState na ho: frame ke baad load
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(_tab, silent: silent);
      });
    } else if (loggedIn && versionChanged) {
      // push aayi / app wapas khuli: chal rahe (aur khule hue purane) orders chupke se taza
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _load('active', silent: true);
        if (_panes['past']!.loaded) _load('past', silent: true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final c in _scrolls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _reset() {
    for (final p in _panes.values) {
      p.seq++;
    }
    _panes['active'] = _Pane();
    _panes['past'] = _Pane();
    _activeCount = 0;
    _pastCount = 0;
    _tab = 'active';
  }

  void _onScroll(String tab) {
    final c = _scrolls[tab]!;
    if (c.hasClients && c.position.pixels >= c.position.maxScrollExtent - 360) _loadMore(tab);
  }

  Future<void> _load(String tab, {bool silent = false}) async {
    final p = _panes[tab]!;
    final seq = ++p.seq;
    if (!mounted) return;
    setState(() {
      p.loadingMore = false;
      if (!silent || p.items.isEmpty) {
        p.loading = true;
        p.error = null;
      }
    });
    try {
      final r = await Api.orders(tab);
      if (!mounted || seq != p.seq) return;
      setState(() {
        p.items = r.orders;
        p.page = 1;
        p.hasMore = r.hasMore;
        p.loading = false;
        p.loaded = true;
        p.moreFailed = false;
        p.error = null;
        _activeCount = r.activeCount;
        _pastCount = r.pastCount;
      });
    } on ApiException catch (e) {
      if (!mounted || seq != p.seq) return;
      if (e.authExpired) {
        setState(() => p.loading = false);
        return;
      }
      OrderListData? cached;
      if (p.items.isEmpty) {
        cached = await Api.cachedOrders(tab);
        if (!mounted || seq != p.seq) return;
      }
      setState(() {
        p.loading = false;
        if (cached != null) {
          p.items = cached.orders;
          p.page = 1;
          p.hasMore = cached.hasMore;
          p.loaded = true;
          _activeCount = cached.activeCount;
          _pastCount = cached.pastCount;
          p.error = null;
        } else if (p.items.isEmpty) {
          p.error = e;
        }
      });
    } catch (_) {
      if (!mounted || seq != p.seq) return;
      setState(() {
        p.loading = false;
        if (p.items.isEmpty) p.error = ApiException('Orders nahi aa sakay. Dobara koshish karein.', 0, code: 'network');
      });
    }
  }

  Future<void> _loadMore(String tab) async {
    final p = _panes[tab]!;
    if (!p.hasMore || p.loadingMore || p.loading) return;
    final seq = p.seq;
    setState(() {
      p.loadingMore = true;
      p.moreFailed = false;
    });
    try {
      final r = await Api.orders(tab, page: p.page + 1);
      if (!mounted || seq != p.seq) return;
      setState(() {
        final seen = p.items.map((o) => o.id).toSet();
        p.items = [...p.items, ...r.orders.where((o) => !seen.contains(o.id))];
        p.page += 1;
        p.hasMore = r.hasMore;
        p.loadingMore = false;
      });
    } catch (_) {
      if (!mounted || seq != p.seq) return;
      setState(() {
        p.loadingMore = false;
        p.moreFailed = true;
      });
    }
  }

  void _switchTab(String tab) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    final p = _panes[tab]!;
    if (!p.loaded && !p.loading) {
      _load(tab);
    } else {
      _load(tab, silent: true);
    }
  }

  Future<void> _open(OrderRow o) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => OrderDetailScreen(orderId: o.id, orderNo: o.orderNo)),
    );
    if (!mounted) return;
    if (changed == true) {
      _load('active', silent: true);
      if (_panes['past']!.loaded) _load('past', silent: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    if (!state.loggedIn) {
      return EmptyState(
        icon: Icons.receipt_long_outlined,
        title: 'Apne orders dekhein',
        message: 'Orders dekhne aur track karne ke liye login karein.',
        action: FilledButton(
          onPressed: () => ensureLoggedIn(context),
          child: const Text('Login karein'),
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: ContentWidth(
            child: Row(
              children: [
                Expanded(child: _Seg(label: 'Chal rahe', count: _activeCount, selected: _tab == 'active', onTap: () => _switchTab('active'))),
                const SizedBox(width: 10),
                Expanded(child: _Seg(label: 'Purane', count: _pastCount, selected: _tab == 'past', onTap: () => _switchTab('past'))),
              ],
            ),
          ),
        ),
        Expanded(child: _body(state)),
      ],
    );
  }

  Widget _body(AppState state) {
    final p = _pane;
    if (p.loading && p.items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(14, 6, 14, 0),
        child: ContentWidth(child: SingleChildScrollView(physics: NeverScrollableScrollPhysics(), child: SkeletonList(count: 4, height: 128))),
      );
    }
    if (p.error != null && p.items.isEmpty) {
      return EmptyState(
        icon: p.error!.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: p.error!.isNetwork ? 'Internet nahi hai' : 'Orders nahi khul sakay',
        message: p.error!.message,
        action: FilledButton(onPressed: () => _load(_tab), child: const Text('Dobara koshish karein')),
      );
    }
    if (p.items.isEmpty) {
      final active = _tab == 'active';
      return RefreshIndicator(
        color: kOrange,
        onRefresh: () => _load(_tab, silent: true),
        child: EmptyState(
          icon: Icons.receipt_long_outlined,
          title: active ? 'Koi order chal nahi raha' : 'Abhi koi purana order nahi',
          message: active ? 'Naya order dein, yahan live status nazar aayega.' : 'Deliver ya cancel hue orders yahan milenge.',
          action: active
              ? FilledButton(onPressed: () => state.goTab(0), child: const Text('Shopping shuru karein'))
              : null,
        ),
      );
    }
    final footer = p.loadingMore || p.moreFailed;
    return RefreshIndicator(
      color: kOrange,
      onRefresh: () => _load(_tab, silent: true),
      child: ContentWidth(
        child: ListView.separated(
          key: PageStorageKey<String>('orders_$_tab'),
          controller: _scrolls[_tab],
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 20),
          itemCount: p.items.length + (footer ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (context, i) {
            if (i >= p.items.length) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Center(
                  child: p.moreFailed
                      ? TextButton(onPressed: () => _loadMore(_tab), child: const Text('Aur orders load karein'))
                      : const SizedBox(height: 22, width: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
                ),
              );
            }
            final o = p.items[i];
            return OrderCard(order: o, onTap: () => _open(o));
          },
        ),
      ),
    );
  }
}

/// Do hisson wala selector ka ek hissa: "Chal rahe (2)".
class _Seg extends StatelessWidget {
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  const _Seg({required this.label, required this.count, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? kOrange : Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected ? kOrange : kBorder),
          ),
          child: Text(
            count > 0 ? '$label ($count)' : label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w800, color: selected ? Colors.white : kInk),
          ),
        ),
      ),
    );
  }
}
