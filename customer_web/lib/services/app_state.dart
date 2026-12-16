import 'dart:async';

import 'package:flutter/material.dart';

import '../models/customer.dart';
import 'api.dart';
import 'cart_controller.dart';
import 'favorites_controller.dart';
import 'push.dart';

/// Short message that the shell shows in a snackbar (login / logout / session ended).
class AppEvent {
  final String message;
  const AppEvent(this.message);
}

/// State of the whole app: who is logged in and which tab is open.
/// A guest (not logged in) can browse the app too; login is only required for places like checkout / account.
class AppState extends ChangeNotifier {
  Customer? customer;

  /// Reading the token / saved customer from the phone (a very short time) - the splash is shown.
  bool booting = true;

  /// Bottom nav tab: 0 Home, 1 Stores, 2 Cart, 3 Orders, 4 Account.
  int tab = 0;

  /// Cart (Phase C7): the logged-in customer's server cart or the guest's local cart. When it changes, AppState also notifies listeners
  /// (the tab badge updates by itself).
  final CartController cart = CartController();

  /// Number of items in the cart (for the tab badge).
  int get cartCount => cart.count;

  /// IDs of favorite products / stores (Phase C12: the heart icon on every card). Empty for guests.
  final FavoritesController favorites = FavoritesController();

  AppState() {
    cart.addListener(notifyListeners);
    favorites.addListener(notifyListeners);
  }

  bool refreshing = false;

  /// Increases when a push arrives / the app is reopened - the Orders tab and an open Order Detail watch it and refresh silently.
  int ordersVersion = 0;

  /// Notification that an order status changed (push or app reopened): the order screens should refresh.
  void ordersChanged() {
    ordersVersion++;
    notifyListeners();
  }

  /// Unread notifications in the inbox (bell badge). 0 for guests / after logout.
  int unreadNotifications = 0;

  /// Increases when a new push arrives - an open Notifications screen watches it and refreshes silently.
  int notificationsVersion = 0;

  /// Unread count from the server (silently; the old count stays if there is no internet).
  Future<void> refreshUnread() async {
    if (Api.token == null) return;
    try {
      final n = await Api.notificationsUnread();
      if (Api.token == null) return; // logged out in the meantime
      setUnread(n);
    } catch (_) {
      // internet / server problem: keep the old badge
    }
  }

  /// Set the count directly (the inbox screen fetched a fresh count from the server).
  void setUnread(int n) {
    final v = n < 0 ? 0 : n;
    if (v == unreadNotifications) return;
    unreadNotifications = v;
    notifyListeners();
  }

  /// A push arrived (the app is open): there is a new inbox entry - refresh the count and the open inbox.
  void notificationArrived() {
    notificationsVersion++;
    notifyListeners();
    unawaited(refreshUnread());
  }

  /// If logged in, enable push / re-register the token (safe to call repeatedly; nothing for guests).
  void _syncPush() {
    if (Api.token != null) unawaited(Push.sync());
  }

  /// Increases when the area / location changes - Home (and Stores / Products in later phases) watch it and reload.
  int areaVersion = 0;

  /// Filter / search sent to the Stores tab (from the Home banner, store type, category or search bar). On every request
  /// `storesRequestVersion` increases; the Stores tab watches it and updates its filters. 'focus': '1' = open the search box.
  Map<String, String> storesRequest = const {};
  int storesRequestVersion = 0;

  /// Chosen area ('' = all areas). Saved on the phone.
  String get area => Api.area;
  bool get areaChosen => Api.areaChosen;

  final StreamController<AppEvent> _events = StreamController<AppEvent>.broadcast();
  Stream<AppEvent> get events => _events.stream;

  bool get loggedIn => Api.token != null && customer != null;

  /// A token exists but the customer data is still loading.
  bool get sessionLoading => Api.token != null && customer == null;

  Future<void> init() async {
    Api.onAuthExpired = _onAuthExpired;
    await Api.load();
    customer = Api.token != null ? Api.cachedCustomer : null;
    booting = false;
    notifyListeners();
    unawaited(cart.init());
    if (Api.token != null) {
      unawaited(refreshMe());
      unawaited(favorites.refresh());
      unawaited(refreshUnread());
    }
    _syncPush();
  }

