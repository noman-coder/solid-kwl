import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'main.dart';
import 'more.dart';
import 'theme.dart';

Future<Map> getJson(String path) async => read(await http.get(Uri.parse('$base/api/admin/$path'),
    headers: {'Authorization': 'Bearer ${await tok()}'}).timeout(const Duration(seconds: 30)));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> {
  final f = List.generate(3, (_) => TextEditingController());
  String auth = '', status = '';
  int tab = 0;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    tok().then((t) {
      if (mounted) setState(() => auth = t);
      if (t.isNotEmpty) register();
    });
    FirebaseMessaging.instance.onTokenRefresh.listen((_) {
      if (auth.isNotEmpty) register();
    });
  }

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
    final pages = [const Dashboard(), const ListPage('orders', 'Orders', search: true), const Alerts(), menu()];
    return Scaffold(
        body: AnimatedSwitcher(
            duration: const Duration(milliseconds: 300), child: KeyedSubtree(key: ValueKey(tab), child: pages[tab])),
        bottomNavigationBar: NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.dashboard), label: 'Dashboard'),
              NavigationDestination(icon: Icon(Icons.receipt_long), label: 'Orders'),
              NavigationDestination(icon: Icon(Icons.notifications), label: 'Alerts'),
              NavigationDestination(icon: Icon(Icons.apps), label: 'Menu'),
            ]));
  }

  Widget menu() {
    final items = <(IconData, String, Widget)>[
      (Icons.verified, 'Approvals', const Approvals()),
      (Icons.delivery_dining, 'Riders', const Riders()),
      (Icons.person_add, 'Naya rider', riderForm),
      (Icons.payments, 'Rider payout', const ListPage('payout', 'Rider payout')),
      (Icons.people, 'Customers', const ListPage('customers', 'Customers', search: true)),
      (Icons.store, 'Vendors', const ListPage('vendors', 'Vendors', search: true)),
      (Icons.campaign, 'Broadcast', broadcastForm),
    ];
    return Scaffold(
        appBar: AppBar(title: const Text('Menu')),
        body: ListView(padding: const EdgeInsets.all(12), children: [
          for (final (i, m) in items.indexed)
            Appear(
                index: i,
                child: Card(
                    child: ListTile(
                        leading: CircleAvatar(backgroundColor: red, foregroundColor: Colors.white, child: Icon(m.$1)),
                        title: Text(m.$2),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => m.$3))))),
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
                return GridView.count(
                    physics: const AlwaysScrollableScrollPhysics(),
                    crossAxisCount: 2,
                    childAspectRatio: 1.15,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (var i = 0; i < rows.length; i++)
                        Appear(
                            index: i,
                            child: Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(gradient: redGradient, borderRadius: BorderRadius.circular(18)),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Icon(icons[i % icons.length], color: Colors.white),
                                  const Spacer(),
                                  FittedBox(
                                      child: Text('${rows[i]['title']}'.split(': ').last,
                                          style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold))),
                                  Text('${rows[i]['title']}'.split(': ').first,
                                      maxLines: 2, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                                ]))),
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
