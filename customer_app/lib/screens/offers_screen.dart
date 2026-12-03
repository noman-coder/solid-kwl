import 'dart:async';

import 'package:flutter/material.dart';

import '../models/coupons.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/cart_actions.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/product_grid_card.dart';
import '../widgets/skeleton.dart';
import 'product_detail.dart';

/// Offers (Phase C13): chal rahe offers ke products, store wise filter, "X% off" badge, khatam hone ka countdown.
/// Guest bhi dekh sakta hai. Pull-to-refresh, skeleton, error + retry, scroll par agla page.
/// Offer khatam ho jaye to list chupke se dobara aati hai (qeemat purani na dikhe).
class OffersScreen extends StatefulWidget {
  /// Kisi ek store ke offers se shuru karna ho to uska id.
  final int? storeId;
  const OffersScreen({super.key, this.storeId});

  @override
  State<OffersScreen> createState() => _OffersScreenState();
}

class _OffersScreenState extends State<OffersScreen> {
  final ScrollController _scroll = ScrollController();
  Timer? _tick;

  List<OfferItem> _items = [];
  List<OfferStore> _stores = [];
  int? _store;
  int _page = 1;
  int _total = 0;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _moreFailed = false;
  bool _refreshing = false;
  ApiException? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _store = widget.storeId;
    _scroll.addListener(_onScroll);
    // Har 30 second countdown ka text taza; offer khatam ho gaya ho to list dobara.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => _onTick());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    final ended = _items.any((o) {
      final l = o.left;
      return l != null && l.inSeconds <= 0;
    });
    if (ended && !_refreshing && !_loading) {
      _refreshing = true;
      _load(silent: true).whenComplete(() => _refreshing = false);
    } else {
      setState(() {});
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 420) _loadMore();
  }

  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    OfferListData? fresh;
    ApiException? err;
    try {
      fresh = await Api.offers(store: _store);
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
        _stores = fresh.stores;
        _page = fresh.page;
        _total = fresh.total;
        _hasMore = fresh.hasMore;
        _moreFailed = false;
        _error = null;
      } else if (_items.isEmpty) {
        _error = err;
      }
    });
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
      final d = await Api.offers(store: _store, page: _page + 1);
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

  void _pickStore(int? id) {
    if (id == _store) return;
    _store = id;
    _items = [];
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _load();
  }

  String? _endsText(OfferItem o) {
    final l = o.left;
    if (l == null) return null;
    if (l.inDays >= 3) return null; // door ka offer: countdown se shor nahi
    return timeLeftText(l);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Offers')),
      body: RefreshIndicator(
        color: kOrange,
        onRefresh: () => _load(silent: true),
        child: ContentWidth(maxWidth: 900, child: _body()),
      ),
    );
  }

  Widget _chips() {
    if (_stores.length < 2 && _store == null) return const SizedBox.shrink();
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: const Text('Sab stores'),
              selected: _store == null,
              onSelected: (_) => _pickStore(null),
              selectedColor: kOrangeSoft,
              labelStyle: TextStyle(
                  fontWeight: FontWeight.w700, color: _store == null ? kOrangeDark : kInk, fontSize: 13),
            ),
          ),
          for (final st in _stores)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text('${st.name} (${st.count})'),
                selected: _store == st.id,
                onSelected: (_) => _pickStore(st.id),
                selectedColor: kOrangeSoft,
                labelStyle: TextStyle(
                    fontWeight: FontWeight.w700, color: _store == st.id ? kOrangeDark : kInk, fontSize: 13),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading && _items.isEmpty) {
      return LayoutBuilder(builder: (context, c) {
        final m = ProductGridCard.metrics(context, c.maxWidth - 32);
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: SkeletonScope(
            child: Wrap(
              spacing: ProductGridCard.spacing,
              runSpacing: ProductGridCard.spacing,
              children: [
                for (var i = 0; i < m.columns * 3; i++) SkeletonBox(width: m.tileWidth, height: m.extent, radius: 16),
              ],
            ),
          ),
        );
      });
    }
    if (_error != null && _items.isEmpty) {
      final e = _error!;
      return EmptyState(
        icon: e.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: 'Offers nahi aa sake',
        message: e.message,
        action: FilledButton(onPressed: _load, child: const Text('Dobara koshish karein')),
      );
    }
    if (_items.isEmpty) {
      final state = AppScope.read(context);
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _chips()),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 420,
              child: EmptyState(
              icon: Icons.local_offer_outlined,
              title: _store == null ? 'Abhi koi offer nahi' : 'Is store par abhi koi offer nahi',
              message: _store == null
                  ? (Api.area.isNotEmpty
                      ? '${Api.area} mein abhi koi offer nahi chal raha. Baad mein dobara dekhein.'
                      : 'Naye offers aate hi yahan nazar aayenge.')
                  : 'Doosre stores ke offers dekhein.',
              action: _store == null
                  ? FilledButton(
                      onPressed: () {
                        Navigator.of(context).popUntil((r) => r.isFirst);
                        state.openStores();
                      },
                      child: const Text('Stores dekhein'),
                    )
                  : OutlinedButton(onPressed: () => _pickStore(null), child: const Text('Sab stores')),
            ),
            ),
          ),
        ],
      );
    }
    return CustomScrollView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: _chips()),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('$_total offers chal rahe hain',
                style: const TextStyle(color: kMuted, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
          sliver: SliverLayoutBuilder(builder: (context, c) {
            final m = ProductGridCard.metrics(context, c.crossAxisExtent);
            return SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: m.columns,
                mainAxisSpacing: ProductGridCard.spacing,
                crossAxisSpacing: ProductGridCard.spacing,
                mainAxisExtent: m.extent,
              ),
              itemCount: _items.length,
              itemBuilder: (_, i) {
                final o = _items[i];
                return ProductGridCard(
                  item: o.item,
                  endsText: _endsText(o),
                  onTap: () => openProduct(context, o.item.card.id, preview: o.item.card),
                  onAdd: () => addProductToCart(context, card: o.item.card, stock: o.item.stock),
                );
              },
            );
          }),
        ),
        SliverToBoxAdapter(child: _footer()),
      ],
    );
  }

  Widget _footer() {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3))),
      );
    }
    if (_moreFailed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: TextButton.icon(
            onPressed: _loadMore,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Aur offers nahi aa sake - dobara'),
          ),
        ),
      );
    }
    return const SizedBox(height: 28);
  }
}
