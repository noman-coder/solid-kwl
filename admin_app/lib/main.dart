import 'dart:convert';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const base = 'https://khanewalconnect.store';
final local = FlutterLocalNotificationsPlugin();
const channel = AndroidNotificationChannel('admin_alerts', 'Admin alerts', importance: Importance.max);

Future<http.Response> post(String path, Map body, [String auth = '']) => http
    .post(Uri.parse('$base/api/admin/$path'),
        headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $auth'}, body: jsonEncode(body))
    .timeout(const Duration(seconds: 30));

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  await local.initialize(const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
  await local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);
  // App khuli ho to Android khud nahi dikhata, is liye yahan dikhate hain
  FirebaseMessaging.onMessage.listen((m) => local.show(
      m.hashCode,
      m.notification?.title,
      m.notification?.body,
      NotificationDetails(android: AndroidNotificationDetails(channel.id, channel.name, importance: Importance.max,
          priority: Priority.high, styleInformation: BigTextStyleInformation(m.notification?.body ?? '')))));
  runApp(MaterialApp(title: 'KC Admin', theme: ThemeData(colorSchemeSeed: const Color(0xFF0F766E)), home: const Home()));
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
          FilledButton(onPressed: register, child: const Text('Alerts dobara check karein')),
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
                  children: [SelectableText(n['body'])])),
      ])));
}
