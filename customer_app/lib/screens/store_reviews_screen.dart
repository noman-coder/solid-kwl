import 'package:flutter/material.dart';

import '../models/reviews.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/skeleton.dart';
import '../widgets/stars.dart';

/// Store ke reviews (Phase C14): average, 5..1 sitaron ka hisaab, aur customers ke reviews (naam chhupa hua, vendor ka jawab ke sath).
/// Guest bhi dekh sakta hai. Pull-to-refresh, skeleton, error + retry, khali halat, scroll par agla page.
class StoreReviewsScreen extends StatefulWidget {
  final int storeId;
  final String storeName;
  const StoreReviewsScreen({super.key, required this.storeId, this.storeName = ''});

  @override
  State<StoreReviewsScreen> createState() => _StoreReviewsScreenState();
}

class _StoreReviewsScreenState extends State<StoreReviewsScreen> {
  final ScrollController _scroll = ScrollController();
  StoreReviewsData? _head; // average + bars (pehle page se)
  List<StoreReviewItem> _items = [];
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _moreFailed = false;
  ApiException? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.position.pixels >= _scroll.position.maxScrollExtent - 360) _loadMore();
    });
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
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
    StoreReviewsData? fresh;
    ApiException? err;
    try {
      fresh = await Api.storeReviews(widget.storeId);
    } on ApiException catch (e) {
      err = e;
    } catch (_) {
      err = ApiException('Kuch masla aa gaya. Dobara koshish karein.', 0);
    }
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      if (fresh != null) {
        _head = fresh;
        _items = fresh.items;
        _page = fresh.page;
        _hasMore = fresh.hasMore;
        _moreFailed = false;
        _error = null;
      } else if (_head == null) {
        _error = err;
      }
    });
    if (fresh == null && _head != null && err != null && !err.authExpired) {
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
      final d = await Api.storeReviews(widget.storeId, page: _page + 1);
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

  @override
  Widget build(BuildContext context) {
    final name = _head?.storeName.isNotEmpty == true ? _head!.storeName : widget.storeName;
    return Scaffold(
      appBar: AppBar(title: Text(name.isNotEmpty ? 'Reviews - $name' : 'Reviews')),
      body: RefreshIndicator(
        color: kOrange,
        onRefresh: () => _load(silent: true),
        child: ContentWidth(maxWidth: 720, child: _body()),
      ),
    );
  }

  Widget _body() {
    if (_loading && _head == null) {
      return const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 4, height: 110));
    }
    final e = _error;
    if (e != null && _head == null) {
      return EmptyState(
        icon: e.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: e.status == 404 ? 'Yeh store nahi mila' : 'Reviews nahi aa sake',
        message: e.message,
        action: e.status == 404
            ? FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Wapas'))
            : FilledButton(onPressed: _load, child: const Text('Dobara koshish karein')),
      );
    }
    final h = _head!;
    if (h.ratingCount == 0 && _items.isEmpty) {
      return const EmptyState(
        icon: Icons.star_border_rounded,
        title: 'Abhi koi review nahi',
        message: 'Is store ke pehle customers ki rating yahan nazar aayegi.',
      );
    }
    return ListView.builder(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
      itemCount: _items.length + 2,
      itemBuilder: (context, i) {
        if (i == 0) return _summary(h);
        if (i == _items.length + 1) return _footer();
        return _ReviewTile(item: _items[i - 1]);
      },
    );
  }

  Widget _summary(StoreReviewsData h) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(h.rating == null ? '-' : '${h.rating}',
                  style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w900, color: kInk)),
              StarsView(stars: (h.rating ?? 0).round(), size: 16),
              const SizedBox(height: 2),
              Text('${h.ratingCount} ratings', style: const TextStyle(color: kMuted, fontSize: 12.5)),
            ],
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              children: [
                for (final b in h.bars)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2.5),
                    child: Row(
                      children: [
                        SizedBox(width: 16, child: Text('${b.stars}', style: const TextStyle(fontWeight: FontWeight.w700))),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: b.pct.clamp(0, 100) / 100,
                              minHeight: 8,
                              backgroundColor: kOrangeSoft,
                              color: kStarColor,
                            ),
                          ),
                        ),
                        SizedBox(
                            width: 34,
                            child: Text('${b.count}', textAlign: TextAlign.end, style: const TextStyle(color: kMuted, fontSize: 12.5))),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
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
          label: const Text('Aur reviews nahi aa sake - dobara'),
        ),
      );
    }
    return const SizedBox(height: 8);
  }
}

class _ReviewTile extends StatelessWidget {
  final StoreReviewItem item;
  const _ReviewTile({required this.item});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: kOrangeSoft,
                child: Text(item.name.isNotEmpty ? item.name[0].toUpperCase() : '?',
                    style: const TextStyle(fontWeight: FontWeight.w900, color: kOrangeDark)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                    if (item.date != null)
                      Text(dateTimeText(item.date), style: const TextStyle(color: kMuted, fontSize: 12)),
                  ],
                ),
              ),
              StarsView(stars: item.stars, size: 17),
            ],
          ),
          if (item.comment.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(item.comment, style: const TextStyle(color: kInk, height: 1.3)),
          ],
          if (item.reply.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: kGreenSoft, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Store ka jawab',
                      style: TextStyle(fontWeight: FontWeight.w800, color: kGreen, fontSize: 12.5)),
                  const SizedBox(height: 2),
                  Text(item.reply, style: const TextStyle(color: kInk, height: 1.3)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
