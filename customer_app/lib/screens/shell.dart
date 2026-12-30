import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_state.dart';
import '../services/push.dart';
import '../services/update_checker.dart';
import '../theme.dart';
import '../utils.dart' show kAppName;
import '../widgets/app_logo.dart';
import '../widgets/in_app_banner.dart';
import '../widgets/offline_banner.dart';
import '../widgets/whatsapp_button.dart';
import 'account_tab.dart';
import 'cart_tab.dart';
import 'home_tab.dart';
import 'notification_permission.dart';
import 'notifications_screen.dart';
import 'order_detail.dart';
import 'orders_tab.dart';
import 'stores_tab.dart';
import 'package:app_links/app_links.dart';
import '../services/deep_links.dart';
import 'product_detail.dart';
import 'store_detail.dart';

/// Main screen of the app: 5 tabs (Home, Stores, Cart, Orders, Account).
/// Guests (not logged in) can see all tabs too; login is only asked for at places like checkout / orders / account.
/// The Home, Stores (C5), Cart (C7), Orders (C9) and Account tabs are filled in.
/// Phase C11: push (in-app banner, notification tap -> Order Detail, permission screen) is wired in here.
/// Phase C16: a bell in every tab's app bar (when logged in) - badge for unread notifications, tap opens the inbox.
class CustomerShell extends StatefulWidget {
  const CustomerShell({super.key});

  @override
  State<CustomerShell> createState() => _CustomerShellState();
}

class _CustomerShellState extends State<CustomerShell> with WidgetsBindingObserver {
  StreamSubscription<AppEvent>? _sub;
  AppState? _state;
  PushTarget? _pendingOpen; // tapped, but the customer has not loaded yet
  bool _permChecked = false;
  StreamSubscription<Uri>? _links; // shared store / product links

  static const _titles = ['Home', 'Stores', 'Cart', 'Orders', 'Account'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Push: banner if the app is open, correct screen on notification tap (all three states: closed / background / open)
    Push.onMessage = _onPushMessage;
    Push.onOpen = _openTarget;
    _pendingOpen = Push.takePendingOpen();
    // A tapped store / product link (also the one that started the app)
    _links = AppLinks().uriLinkStream.listen(
          _openLink,
          onError: (Object e) => debugPrint('Link error: $e'),
        );
    // New version on Google Play? (a short delay so the splash has finished fading out)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (mounted) unawaited(UpdateChecker.auto(context));
      });
    });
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
    _links?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // App is back in the foreground: refresh order screens + push token to the server (so it gets through if the internet was off)
    if (s == AppLifecycleState.resumed && mounted) {
      unawaited(UpdateChecker.auto(context)); // (not more often than every 20 minutes)
      final st = AppScope.read(context);
      if (st.loggedIn) {
        st.ordersChanged();
        unawaited(Push.sync());
        unawaited(st.refreshUnread()); // bell badge
      }
    }
  }

  // ------------------------------------------------------------------ push

  /// State changed: open the pending tap target, and show the notification permission screen once right after login.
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

  /// App is open and a push arrived: refresh order screens + in-app banner (no banner if the offers channel is off).
  Future<void> _onPushMessage(PushTarget t) async {
    if (!mounted) return;
    if (t.isUpdate) {
      unawaited(UpdateChecker.auto(context, force: true));
      return;
    }
    final st = AppScope.read(context);
    if (!st.loggedIn) return;
    st.ordersChanged();
    st.notificationArrived(); // new inbox entry: bell badge + refresh the open inbox
    if (t.isOffer && !await Push.channelOn(Push.offersChannel)) return; // the customer turned Offers off
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    InAppBanner.show(
      context,
      title: t.title.isEmpty ? (t.hasOrder ? 'New order update' : 'New alert') : t.title,
      body: t.body,
      highlight: !t.isOffer,
      onTap: () => _openTarget(t),
    );
  }

  /// Tap on a notification / banner: open order detail (or Home).
  void _openTarget(PushTarget t) {
    if (!mounted) return;
    if (t.isUpdate) {
      unawaited(UpdateChecker.auto(context, force: true));
      return;
    }
    final st = AppScope.read(context);
    if (st.sessionLoading) {
      _pendingOpen = t; // the customer is still loading: it will open as soon as it loads
      return;
    }
    if (!st.loggedIn) return; // logged out / guest: nothing to open
    InAppBanner.hide();
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst); // close any detail / sheet that is already open
    if (t.hasOrder) {
      st.goTab(3);
      st.ordersChanged(); // refresh the list too
      unawaited(nav.push<void>(
        MaterialPageRoute<void>(builder: (_) => OrderDetailScreen(orderId: t.orderId, orderNo: t.orderNo)),
      ));
    } else {
      st.goTab(0);
    }
  }

  // ------------------------------------------------------------------ links

  void _openLink(Uri uri) {
    final link = DeepLink.parse(uri);
    if (link == null) return;
    // after the first frame, so the link that started the app can also be opened
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final nav = Navigator.of(context);
      final id = link.id;
      if (id == null) {
        nav.popUntil((r) => r.isFirst);
        AppScope.read(context).goTab(1); // the store list
        return;
      }
      unawaited(nav.push<void>(MaterialPageRoute<void>(
        builder: (_) => link.isStore ? StoreDetailScreen(storeId: id) : ProductDetailScreen(productId: id),
      )));
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Once after login: a clear notification permission screen (Android 13+). It does not come back after "Later".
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
      // If not on Home, Back goes to the Home tab first, then closes the app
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
        // Hidden on the Cart tab so it never covers the checkout button
        floatingActionButton: tab == 2 ? null : const WhatsappButton(),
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

/// Cart tab icon; shows a badge when there are items.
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

/// App bar bell; shows a badge when there are unread notifications.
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
