import 'dart:async';

import 'package:flutter/material.dart';

import '../models/notifications.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/skeleton.dart';
import 'login.dart';
import 'offers_screen.dart';
import 'order_detail.dart';
import 'settings_screen.dart';

/// Notifications inbox (Phase C16): push history. Newest first, a dot on unread ones, tapping opens the related order / offers.
/// Pull-to-refresh, skeleton, error + retry, empty state, next page on scroll. Guests get a login prompt.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final ScrollController _scroll = ScrollController();
  List<NotificationItem> _items = [];
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _moreFailed = false;
  ApiException? _error;
  int _seq = 0;
  int _seenVersion = -1; // AppState.notificationsVersion

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && AppScope.read(context).loggedIn) _load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final st = AppScope.of(context);
    if (_seenVersion == -1) {
      _seenVersion = st.notificationsVersion;
    } else if (st.notificationsVersion != _seenVersion) {
      _seenVersion = st.notificationsVersion;
      if (st.loggedIn) _load(silent: true); // a new push arrived: refresh the list quietly
    }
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

  /// `silent`: keep showing the old list (pull-to-refresh / new push), no skeleton.
  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent && _items.isEmpty) setState(() => _loading = true);
    NotificationListData? fresh;
    ApiException? err;
    try {
      fresh = await Api.notifications();
    } on ApiException catch (e) {
      err = e;
    } catch (_) {
      err = ApiException('Something went wrong. Please try again.', 0);
    }
    if (!mounted || seq != _seq) return;
    if (fresh != null) AppScope.read(context).setUnread(fresh.unreadCount);
    setState(() {
      _loading = false;
      if (fresh != null) {
        _items = fresh.items;
        _page = fresh.page;
        _hasMore = fresh.hasMore;
        _error = null;
        _moreFailed = false;
      } else if (_items.isEmpty) {
        _error = err; // if a list already exists keep the old one (the quiet refresh failed)
      } else if (!silent) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(err?.message ?? 'Could not refresh.')));
      }
    });
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore || _error != null) return;
    final seq = _seq;
    setState(() {
      _loadingMore = true;
      _moreFailed = false;
    });
    try {
      final next = await Api.notifications(page: _page + 1);
      if (!mounted || seq != _seq) return;
      final have = _items.map((e) => e.id).toSet();
      setState(() {
        _items = [..._items, ...next.items.where((e) => !have.contains(e.id))];
        _page = next.page;
        _hasMore = next.hasMore;
        _loadingMore = false;
      });
      AppScope.read(context).setUnread(next.unreadCount);
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loadingMore = false;
        _moreFailed = true;
      });
    }
  }

  Future<void> _markAll() async {
    final st = AppScope.read(context);
    final before = _items;
    setState(() => _items = _items.map((e) => e.isRead ? e : e.asRead()).toList());
    st.setUnread(0);
    try {
      await Api.markAllNotificationsRead();
    } catch (e) {
      if (!mounted) return;
      setState(() => _items = before);
      unawaited(st.refreshUnread());
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e is ApiException ? e.message : 'Could not mark as read.')));
    }
  }

  Future<void> _open(NotificationItem n) async {
    final st = AppScope.read(context);
    if (!n.isRead) {
      setState(() => _items = _items.map((e) => e.id == n.id ? e.asRead() : e).toList());
      st.setUnread(st.unreadNotifications - 1);
      unawaited(Api.markNotificationsRead([n.id]).then(st.setUnread).catchError((_) {})); // if it fails, it will be fine next time
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (n.hasOrder) {
      await nav.push<void>(MaterialPageRoute<void>(
          builder: (_) => OrderDetailScreen(orderId: n.orderId, orderNo: n.orderNo)));
    } else if (n.isOffer) {
      await nav.push<void>(MaterialPageRoute<void>(builder: (_) => const OffersScreen()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    if (!state.loggedIn) {
      return Scaffold(
        appBar: AppBar(title: const Text('Notifications')),
        body: EmptyState(
          icon: Icons.notifications_none_rounded,
          title: 'Log in',
          message: 'Log in to your account to see your notifications.',
          action: FilledButton(
            onPressed: () => Navigator.of(context)
                .push<bool>(MaterialPageRoute<bool>(builder: (_) => const LoginScreen())),
            child: const Text('Log in'),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          if (state.unreadNotifications > 0 && _items.isNotEmpty)
            IconButton(
              tooltip: 'Mark all as read',
              onPressed: _markAll,
              icon: const Icon(Icons.done_all_rounded),
            ),
          IconButton(
            tooltip: 'Notification settings',
            onPressed: () => Navigator.of(context)
                .push<void>(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(color: kOrange, onRefresh: () => _load(silent: true), child: _body()),
    );
  }

  Widget _body() {
    if (_loading && _items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: const [ContentWidth(child: SkeletonList(count: 6, height: 76))],
      );
    }
    if (_error != null && _items.isEmpty) {
      return EmptyState(
        icon: _error!.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: _error!.isNetwork ? 'No internet connection' : 'Could not load notifications',
        message: _error!.message,
        action: FilledButton.icon(
          onPressed: () => _load(),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Try again'),
        ),
      );
    }
    if (_items.isEmpty) {
      return const EmptyState(
        icon: Icons.notifications_none_rounded,
        title: 'No notifications yet',
        message: 'You will be notified here when an order status changes or a new offer arrives.',
      );
    }
    return ListView.separated(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: _items.length + (_hasMore || _loadingMore || _moreFailed ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        if (i >= _items.length) return _footer();
        return ContentWidth(child: _NotificationTile(item: _items[i], onTap: () => _open(_items[i])));
      },
    );
  }

  Widget _footer() {
    if (_moreFailed) {
      return Center(
        child: TextButton.icon(
          onPressed: _loadMore,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Could not load more - try again'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5))),
    );
  }
}

/// Icon + color by notification type.
({IconData icon, Color color}) _look(String kind) {
  switch (kind) {
    case 'order_accepted':
      return (icon: Icons.check_circle_rounded, color: kGreen);
    case 'order_ready':
      return (icon: Icons.inventory_2_rounded, color: kOrange);
    case 'rider_assigned':
      return (icon: Icons.two_wheeler_rounded, color: kOrange);
    case 'order_on_the_way':
      return (icon: Icons.delivery_dining_rounded, color: kOrange);
    case 'order_delivered':
      return (icon: Icons.celebration_rounded, color: kGreen);
    case 'order_rejected':
    case 'order_cancelled':
      return (icon: Icons.cancel_rounded, color: Colors.red.shade600);
    case 'offer':
      return (icon: Icons.local_offer_rounded, color: kOrangeDark);
    default:
      return (icon: Icons.notifications_rounded, color: kMuted);
  }
}

class _NotificationTile extends StatelessWidget {
  final NotificationItem item;
  final VoidCallback onTap;
  const _NotificationTile({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final look = _look(item.kind);
    final unread = !item.isRead;
    final time = dateTimeText(item.createdAt);
    return Material(
      color: unread ? kOrangeSoft : Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: unread ? const Color(0xFFFAD2B8) : kBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: look.color.withValues(alpha: 0.12),
                child: Icon(look.icon, color: look.color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontWeight: unread ? FontWeight.w900 : FontWeight.w700, color: kInk, height: 1.25)),
                        ),
                        if (unread)
                          Container(
                            margin: const EdgeInsets.only(left: 8, top: 4),
                            width: 10,
                            height: 10,
                            decoration: const BoxDecoration(color: kOrange, shape: BoxShape.circle),
                          ),
                      ],
                    ),
                    if (item.body.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(item.body,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: kMuted, height: 1.3)),
                    ],
                    if (time.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(time, style: const TextStyle(color: kMuted, fontSize: 12)),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
