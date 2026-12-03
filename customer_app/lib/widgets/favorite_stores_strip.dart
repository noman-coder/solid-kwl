import 'package:flutter/material.dart';

import '../models/home.dart';
import '../screens/favorites_screen.dart';
import '../screens/store_detail.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import 'net_image.dart';
import 'section_header.dart';

/// Home par 'Pasandida stores' ki patti (Phase C12). Sirf login customer ko, aur sirf jab koi pasandida store ho.
/// Khud load hoti hai; kuch bhi fail ho to chupchap gayab (Home ko kabhi kharab nahi karti).
/// `refreshToken` badalne (Home ka pull-to-refresh) ya pasandida stores badalne par dobara load hoti hai.
class FavoriteStoresStrip extends StatefulWidget {
  final int refreshToken;
  const FavoriteStoresStrip({super.key, required this.refreshToken});

  @override
  State<FavoriteStoresStrip> createState() => _FavoriteStoresStripState();
}

class _FavoriteStoresStripState extends State<FavoriteStoresStrip> {
  List<StoreCard> _stores = [];
  String _key = '';
  int _seq = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _check();
  }

  @override
  void didUpdateWidget(covariant FavoriteStoresStrip old) {
    super.didUpdateWidget(old);
    _check();
  }

  void _check() {
    final st = AppScope.of(context);
    if (!st.loggedIn) {
      _key = '';
      if (_stores.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _stores = []);
        });
      }
      return;
    }
    final key = '${st.customer?.id}|${st.favorites.storesKey}|${widget.refreshToken}';
    if (key == _key) return;
    _key = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    final seq = ++_seq;
    try {
      final r = await Api.favoriteStores();
      if (!mounted || seq != _seq) return;
      setState(() => _stores = r.stores);
    } catch (_) {
      // purani patti rehne do (ya khali): Home par koi error nahi dikhana
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    if (!state.loggedIn || _stores.isEmpty) return const SizedBox.shrink();
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.3).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Pasandida stores',
          action: 'Sab dekhein',
          onAction: () => Navigator.of(context)
              .push<void>(MaterialPageRoute<void>(builder: (_) => const FavoritesScreen(initialTab: 1))),
        ),
        SizedBox(
          height: 92 + 40 * scale,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _stores.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) => _StripItem(store: _stores[i]),
          ),
        ),
      ],
    );
  }
}

class _StripItem extends StatelessWidget {
  final StoreCard store;
  const _StripItem({required this.store});

  @override
  Widget build(BuildContext context) {
    final st = store;
    final closed = !st.isOpen;
    return SizedBox(
      width: 84,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => openStore(context, st.id, preview: st),
        child: Column(
          children: [
            Opacity(
              opacity: closed ? 0.5 : 1,
              child: NetImage(path: st.logo, width: 64, height: 64, radius: 18, fallbackIcon: Icons.storefront_rounded),
            ),
            const SizedBox(height: 6),
            Text(st.name,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.2, color: closed ? kMuted : kInk)),
            if (closed)
              Text('Band', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.red.shade700)),
          ],
        ),
      ),
    );
  }
}
