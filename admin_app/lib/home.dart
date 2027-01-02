import 'dart:async';
import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'main.dart';
import 'more.dart';
import 'theme.dart';
import 'biz.dart';
import 'admins.dart';
import 'security.dart';
import 'delivery_pin.dart';
import 'parchi.dart';

Future<Map> getJson(String path) async => read(await http.get(Uri.parse('$base/api/admin/$path'),
    headers: {'Authorization': 'Bearer ${await tok()}'}).timeout(const Duration(seconds: 30)));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> with WidgetsBindingObserver {
  final f = List.generate(3, (_) => TextEditingController());
  String auth = '', status = '';
  int tab = 0;
  bool busy = false;
  String meError = '';
  Timer? poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Main admin ki tabdeeli khuli app par bhi lag jaye
    poll = Timer.periodic(const Duration(seconds: 10), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (auth.isNotEmpty && (state == null || state == AppLifecycleState.resumed)) loadMe();
    });
    tok().then((t) {
      if (mounted) setState(() => auth = t);
      if (t.isNotEmpty) {
        register();
        loadMe();
      }
    });
    FirebaseMessaging.instance.onTokenRefresh.listen((_) {
      if (auth.isNotEmpty) register();
    });
  }

  @override
  void dispose() {
    poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && auth.isNotEmpty) loadMe();
  }

  /// Server se apni permissions lata hai
  Future<void> loadMe() async {
    final token = auth;
    try {
      final r = await http.get(Uri.parse('$base/api/admin/me/'),
          headers: {'Authorization': 'Bearer $token'}).timeout(const Duration(seconds: 30));
      if (!mounted || token != auth) return; // is dauran logout ho gaya
      if (r.statusCode == 401) {
        await (await SharedPreferences.getInstance()).remove('t');
        if (!mounted) return;
        closePages();
        auth = '';
        me = null;
        tab = 0;
        return show('Dobara login karein');
      }
      final fresh = await read(r);
      if (!mounted || token != auth) return;
      final changed = me != null && jsonEncode(me) != jsonEncode(fresh);
      me = fresh;
      meError = '';
      if (changed) {
        closePages(); // purani ijazat wali khuli screen band
        say(context, 'Aap ki permissions badal di gayi hain');
      }
    } catch (e) {
      meError = 'Permissions load nahi huin: $e';
    }
    if (mounted) setState(() {});
  }

  void closePages() => Navigator.of(context).popUntil((route) => route.isFirst);

  void show(String s) {
    if (mounted) setState(() => status = s);
  }

  Future<void> register() async {
    try {
      final p = await FirebaseMessaging.instance.requestPermission();
      final r = await post('push-token/', {'token': await FirebaseMessaging.instance.getToken()}, auth);
      if (r.statusCode == 401) {
        auth = '';
        return show('Dobara login karein');
      }
      if (r.statusCode != 200) return show('Server error ${r.statusCode}');
      show(p.authorizationStatus == AuthorizationStatus.authorized
          ? 'Alerts chalu hain'
          : 'Phone settings mein notification ki ijazat dein');
    } catch (e) {
      show('Alert register nahi hua: $e');
    }
  }

  Future<void> login() async {
    setState(() => busy = true);
    try {
      final r = await post('login/', {'username': f[0].text.trim(), 'password': f[1].text, 'key': f[2].text.trim()});
      if (r.statusCode != 200) {
        show('Login nahi hua (${r.statusCode})');
      } else {
        auth = jsonDecode(r.body)['token'];
        await (await SharedPreferences.getInstance()).setString('t', auth);
        f[1].clear();
        f[2].clear();
        await register();
        await loadMe();
      }
    } catch (e) {
      show('$e');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> logout() async {
    try {
      final r = await post('push-token/', {'token': await FirebaseMessaging.instance.getToken(), 'remove': true}, auth);
      if (r.statusCode != 200 && r.statusCode != 401) return show('Logout nahi hua, dobara try karein');
      await (await SharedPreferences.getInstance()).remove('t');
      auth = '';
      me = null;
      tab = 0;
      show('Logout ho gaya');
    } catch (e) {
      show('Logout ke liye internet chahiye');
    }
  }

  Widget loginPage() => Scaffold(
      body: Container(
          decoration: const BoxDecoration(gradient: redGradient),
          child: SafeArea(
              child: ListView(padding: const EdgeInsets.all(24), children: [
            Appear(child: Image.asset('assets/logo.png', height: 180)),
            const Padding(
                padding: EdgeInsets.all(12),
                child: Text('KHANEWAL CONNECT\nAdmin Panel',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold))),
            FadeCard(
                child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(children: [
                      for (var i = 0; i < 3; i++)
                        Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: TextField(
                                controller: f[i],
                                obscureText: i > 0,
                                decoration: InputDecoration(
                                    prefixIcon: Icon([Icons.person, Icons.lock, Icons.key][i]),
                                    labelText: ['Username', 'Password', 'Admin app key'][i]))),
                      FilledButton(onPressed: busy ? null : login, child: Text(busy ? 'Login ho raha hai...' : 'Login')),
                      if (status.isNotEmpty) Text(status),
                    ]))),
          ]))));

  @override
  Widget build(BuildContext context) {
    if (auth.isEmpty) return loginPage();
    if (me == null) {
      return Scaffold(
          body: Center(
              child: meError.isEmpty
                  ? const CircularProgressIndicator()
                  : Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(meError, textAlign: TextAlign.center),
                      FilledButton(onPressed: loadMe, child: const Text('Dobara try karein')),
                      TextButton(onPressed: logout, child: const Text('Logout')),
                    ])));
    }
    final tabs = <(IconData, String, Widget)>[
      if (sees('dashboard')) (Icons.dashboard, 'Dashboard', const Dashboard()),
      if (sees('orders')) (Icons.receipt_long, 'Orders', const ListPage('orders', 'Orders', search: true)),
      if (sees('alerts')) (Icons.notifications, 'Alerts', const Alerts()),
      (Icons.apps, 'Menu', menu()),
    ];
    final at = tab.clamp(0, tabs.length - 1);
    return Scaffold(
        body: AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: KeyedSubtree(key: ValueKey(tabs[at].$2), child: tabs[at].$3)),
        // NavigationBar ko kam se kam 2 tabs chahiye
        bottomNavigationBar: tabs.length < 2
            ? null
            : NavigationBar(
                selectedIndex: at,
                onDestinationSelected: (i) {
                  setState(() => tab = i);
                  loadMe();
                },
                destinations: [for (final t in tabs) NavigationDestination(icon: Icon(t.$1), label: t.$2)]));
  }

  Widget menu() {
    final items = <(IconData, String, Widget)>[
      if (sees('approvals')) (Icons.verified, 'Approvals', const Approvals()),
      if (sees('riders')) (Icons.delivery_dining, 'Riders', const Riders()),
      if (sees('rider_create')) (Icons.person_add, 'Naya rider', riderForm),
      if (sees('payout')) (Icons.payments, 'Rider payout', const ListPage('payout', 'Rider payout')),
      if (sees('customers')) (Icons.people, 'Customers', const ListPage('customers', 'Customers', search: true)),
      if (sees('vendors')) (Icons.store, 'Vendors', const ListPage('vendors', 'Vendors', search: true)),
      if (sees('broadcast')) (Icons.campaign, 'Broadcast', broadcastForm),
      if (sees('accounts')) (Icons.account_balance_wallet, 'Vendor hisaab', const BizPage('accounts', 'Vendor hisaab')),
      if (sees('reports')) (Icons.bar_chart, 'Reports', const BizPage('reports', 'Reports')),
      if (sees('reviews')) (Icons.star, 'Reviews', const BizPage('reviews', 'Reviews')),
      if (sees('stores')) (Icons.storefront, 'Store control', const BizPage('stores', 'Store control')),
      if (sees('coupons')) (Icons.local_offer, 'Coupons', const BizPage('coupons', 'Coupons')),
      if (sees('banners')) (Icons.image, 'Banners', const BizPage('banners', 'Banners')),
      if (sees('delivery')) (Icons.local_shipping, 'Delivery', const BizPage('delivery', 'Delivery settings')),
      if (sees('security')) (Icons.security, 'Security logs', const SecurityPage()),
      if (me?['main'] == true) (Icons.pin, 'Delivery PIN', const DeliveryPinPage()),
      if (me?['main'] == true) (Icons.receipt_long, 'Parchi order', const ParchiPage()),
      if (me?['main'] == true) (Icons.admin_panel_settings, 'Admins', const AdminsPage()),
    ];
    return Scaffold(
        appBar: AppBar(title: const Text('Menu')),
        body: ListView(padding: const EdgeInsets.all(12), children: [
          GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 2,
              childAspectRatio: 1.35,
              crossAxisSpacing: 8,
              mainAxisSpacing: 4,
              children: [
                for (final (i, m) in items.indexed)
                  Appear(
                      index: i,
                      child: Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => m.$3)),
                              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                                CircleAvatar(
                                    radius: 26, backgroundColor: red.withValues(alpha: .1), foregroundColor: red, child: Icon(m.$1, size: 28)),
                                const SizedBox(height: 10),
                                Text(m.$2, style: const TextStyle(fontWeight: FontWeight.w700)),
                              ])))),
              ]),
          const SizedBox(height: 12),
          Text(status, textAlign: TextAlign.center),
          FilledButton(onPressed: register, child: const Text('Alerts dobara check karein')),
          TextButton(onPressed: logout, child: const Text('Logout')),
        ]));
  }
}

