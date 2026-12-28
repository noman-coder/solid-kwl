// Sirf main admin: dosre admins banana, unke features show/hide aur ijazat.
import 'package:flutter/material.dart';
import 'home.dart';
import 'main.dart';
import 'more.dart';
import 'theme.dart';

Future<void> adminPost(int id, String action, [Map body = const {}]) async =>
    await read(await post('admins/$id/$action/', body, await tok()));

/// Naam / password poochne wala dialog. Wapas: {key: value} ya null
Future<Map<String, String>?> ask(BuildContext context, String title, Map<String, String> fields) async {
  final input = {for (final k in fields.keys) k: TextEditingController()};
  final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
              title: Text(title),
              content: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final e in fields.entries)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: TextField(
                          controller: input[e.key],
                          obscureText: e.key.endsWith('password'),
                          decoration: InputDecoration(labelText: e.value))),
              ])),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Wapas')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
              ]));
  return ok == true ? {for (final e in input.entries) e.key: e.value.text} : null;
}

class AdminsPage extends StatefulWidget {
  const AdminsPage({super.key});
  @override
  State<AdminsPage> createState() => _AdminsPage();
}

class _AdminsPage extends State<AdminsPage> {
  List admins = [], catalog = [];
  String note = '';
  bool busy = true;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() => busy = true);
    try {
      final d = await getJson('admins/');
      admins = d['admins'];
      catalog = d['catalog'];
      note = admins.isEmpty ? 'Abhi koi dosra admin nahi' : '';
    } catch (e) {
      note = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> add({bool superuser = false}) async {
    final v = await ask(context, superuser ? 'Naya superuser (website par poora control)' : 'Naya admin', {
      'username': 'Username',
      'password': 'Password (8+ harf)',
      if (superuser) 'main_password': 'Aap ka apna password',
    });
    if (v == null || !mounted) return;
    try {
      await adminPost(0, 'create', {...v, 'superuser': superuser});
    } catch (e) {
      if (mounted) say(context, e);
    }
    if (mounted) await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Admins'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: load)]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (busy) const LinearProgressIndicator(),
        FilledButton.icon(onPressed: busy ? null : add, icon: const Icon(Icons.person_add), label: const Text('Naya admin')),
        OutlinedButton.icon(
            onPressed: busy ? null : () => add(superuser: true),
            icon: const Icon(Icons.shield),
            label: const Text('Naya superuser')),
        if (note.isNotEmpty) Text(note),
        for (final a in admins)
          FadeCard(
              child: ListTile(
                  title: Text(a['username']),
                  subtitle: Text(a['superuser'] ? 'Superuser' : 'App admin'),
                  trailing: Badge2(a['active'] ? 'Active' : 'Blocked'),
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => AdminEdit(a, catalog)));
                    if (mounted) await load();
                  })),
      ]));
}

class AdminEdit extends StatefulWidget {
  final Map admin;
  final List catalog;
  const AdminEdit(this.admin, this.catalog, {super.key});
  @override
  State<AdminEdit> createState() => _AdminEdit();
}

class _AdminEdit extends State<AdminEdit> {
  late final features = <String, Map<String, bool>>{
    for (final f in widget.catalog)
      '${f['key']}': {
        'show': widget.admin['features'][f['key']]['show'] == true,
        'allow': widget.admin['features'][f['key']]['allow'] == true,
      }
  };
  bool busy = false;

  void all(bool on) => setState(() {
        for (final f in widget.catalog) {
          features['${f['key']}'] = {'show': on, 'allow': on && f['writable'] == true};
        }
      });

  Future<void> send(String action, [Map body = const {}]) async {
    setState(() => busy = true);
    try {
      await adminPost(widget.admin['id'], action, body);
      if (!mounted) return;
      say(context, 'Ho gaya');
      // Password ke ilawa har tabdeeli ke baad list dobara load hoti hai
      if (action != 'password') return Navigator.pop(context);
    } catch (e) {
      if (mounted) say(context, e);
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> confirm(String action, String title) async {
    final v = await ask(context, title, {});
    if (v != null && mounted) await send(action);
  }

  Future<void> role() async {
    if (widget.admin['superuser']) return confirm('demote', 'Superuser hatayein?');
    final v = await ask(context, 'Superuser banayein? (website par poora control)',
        {'main_password': 'Aap ka apna password'});
    if (v != null && mounted) await send('promote', v);
  }

  Future<void> password() async {
    final v = await ask(context, 'Naya password', {'password': 'Password (8+ harf)'});
    if (v != null && mounted) await send('password', v);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(widget.admin['username'])),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (busy) const LinearProgressIndicator(),
        Wrap(spacing: 8, children: [
          OutlinedButton(onPressed: () => all(true), child: const Text('Sab chalu')),
          OutlinedButton(onPressed: () => all(false), child: const Text('Sab band')),
          OutlinedButton(
              onPressed: busy ? null : () => confirm('reset', 'Permissions reset karein?'), child: const Text('Reset')),
          OutlinedButton(
              onPressed: busy
                  ? null
                  : () => confirm(widget.admin['active'] ? 'block' : 'unblock',
                      widget.admin['active'] ? 'Is admin ko block karein?' : 'Unblock karein?'),
              child: Text(widget.admin['active'] ? 'Block' : 'Unblock')),
          OutlinedButton(onPressed: busy ? null : password, child: const Text('Password reset')),
          OutlinedButton(
              onPressed: busy ? null : role,
              child: Text(widget.admin['superuser'] ? 'Superuser hatayein' : 'Superuser banayein')),
        ]),
        for (final f in widget.catalog)
          Card(
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(children: [
                    SwitchListTile(
                        title: Text(f['label'], style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: const Text('Show / Hide'),
                        value: features[f['key']]!['show']!,
                        onChanged: (v) => setState(() {
                              features[f['key']]!['show'] = v;
                              if (!v) features[f['key']]!['allow'] = false;
                            })),
                    if (f['writable'] == true)
                      SwitchListTile(
                          dense: true,
                          title: const Text('Tabdeeli ki ijazat (Allow)'),
                          value: features[f['key']]!['allow']!,
                          onChanged: features[f['key']]!['show']!
                              ? (v) => setState(() => features[f['key']]!['allow'] = v)
                              : null),
                  ]))),
        const SizedBox(height: 8),
        FilledButton(onPressed: busy ? null : () => send('save', {'features': features}), child: const Text('Save')),
      ]));
}
