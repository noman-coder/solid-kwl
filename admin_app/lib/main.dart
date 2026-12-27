import 'dart:convert';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const base = 'https://khanewalconnect.store';
final local = FlutterLocalNotificationsPlugin();
const channel = AndroidNotificationChannel('admin_alerts', 'Admin alerts', importance: Importance.max);
const lateChannel = AndroidNotificationChannel('late_orders', 'Late orders',
    importance: Importance.max, sound: RawResourceAndroidNotificationSound('new_order'));
final nav = GlobalKey<NavigatorState>();

void openOrder(Object? id) {
  final pk = int.tryParse('$id');
  if (pk != null) nav.currentState?.push(MaterialPageRoute(builder: (_) => OrderPage(pk)));
}

Future<http.Response> post(String path, Map body, [String auth = '']) => http
    .post(Uri.parse('$base/api/admin/$path'),
        headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $auth'}, body: jsonEncode(body))
    .timeout(const Duration(seconds: 30));

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  await local.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: (r) => openOrder(r.payload));
  await local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);
  await local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(lateChannel);
  // App khuli ho to Android khud nahi dikhata, is liye yahan dikhate hain
  FirebaseMessaging.onMessage.listen((m) {
    final c = m.notification?.android?.channelId == lateChannel.id ? lateChannel : channel;
    local.show(
        m.hashCode,
        m.notification?.title,
        m.notification?.body,
        NotificationDetails(
            android: AndroidNotificationDetails(c.id, c.name,
                importance: Importance.max,
                priority: Priority.high,
                sound: c.sound,
                styleInformation: BigTextStyleInformation(m.notification?.body ?? ''))),
        payload: m.data['order_id']);
  });
  FirebaseMessaging.onMessageOpenedApp.listen((m) => openOrder(m.data['order_id']));
  runApp(MaterialApp(navigatorKey: nav, title: 'KC Admin', theme: ThemeData(colorSchemeSeed: const Color(0xFF0F766E)), home: const Home()));
  final first = await FirebaseMessaging.instance.getInitialMessage();
  final tapped = await local.getNotificationAppLaunchDetails();
  WidgetsBinding.instance.addPostFrameCallback(
      (_) => openOrder(first?.data['order_id'] ?? tapped?.notificationResponse?.payload));
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> {
  final f = List.generate(3, (_) => TextEditingController());
  String auth = '', status = '';
  List rows = [];

  Future<void> load() async {
    if (auth.isEmpty) return;
    try {
      final r = await http.get(Uri.parse('$base/api/admin/history/'),
          headers: {'Authorization': 'Bearer $auth'}).timeout(const Duration(seconds: 30));
      if (r.statusCode == 401) {
        auth = '';
        rows = [];
        return show('Dobara login karein');
      }
      if (r.statusCode != 200) return show('History nahi aayi (${r.statusCode})');
      rows = jsonDecode(utf8.decode(r.bodyBytes))['rows'];
      if (mounted) setState(() {});
    } catch (e) {
      show('History ke liye internet check karein');
    }
  }

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      auth = p.getString('t') ?? '';
      if (auth.isNotEmpty) register().then((_) => load());
      setState(() {});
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
    try {
      final r = await post('login/', {'username': f[0].text.trim(), 'password': f[1].text, 'key': f[2].text.trim()});
      if (r.statusCode != 200) return show('Login nahi hua (${r.statusCode})');
      auth = jsonDecode(r.body)['token'];
      (await SharedPreferences.getInstance()).setString('t', auth);
      await register();
      await load();
    } catch (e) {
      show('$e');
    }
  }

  Future<void> logout() async {
    try {
      final r = await post('push-token/', {'token': await FirebaseMessaging.instance.getToken(), 'remove': true}, auth);
      if (r.statusCode != 200 && r.statusCode != 401) return show('Logout nahi hua, dobara try karein');
      (await SharedPreferences.getInstance()).remove('t');
      auth = '';
      rows = [];
      show('Logout ho gaya');
    } catch (e) {
      show('Logout ke liye internet chahiye');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('KC Admin Alerts')),
      body: RefreshIndicator(onRefresh: load, child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(20), children: [
        if (auth.isEmpty) ...[
          for (var i = 0; i < 3; i++)
            TextField(controller: f[i], obscureText: i > 0, decoration: InputDecoration(labelText: ['Username', 'Password', 'Admin app key'][i])),
          const SizedBox(height: 16),
          FilledButton(onPressed: login, child: const Text('Login')),
        ] else ...[
          FilledButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const Approvals())),
              child: const Text('Vendor / Product approvals')),
          FilledButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const Riders())),
              child: const Text('Rider management')),
          FilledButton.tonal(onPressed: register, child: const Text('Alerts dobara check karein')),
          TextButton(onPressed: logout, child: const Text('Logout')),
        ],
        const SizedBox(height: 16),
        Text(status),
        if (auth.isNotEmpty) const ListTile(title: Text('History (refresh ke liye neeche kheenchein)')),
        for (final n in rows)
          Card(
              child: ExpansionTile(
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

Widget contact(String who, String number) {
  final digits = number.replaceAll(RegExp(r'\D'), '');
  final wa = digits.startsWith('0') ? '92${digits.substring(1)}' : digits;
  Future<void> go(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  return Row(children: [
    Expanded(child: Text('$who: $number')),
    IconButton(icon: const Icon(Icons.call), tooltip: 'Call', onPressed: () => go('tel:$number')),
    IconButton(icon: const Icon(Icons.chat), tooltip: 'WhatsApp', onPressed: () => go('https://wa.me/$wa')),
  ]);
}

class OrderPage extends StatefulWidget {
  final int id;
  const OrderPage(this.id, {super.key});
  @override
  State<OrderPage> createState() => _OrderPage();
}

class _OrderPage extends State<OrderPage> {
  Map? order;
  String error = '';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([String? action, String reason = '']) async {
    setState(() => busy = true);
    try {
      final auth = (await SharedPreferences.getInstance()).getString('t') ?? '';
      final r = action == null
          ? await http.get(Uri.parse('$base/api/admin/order/${widget.id}/'),
              headers: {'Authorization': 'Bearer $auth'}).timeout(const Duration(seconds: 30))
          : await post('order/${widget.id}/$action/', {'reason': reason}, auth);
      final d = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
      if (r.statusCode == 200) {
        order = d;
        error = '';
      } else {
        error = '${d['error']}';
      }
    } catch (e) {
      error = 'Server se jawab nahi aaya. Refresh karke status dekhein.';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> confirm(String action) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('Order $action karein?'),
                content: action == 'reject'
                    ? TextField(controller: reason, decoration: const InputDecoration(labelText: 'Wajah (customer ko dikhegi)'))
                    : null,
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
                ]));
    if (ok == true) await load(action, reason.text);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Order'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: load)]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (busy) const LinearProgressIndicator(),
        if (error.isNotEmpty) Text(error, style: const TextStyle(color: Colors.red)),
        if (order != null) ...[
          SelectableText(order!['text']),
          if (order!['customer'] != '') contact('Customer', order!['customer']),
          if (order!['store'] != '') contact('Store', order!['store']),
          if (order!['rider'] != '') contact('Rider', order!['rider']),
          for (final r in order!['riders'])
            OutlinedButton(
                onPressed: busy ? null : () => load('assign', '${r['id']}'), child: Text('Rider dein: ${r['name']}')),
          for (final a in order!['actions'])
            FilledButton(onPressed: busy ? null : () => confirm(a), child: Text(a)),
        ],
      ]));
}

