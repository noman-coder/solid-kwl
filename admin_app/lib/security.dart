// Security logs: sirf parhne ke liye.
import 'package:flutter/material.dart';
import 'home.dart';
import 'theme.dart';

class SecurityPage extends StatefulWidget {
  const SecurityPage({super.key});
  @override
  State<SecurityPage> createState() => _SecurityPage();
}

class _SecurityPage extends State<SecurityPage> {
  List rows = [], types = [];
  String type = 'login', q = '', note = '';
  int page = 1, request = 0;
  bool busy = true, more = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool next = false}) async {
    final mine = ++request; // purane jawab ko nazar andaz karne ke liye
    final want = next ? page + 1 : 1;
    setState(() {
      busy = true;
      if (!next) rows = [];
    });
    try {
      final d = await getJson('security/?${Uri(queryParameters: {'type': type, 'q': q, 'page': '$want'}).query}');
      if (mine != request || !mounted) return;
      types = d['types'];
      rows = [...rows, ...d['rows']];
      more = d['more'] == true;
      page = want;
      note = rows.isEmpty ? 'Koi record nahi' : '';
    } catch (e) {
      if (mine != request || !mounted) return;
      note = '$e';
    }
    setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Security logs'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: load)]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Wrap(spacing: 6, children: [
          for (final t in types)
            ChoiceChip(
                label: Text(t['label']),
                selected: type == t['key'],
                onSelected: (_) {
                  type = t['key'];
                  load();
                }),
        ]),
        const SizedBox(height: 8),
        TextField(
            decoration: const InputDecoration(labelText: 'Search: naam, IP, phone'),
            textInputAction: TextInputAction.search,
            onSubmitted: (v) {
              q = v.trim();
              load();
            }),
        if (busy) const LinearProgressIndicator(),
        if (note.isNotEmpty) Text(note),
        for (final r in rows)
          Card(
              child: ListTile(
                  title: Text(r['title'], style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: SelectableText(r['sub']))),
        if (more) TextButton(onPressed: busy ? null : () => load(next: true), child: const Text('Aur purane dikhayein')),
      ]));
}
