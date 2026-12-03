import 'dart:async';

import 'package:flutter/material.dart';

import '../models/customer.dart';
import 'api.dart';
import 'cart_controller.dart';
import 'favorites_controller.dart';
import 'push.dart';

/// Chhota paigham jo shell snackbar mein dikhata hai (login / logout / session khatam).
class AppEvent {
  final String message;
  const AppEvent(this.message);
}

/// Poore app ki halat: kaun login hai, kaun sa tab khula hai.
/// Guest (bina login) bhi app dekh sakta hai; login sirf checkout / account jaisi jagah par zaroori hota hai.
class AppState extends ChangeNotifier {
  Customer? customer;

  /// Phone se token / save kiya hua customer padh raha hai (bohat chhota waqt) - splash dikhta hai.
  bool booting = true;

  /// Bottom nav ka tab: 0 Home, 1 Stores, 2 Cart, 3 Orders, 4 Account.
  int tab = 0;

  /// Cart (Phase C7): login customer ka server cart ya guest ka local cart. Badalne par AppState bhi sunne walon ko batati hai
  /// (tab ka badge khud badalta hai).
  final CartController cart = CartController();

  /// Cart ke items ki ginti (tab ke badge ke liye).
  int get cartCount => cart.count;

  /// Pasandida products / stores ki ids (Phase C12: dil ka nishan har card par). Guest ke liye khali.
  final FavoritesController favorites = FavoritesController();

  AppState() {
    cart.addListener(notifyListeners);
    favorites.addListener(notifyListeners);
  }

  bool refreshing = false;

  /// Push aane / app wapas khulne par barhta hai - Orders tab aur khula Order Detail isay dekh kar chupke se taza ho jate hain.
  int ordersVersion = 0;

  /// Order ka status badalne ki khabar (push ya app wapas khuli): order screens taza hon.
  void ordersChanged() {
    ordersVersion++;
    notifyListeners();
  }

  /// Inbox mein na-parhi notifications (bell ka badge). Guest / logout par 0.
  int unreadNotifications = 0;

  /// Naya push aane par barhta hai - khuli Notifications screen isay dekh kar chupke se taza ho jati hai.
  int notificationsVersion = 0;

  /// Server se na-parhi ginti (chupke se; net na ho to purani ginti rehti hai).
  Future<void> refreshUnread() async {
    if (Api.token == null) return;
    try {
      final n = await Api.notificationsUnread();
      if (Api.token == null) return; // is dauran logout ho gaya
      setUnread(n);
    } catch (_) {
      // net / server ka masla: badge purana rehne do
    }
  }

  /// Ginti seedhi lagao (inbox screen ne server se taza ginti li).
  void setUnread(int n) {
    final v = n < 0 ? 0 : n;
    if (v == unreadNotifications) return;
    unreadNotifications = v;
    notifyListeners();
  }

  /// Push aayi (app khuli hai): inbox mein nayi entry hai - ginti aur khuli inbox taza.
  void notificationArrived() {
    notificationsVersion++;
    notifyListeners();
    unawaited(refreshUnread());
  }

  /// Login hai to push chalu / token dobara register (bar bar bulana theek hai; guest ke liye kuch nahi).
  void _syncPush() {
    if (Api.token != null) unawaited(Push.sync());
  }

  /// Area / location badalne par barhta hai - Home (aur aglay phases mein Stores / Products) isay dekh kar dobara load hote hain.
  int areaVersion = 0;

  /// Stores tab ko bheji gayi filter / search (Home ka banner, dukan ki qism, category, search bar se). Har request par
  /// `storesRequestVersion` barhta hai; Stores tab usay dekh kar apne filters badal leta hai. 'focus': '1' = search box khule.
  Map<String, String> storesRequest = const {};
  int storesRequestVersion = 0;

  /// Chuna hua area ('' = sab areas). Phone mein save hota hai.
  String get area => Api.area;
  bool get areaChosen => Api.areaChosen;

  final StreamController<AppEvent> _events = StreamController<AppEvent>.broadcast();
  Stream<AppEvent> get events => _events.stream;

  bool get loggedIn => Api.token != null && customer != null;

  /// Token hai magar customer ka data abhi load ho raha hai.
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

  /// Taza customer server se. Net na ho to purana (phone mein save) dikhta rehta hai.
  Future<void> refreshMe() async {
    if (Api.token == null || refreshing) return;
    refreshing = true;
    notifyListeners();
    try {
      final r = await Api.me();
      customer = r.customer;
      _syncPush(); // net aaya: token server tak na pahuncha ho to ab pahunch jaye
    } on ApiException {
      // authExpired ho to _onAuthExpired chal chuka; net ka masla ho to purana data rehne do
    } catch (_) {
      // ghair-mutawaqqa: purana data rehne do
    }
    refreshing = false;
    notifyListeners();
  }

  /// Login / register / OTP ke baad customer lagao.
  void setCustomer(Customer c) {
    customer = c;
    notifyListeners();
    _syncPush();
    unawaited(favorites.refresh());
    unawaited(refreshUnread());
  }

  /// Login ya register kamyab: customer lagao + (ho to) khush-aamdeed.
  void onAuthenticated(Customer c, {String? message}) {
    customer = c;
    notifyListeners();
    if (message != null && message.isNotEmpty) say(message);
    unawaited(_mergeCartAfterLogin());
    _syncPush();
    unawaited(favorites.refresh());
    unawaited(refreshUnread());
  }

  /// Guest ka local cart server cart mein jode (login ke baad); kuch na jur sake to paigham.
  Future<void> _mergeCartAfterLogin() async {
    final msg = await cart.onLogin();
    if (msg.isNotEmpty) say(msg);
  }

  Future<void> logout() async {
    final pushToken = Push.token; // server se is phone ka token hatane ke liye
    await Api.logout(pushToken: pushToken);
    unawaited(Push.stop()); // is phone par ab alert nahi aayega
    customer = null;
    unreadNotifications = 0;
    favorites.reset();
    await cart.reset();
    notifyListeners();
    say('Aap logout ho gaye.');
  }

  /// Account server par hat gaya (C15): token pehle hi mit chuka; phone ki baqi cheezen bhi saaf.
  Future<void> accountDeleted() async {
    unawaited(Push.stop());
    customer = null;
    unreadNotifications = 0;
    favorites.reset();
    await cart.reset();
    notifyListeners();
  }

  void _onAuthExpired() {
    unawaited(Push.stop()); // session khatam: is phone par alert band
    customer = null;
    unreadNotifications = 0;
    favorites.reset();
    unawaited(cart.reset());
    notifyListeners();
    say('Aap ka session khatam ho gaya. Dobara login karein.');
  }

  /// Area chuno (khali = sab areas): phone mein save, Home dobara load.
  Future<void> setArea(String value) async {
    await Api.saveArea(value);
    areaVersion++;
    notifyListeners();
  }

  /// GPS location badli / hatai gayi (faasle dobara hisab hon).
  void locationChanged() {
    areaVersion++;
    notifyListeners();
  }

  /// Stores tab kholo (filters ke saath): Home ke banner / dukan ki qism / category / search bar se.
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

/// Widget tree mein `AppScope.of(context)` se AppState milti hai (badalne par widget khud dobara bante hain).
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope nahi mila');
    return scope!.notifier!;
  }

  /// Bina sunne (rebuild ke baghair) AppState: button dabane jaise kaam ke liye.
  static AppState read(BuildContext context) {
    final el = context.getElementForInheritedWidgetOfExactType<AppScope>();
    assert(el != null, 'AppScope nahi mila');
    return (el!.widget as AppScope).notifier!;
  }
}