class Dashboard extends StatefulWidget {
  const Dashboard({super.key});
  @override
  State<Dashboard> createState() => _Dashboard();
}

class _Dashboard extends State<Dashboard> {
  late Future<Map> data = getJson('more/dashboard/');
  Future<void> load() async {
    setState(() {
      data = getJson('more/dashboard/');
    });
    await data.catchError((_) => <dynamic, dynamic>{});
  }

  static const icons = [Icons.trending_up, Icons.shopping_bag, Icons.percent, Icons.hourglass_top, Icons.store, Icons.inventory, Icons.delivery_dining];

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Dashboard')),
      body: RefreshIndicator(
          onRefresh: load,
          child: FutureBuilder<Map>(
              future: data,
              builder: (_, s) {
                if (s.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
                if (s.hasError) return ListView(children: [ListTile(title: Text('${s.error}'), onTap: load)]);
                final rows = s.data!['rows'] as List;
                Widget tile(int i) {
                  final parts = '${rows[i]['title']}'.split(': ');
                  return Appear(
                      index: i,
                      child: Card(
                          child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                CircleAvatar(
                                    backgroundColor: red.withValues(alpha: .1), foregroundColor: red, child: Icon(icons[i % icons.length])),
                                const Spacer(),
                                FittedBox(child: Text(parts.last, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800))),
                                Text(parts.first, maxLines: 2, style: const TextStyle(color: Colors.black54, fontSize: 12)),
                              ]))));
                }

