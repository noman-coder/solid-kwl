import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'main.dart';
import 'theme.dart';

/// /api/admin/me/ ka jawab: {main: bool, features: {key: {show, allow}}}
Map? me;
bool sees(String f) => me?['features']?[f]?['show'] == true;
bool can(String f) => me?['features']?[f]?['allow'] == true;

Future<String> tok() async => (await SharedPreferences.getInstance()).getString('t') ?? '';

Future<Map> read(http.Response r) async {
  final d = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
  if (r.statusCode != 200) throw '${d['error']}';
  return d;
}

void say(BuildContext c, Object m) => ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text('$m')));

const riderForm = FormPage('Naya rider', 'rider',
    {'name': 'Naam', 'phone': 'Phone', 'password': 'Password', 'vehicle': 'Gari', 'fee': 'Fee per delivery (khali = 50)'},
    {'create': 'Rider banayein'});
const broadcastForm = FormPage('Broadcast', 'broadcast', {'title': 'Title', 'body': 'Message'},
    {'customers': 'Sab customers ko', 'vendors': 'Sab vendors ko'});

class ListPage extends StatefulWidget {
  final String section, title;
  final bool search;
  const ListPage(this.section, this.title, {this.search = false, super.key});
  @override
  State<ListPage> createState() => _ListPage();
}

class _ListPage extends State<ListPage> {
  List rows = [];
  String q = '', filter = '', note = '';
  bool busy = true;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() => busy = true);
    try {
      final url = Uri.parse('$base/api/admin/more/${widget.section}/')
          .replace(queryParameters: {'q': q, 'status': filter});
      final d = await read(await http.get(url, headers: {'Authorization': 'Bearer ${await tok()}'})
          .timeout(const Duration(seconds: 30)));
      rows = d['rows'];
      note = rows.isEmpty ? 'Kuch nahi mila' : '';
    } catch (e) {
      rows = [];
      note = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> act(Map row, String action) async {
    final amount = TextEditingController();
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text('${row['title']}: $action?'),
                content: action == 'payout'
                    ? TextField(
                        controller: amount,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(labelText: 'Raqam', helperText: row['sub']))
                    : null,
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
                ]));
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    try {
      await read(await post('more/${widget.section}/${row['id']}/$action/', {'amount': amount.text}, await tok()));
    } catch (e) {
      if (mounted) say(context, e);
    }
    if (mounted) await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(widget.title), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: load)]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (busy) const LinearProgressIndicator(),
        if (widget.search)
          TextField(
              decoration: const InputDecoration(labelText: 'Search: naam, phone ya order number'),
              textInputAction: TextInputAction.search,
              onSubmitted: (v) {
                q = v.trim();
                load();
              }),
        if (widget.section == 'orders')
          Wrap(spacing: 6, children: [
            for (final s in ['', 'pending', 'confirmed', 'processing', 'ready', 'delivered', 'cancelled'])
              ChoiceChip(
                  label: Text(s.isEmpty ? 'Sab' : s),
                  selected: filter == s,
                  onSelected: (_) {
                    filter = s;
                    load();
                  }),
          ]),
        if (note.isNotEmpty) Text(note),
        for (final r in rows)
          FadeCard(
              child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    ListTile(
                        title: Text(r['title'], style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: r['sub'] == ''
                            ? null
                            : widget.section == 'orders'
                                ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text('${r['sub']}'.split(' | ').take(2).join(' • ')),
                                    const SizedBox(height: 6),
                                    Badge2('${r['sub']}'.split(' | ').last),
                                  ])
                                : Text(r['sub']),
                        trailing: r['order_id'] == null ? null : const Icon(Icons.chevron_right),
                        onTap: r['order_id'] == null ? null : () => openOrder(r['order_id'])),
                    if (r['phone'] != '') contact('Phone', r['phone']),
                    for (final a in can(widget.section) ? r['actions'] : const [])
                      TextButton(onPressed: busy ? null : () => act(r, a), child: Text(a)),
                  ]))),
      ]));
}

class FormPage extends StatefulWidget {
  final String title, section;
  final Map<String, String> fields, buttons;
  const FormPage(this.title, this.section, this.fields, this.buttons, {super.key});
  @override
  State<FormPage> createState() => _FormPage();
}

class _FormPage extends State<FormPage> {
  late final input = {for (final k in widget.fields.keys) k: TextEditingController()};
  bool busy = false;

  Future<void> send(String action) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text('${widget.buttons[action]}?'), actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
            ]));
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    try {
      final d = await read(await post('more/${widget.section}/0/$action/',
          {for (final e in input.entries) e.key: e.value.text}, await tok()));
      for (final c in input.values) {
        c.clear();
      }
      if (mounted) say(context, d['message']);
    } catch (e) {
      if (mounted) say(context, e);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        for (final e in widget.fields.entries)
          TextField(
              controller: input[e.key],
              obscureText: e.key == 'password',
              decoration: InputDecoration(labelText: e.value)),
        const SizedBox(height: 16),
        for (final b in can(widget.section == 'rider' ? 'rider_create' : widget.section) ? widget.buttons.entries : const <MapEntry<String, String>>[])
          FilledButton(onPressed: busy ? null : () => send(b.key), child: Text(b.value)),
      ]));
}

/// Phone ka apna fingerprint / PIN / pattern. 30 second se zyada bahar rahein to dobara lock.
class LockGate extends StatefulWidget {
  final Widget child;
  const LockGate(this.child, {super.key});
  @override
  State<LockGate> createState() => _LockGate();
}

class _LockGate extends State<LockGate> with WidgetsBindingObserver {
  bool locked = true, asking = false;
  DateTime? left;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unlock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (asking) return;
    if (state == AppLifecycleState.paused) left = DateTime.now();
    if (state == AppLifecycleState.resumed && left != null) {
      final away = DateTime.now().difference(left!);
      left = null;
      if (away.inSeconds > 30) {
        setState(() => locked = true);
        unlock();
      }
    }
  }

  Future<void> unlock() async {
    if (asking) return;
    asking = true;
    var ok = false;
    try {
      final auth = LocalAuthentication();
      // Phone par koi lock hi na ho to app band nahi karte
      ok = !await auth.isDeviceSupported() ||
          await auth.authenticate(
              localizedReason: 'Admin app kholne ke liye',
              options: const AuthenticationOptions(stickyAuth: true));
    } catch (_) {}
    asking = false;
    if (mounted && ok) setState(() => locked = false);
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        widget.child,
        if (locked)
          Positioned.fill(
              child: Material(
                  child: Center(child: FilledButton(onPressed: unlock, child: const Text('Unlock'))))),
      ]);
}
