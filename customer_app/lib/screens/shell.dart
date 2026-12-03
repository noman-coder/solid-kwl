import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_state.dart';
import '../services/push.dart';
import '../theme.dart';
import '../utils.dart' show kAppName;
import '../widgets/app_logo.dart';
import '../widgets/in_app_banner.dart';
import '../widgets/offline_banner.dart';
import 'account_tab.dart';
import 'cart_tab.dart';
import 'home_tab.dart';
import 'notification_permission.dart';
import 'notifications_screen.dart';
import 'order_detail.dart';
import 'orders_tab.dart';
import 'stores_tab.dart';

/// App ka main screen: 5 tabs (Home, Stores, Cart, Orders, Account).
/// Guest (bina login) bhi sab tabs dekh sakta hai; login sirf checkout / orders / account jaisi jagah par maanga jata hai.
/// Home, Stores (C5), Cart (C7), Orders (C9) aur Account tab bhare hue hain.
/// Phase C11: push (in-app banner, notification tap -> Order Detail, ijazat ka screen) yahin se judta hai.
/// Phase C16: har tab ke app bar mein bell (login par) - na-parhi notifications ka badge, tap par inbox.
class CustomerShell extends StatefulWidget {
  const CustomerShell({super.key});

  @override
  State<CustomerShell> createState() => _CustomerShellState();
}

class _CustomerShellState extends State<CustomerShell> with WidgetsBindingObserver {
  StreamSubscription<AppEvent>? _sub;
  AppState? _state;
  PushTarget? _pendingOpen; // tap hua par customer abhi load nahi hua
  bool _permChecked = false;

  static const _titles = ['Home', 'Stores', 'Cart', 'Orders', 'Account'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Push: app khuli ho to banner, notification par tap to sahi screen (teeno haalat: band / background / khuli)
    Push.onMessage = _onPushMessage;
    Push.onOpen = _openTarget;
    _pendingOpen = Push.takePendingOpen();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final st = AppScope.of(context);
    if (!identical(st, _state)) {
      _sub?.cancel();
      _state = st;
      _sub = st.events.listen(_toast);
    }
    _afterState(st);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Push.onMessage = null;
    Push.onOpen = null;
    InAppBanner.hide();
    _sub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // App wapas khuli: order screens taza + push token server tak (net band tha to ab pahunch jaye)
    if (s == AppLifecycleState.resumed && mounted) {
      final st = AppScope.read(context);
      if (st.loggedIn) {
        st.ordersChanged();
        unawaited(Push.sync());
        unawaited(st.refreshUnread()); // bell ka badge
      }
    }
  }

  // ------------------------------------------------------------------ push