class Approvals extends StatefulWidget {
  const Approvals({super.key});
  @override
  State<Approvals> createState() => _Approvals();
}

class _Approvals extends State<Approvals> {
  List rows = [];
  String status = 'Load ho raha hai...';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<String> token() async => (await SharedPreferences.getInstance()).getString('t') ?? '';

  Future<void> load() async {
    try {
      final r = await http.get(Uri.parse('$base/api/admin/approvals/'),
          headers: {'Authorization': 'Bearer ${await token()}'}).timeout(const Duration(seconds: 30));
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (r.statusCode == 200) {
        rows = d['rows'];
        status = rows.isEmpty ? 'Koi approval baqi nahi' : '';
      } else {
        status = '${d['error']}';
      }
    } catch (e) {
      status = 'Server se jawab nahi aaya';
    }
    if (mounted) setState(() {});
  }

  Future<void> act(Map row, String action) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('${row['title']}: $action?'),
                content: action == 'reject' && row['kind'] == 'product'
                    ? TextField(controller: reason, decoration: const InputDecoration(labelText: 'Wajah'))
                    : action == 'reject' ? const Text('Is vendor ka login band ho jayega.') : null,
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
                ]));
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    String? error;
    try {
      final r = await post('approvals/${row['kind']}/${row['id']}/$action/', {'reason': reason.text}, await token());
      if (r.statusCode != 200) error = '${jsonDecode(utf8.decode(r.bodyBytes))['error']}';
    } catch (e) {
      error = 'Jawab nahi aaya, list check karein';
    }
    await load();
    if (!mounted) return;
    setState(() => busy = false);
    if (error != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Approvals')),
      body: RefreshIndicator(
          onRefresh: load,
          child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(12), children: [
            if (busy) const LinearProgressIndicator(),
            if (status.isNotEmpty) Text(status),
            for (final r in rows)
              Card(
                  child: Column(children: [
                if (r['image'] != '')
                  Image.network(r['image'], height: 160, errorBuilder: (_, __, ___) => const Text('Photo nahi khuli')),
                ListTile(title: Text(r['title']), subtitle: Text(r['sub'])),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(onPressed: busy ? null : () => act(r, 'reject'), child: const Text('Reject')),
                  FilledButton(onPressed: busy ? null : () => act(r, 'approve'), child: const Text('Approve')),
                  const SizedBox(width: 12),
                ]),
              ])),
          ])));
}