  /// Fresh customer from the server. Without internet, the old (saved on the phone) one stays visible.
  Future<void> refreshMe() async {
    if (Api.token == null || refreshing) return;
    refreshing = true;
    notifyListeners();
    try {
      final r = await Api.me();
      customer = r.customer;
      _syncPush(); // internet is back: if the token did not reach the server earlier, it gets there now
    } on ApiException {
      // on authExpired, _onAuthExpired has already run; on an internet problem keep the old data
    } catch (_) {
      // unexpected: keep the old data
    }
    refreshing = false;
    notifyListeners();
  }

  /// Set the customer after login / register / OTP.
  void setCustomer(Customer c) {
    customer = c;
    notifyListeners();
    _syncPush();
    unawaited(favorites.refresh());
    unawaited(refreshUnread());
  }

  /// Login or register succeeded: set the customer + (if any) the welcome message.
  void onAuthenticated(Customer c, {String? message}) {
    customer = c;
    notifyListeners();
    if (message != null && message.isNotEmpty) say(message);
    unawaited(_mergeCartAfterLogin());
    _syncPush();
    unawaited(favorites.refresh());
    unawaited(refreshUnread());
  }

  /// Merge the guest's local cart into the server cart (after login); show a message if something could not be merged.
  Future<void> _mergeCartAfterLogin() async {
    final msg = await cart.onLogin();
    if (msg.isNotEmpty) say(msg);
  }

  Future<void> logout() async {
    final pushToken = Push.token; // to remove this phone's token from the server
    await Api.logout(pushToken: pushToken);
    unawaited(Push.stop()); // this phone will no longer get alerts
    customer = null;
    unreadNotifications = 0;
    favorites.reset();
    await cart.reset();
    notifyListeners();
    say('You have been logged out.');
  }

  /// The account was deleted on the server (C15): the token is already cleared; clear everything else on the phone too.
  Future<void> accountDeleted() async {
    unawaited(Push.stop());
    customer = null;
    unreadNotifications = 0;
    favorites.reset();
    await cart.reset();
    notifyListeners();
  }

  void _onAuthExpired() {
    unawaited(Push.stop()); // session ended: alerts are off on this phone
    customer = null;
    unreadNotifications = 0;
    favorites.reset();
    unawaited(cart.reset());
    notifyListeners();
    say('Your session has expired. Please log in again.');
  }

  /// Choose an area (empty = all areas): save on the phone and reload Home.
  Future<void> setArea(String value) async {
    await Api.saveArea(value);
    areaVersion++;
    notifyListeners();
  }

  /// The GPS location was changed / removed (distances are recalculated).
  void locationChanged() {
    areaVersion++;
    notifyListeners();
  }

  /// Open the Stores tab (with filters): from the Home banner / store type / category / search bar.
  /// Params: q, sort, open, free, top, new, type, category, focus.
  void openStores([Map<String, String> params = const {}]) {
    storesRequest = Map<String, String>.unmodifiable(params);
    storesRequestVersion++;
    tab = 1;
    notifyListeners();
  }

  void goTab(int i) {
    if (i == tab) return;
    tab = i;
    notifyListeners();
  }

  void say(String message) {
    if (!_events.isClosed) _events.add(AppEvent(message));
  }

  @override
  void dispose() {
    cart.removeListener(notifyListeners);
    cart.dispose();
    favorites.removeListener(notifyListeners);
    favorites.dispose();
    _events.close();
    super.dispose();
  }
}

/// In the widget tree, AppState is available via `AppScope.of(context)` (widgets rebuild automatically on changes).
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found');
    return scope!.notifier!;
  }

  /// AppState without listening (no rebuild): for actions such as button presses.
  static AppState read(BuildContext context) {
    final el = context.getElementForInheritedWidgetOfExactType<AppScope>();
    assert(el != null, 'AppScope not found');
    return (el!.widget as AppScope).notifier!;
  }
}