                return ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(14), children: [
                  if (rows.isNotEmpty)
                    Appear(
                        child: Container(
                            padding: const EdgeInsets.all(22),
                            decoration: BoxDecoration(gradient: redGradient, borderRadius: BorderRadius.circular(22)),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              const Text('Aaj ki sale', style: TextStyle(color: Colors.white70)),
                              FittedBox(
                                  child: Text('${rows[0]['title']}'.split(': ').last,
                                      style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.w800))),
                              const Text('Khanewal Connect', style: TextStyle(color: Colors.white70, fontSize: 12)),
                            ]))),
                  const Padding(
                      padding: EdgeInsets.fromLTRB(4, 18, 4, 8),
                      child: Text('Overview', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                  GridView.count(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisCount: 2,
                      childAspectRatio: 1.15,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 4,
                      children: [for (var i = 1; i < rows.length; i++) tile(i)]),
                ]);
              })));
}

class Alerts extends StatefulWidget {
  const Alerts({super.key});
  @override
  State<Alerts> createState() => _Alerts();
}

class _Alerts extends State<Alerts> {
  List rows = [];
  String note = 'Load ho raha hai...';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      rows = (await getJson('history/'))['rows'];
      note = rows.isEmpty ? 'Abhi koi alert nahi' : '';
    } catch (e) {
      note = '$e';
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Alerts')),
      body: RefreshIndicator(
          onRefresh: load,
          child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(12), children: [
            if (note.isNotEmpty) Text(note),
            for (final n in rows)
              FadeCard(
                  child: ExpansionTile(
                      leading: const Icon(Icons.notifications_active, color: red),
                      title: Text(n['title']),
                      subtitle: Text(n['time']),
                      childrenPadding: const EdgeInsets.all(12),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(n['body']),
                        if (n['order_id'] != null)
                          TextButton(onPressed: () => openOrder(n['order_id']), child: const Text('Order kholein')),
                      ])),
          ])));
}