  /// State badli: tap ka intezar ho to kholo, aur login hote hi ek dafa notification ki ijazat ka screen.
  void _afterState(AppState st) {
    final loggedIn = st.loggedIn;
    if (!loggedIn) {
      _permChecked = false;
      return;
    }
    final pending = _pendingOpen;
    if (pending != null) {
      _pendingOpen = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openTarget(pending));
    }
    if (!_permChecked) {
      _permChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _askNotifications());
    }
  }

  /// App khuli hai aur push aayi: order screens taza + in-app banner (offers channel band ho to banner nahi).
  Future<void> _onPushMessage(PushTarget t) async {
    if (!mounted) return;
    final st = AppScope.read(context);
    if (!st.loggedIn) return;
    st.ordersChanged();
    st.notificationArrived(); // inbox mein nayi entry: bell ka badge + khuli inbox taza
    if (t.isOffer && !await Push.channelOn(Push.offersChannel)) return; // customer ne Offers band kiye hain
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    InAppBanner.show(
      context,
      title: t.title.isEmpty ? (t.hasOrder ? 'Order ka naya update' : 'Naya alert') : t.title,
      body: t.body,
      highlight: !t.isOffer,
      onTap: () => _openTarget(t),
    );
  }

  /// Notification / banner par tap: order detail (ya Home) kholo.
  void _openTarget(PushTarget t) {
    if (!mounted) return;
    final st = AppScope.read(context);
    if (st.sessionLoading) {
      _pendingOpen = t; // customer abhi load ho raha hai: load hote hi khulega
      return;
    }
    if (!st.loggedIn) return; // logout / guest: kholne ko kuch nahi
    InAppBanner.hide();
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst); // pehle se khula detail / sheet band
    if (t.hasOrder) {
      st.goTab(3);
      st.ordersChanged(); // list bhi taza
      unawaited(nav.push<void>(
        MaterialPageRoute<void>(builder: (_) => OrderDetailScreen(orderId: t.orderId, orderNo: t.orderNo)),
      ));
    } else {
      st.goTab(0);
    }
  }

  /// Login ke baad ek dafa: notification ki ijazat ka saaf screen (Android 13+). "Baad mein" par dobara nahi aata.
  Future<void> _askNotifications() async {
    await Push.init();
    if (!mounted || !Push.ready) return;
    if (await Push.notificationsOn()) return;
    final p = await SharedPreferences.getInstance();
    if (p.getBool('notif_prompt_done') == true || !mounted) return;
    await p.setBool('notif_prompt_done', true);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => const NotificationPermissionScreen(),
    ));
  }

  void _toast(AppEvent e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(e.message)));
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tab = state.tab;
    return PopScope(
      // Home par nahi hain to back dabane se pehle Home tab, phir app band
      canPop: tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) state.goTab(0);
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: tab == 0 ? 12 : null,
          title: tab == 0
              ? Row(
                  children: [
                    const AppLogo(size: 32),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(kAppName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w900, color: kOrangeDark)),
                    ),
                  ],
                )
              : Text(_titles[tab]),
          actions: [
            if (state.loggedIn)
              IconButton(
                tooltip: 'Notifications',
                onPressed: () => Navigator.of(context)
                    .push<void>(MaterialPageRoute<void>(builder: (_) => const NotificationsScreen())),
                icon: _BellIcon(count: state.unreadNotifications),
              ),
          ],
        ),
        body: Column(
          children: [
            OfflineBanner(onRetry: state.refreshMe),
            Expanded(
              child: IndexedStack(
                index: tab,
                children: [
                  const HomeTab(),
                  const StoresTab(),
                  const CartTab(),
                  const OrdersTab(),
                  const AccountTab(),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) {
            if (i != tab) HapticFeedback.selectionClick();
            state.goTab(i);
          },
          destinations: [
            const NavigationDestination(
                icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home'),
            const NavigationDestination(
                icon: Icon(Icons.storefront_outlined),
                selectedIcon: Icon(Icons.storefront_rounded),
                label: 'Stores'),
            NavigationDestination(
                icon: _CartIcon(count: state.cartCount, selected: false),
                selectedIcon: _CartIcon(count: state.cartCount, selected: true),
                label: 'Cart'),
            const NavigationDestination(
                icon: Icon(Icons.receipt_long_outlined),
                selectedIcon: Icon(Icons.receipt_long),
                label: 'Orders'),
            const NavigationDestination(
                icon: Icon(Icons.person_outline),
                selectedIcon: Icon(Icons.person_rounded),
                label: 'Account'),
          ],
        ),
      ),
    );
  }
}

/// Cart tab ka icon; items hon to badge.
class _CartIcon extends StatelessWidget {
  final int count;
  final bool selected;
  const _CartIcon({required this.count, required this.selected});

  @override
  Widget build(BuildContext context) {
    final icon = Icon(selected ? Icons.shopping_cart : Icons.shopping_cart_outlined);
    if (count <= 0) return icon;
    return Badge(label: Text(count > 99 ? '99+' : '$count'), child: icon);
  }
}

/// App bar ka bell; na-parhi notifications hon to badge.
class _BellIcon extends StatelessWidget {
  final int count;
  const _BellIcon({required this.count});

  @override
  Widget build(BuildContext context) {
    const icon = Icon(Icons.notifications_none_rounded);
    if (count <= 0) return icon;
    return Badge(label: Text(count > 99 ? '99+' : '$count'), child: icon);
  }
}