class Riders extends StatefulWidget {
  const Riders({super.key});
  @override
  State<Riders> createState() => _Riders();
}

class _Riders extends State<Riders> {
  List riders = [], cash = [];
  String status = 'Load ho raha hai...';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<String> token() async => (await SharedPreferences.getInstance()).getString('t') ?? '';

  Future<void> load() async {
    try {
      final r = await http.get(Uri.parse('$base/api/admin/riders/'),
          headers: {'Authorization': 'Bearer ${await token()}'}).timeout(const Duration(seconds: 30));
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (r.statusCode == 200) {
        riders = d['riders'];
        cash = d['cash'];
        status = riders.isEmpty ? 'Koi rider nahi' : '';
      } else {
        status = '${d['error']}';
      }
    } catch (e) {
      status = 'Server se jawab nahi aaya';
    }
    if (mounted) setState(() {});
  }

  Future<void> act(String kind, int id, String action, String title) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('$title: $action?'),
                content: kind == 'cash' && action == 'reject'
                    ? TextField(controller: reason, decoration: const InputDecoration(labelText: 'Wajah'))
                    : null,
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
                ]));
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    String? error;
    try {
      final r = await post('riders/$kind/$id/$action/', {'reason': reason.text}, await token());
      if (r.statusCode != 200) error = '${jsonDecode(utf8.decode(r.bodyBytes))['error']}';
    } catch (e) {
      error = 'Jawab nahi aaya, list check karein';
    }
    await load();
    if (!mounted) return;
    setState(() => busy = false);
    if (error != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Riders')),
      body: RefreshIndicator(
          onRefresh: load,
          child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(12), children: [
            if (busy) const LinearProgressIndicator(),
            if (status.isNotEmpty) Text(status),
            for (final h in cash)
              Card(
                  child: Column(children: [
                ListTile(title: Text('Cash handover - ${h['title']}'), subtitle: Text(h['sub'])),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(onPressed: busy ? null : () => act('cash', h['id'], 'reject', h['title']), child: const Text('Reject')),
                  FilledButton(onPressed: busy ? null : () => act('cash', h['id'], 'confirm', h['title']), child: const Text('Confirm')),
                ]),
              ])),
            for (final r in riders)
              Card(
                  child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(r['name'], style: Theme.of(context).textTheme.titleMedium),
                        Text(r['sub']),
                        contact('Phone', r['phone']),
                        TextButton(
                            onPressed: busy
                                ? null
                                : () => act('rider', r['id'], r['active'] ? 'block' : 'unblock', r['name']),
                            child: Text(r['active'] ? 'Block' : 'Unblock')),
                      ]))),
          ])));
}
