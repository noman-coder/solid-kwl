import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'home.dart';
import 'main.dart';
import 'more.dart';
import 'theme.dart';

class BizPage extends StatefulWidget {
  final String section, title;
  const BizPage(this.section, this.title, {super.key});
  @override
  State<BizPage> createState() => _BizPage();
}

class _BizPage extends State<BizPage> {
  List rows = [], buttons = [];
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
      final d = await getJson('biz/${widget.section}/');
      rows = d['rows'];
      buttons = d['buttons'];
      note = rows.isEmpty ? 'Abhi kuch nahi' : '';
    } catch (e) {
      note = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> run(int id, Map action) async {
    final input = {for (final k in (action['fields'] as Map).keys) '$k': TextEditingController()};
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text(action['label']),
                content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final e in input.entries)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: TextField(controller: e.value, decoration: InputDecoration(labelText: action['fields'][e.key]))),
                ])),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Wapas')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
                ]));
    if (ok != true || !mounted) return;
    final body = {for (final e in input.entries) e.key: e.value.text};
    final path = 'biz/${widget.section}/$id/${action['a']}/';
    setState(() => busy = true);
    try {
      if (widget.section == 'banners' && action['a'] == 'create') {
        final photo = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 85);
        if (photo != null) {
          final req = http.MultipartRequest('POST', Uri.parse('$base/api/admin/$path'))
            ..headers['Authorization'] = 'Bearer ${await tok()}'
            ..fields.addAll(body)
            ..files.add(await http.MultipartFile.fromPath('image', photo.path));
          final r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 90)));
          await read(r);
        }
      } else {
        await read(await post(path, body, await tok()));
      }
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
        for (final b in can(widget.section) ? buttons : const []) FilledButton.icon(onPressed: busy ? null : () => run(0, b), icon: const Icon(Icons.add), label: Text(b['label'])),
        if (note.isNotEmpty) Text(note),
        for (final r in rows)
          FadeCard(
              child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r['title'], style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (r['sub'] != '') Text(r['sub']),
                    if (r['bar'] != null)
                      Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: LinearProgressIndicator(
                              value: (r['bar'] as num).toDouble(), minHeight: 10, borderRadius: BorderRadius.circular(8))),
                    Wrap(children: [
                      for (final a in can(widget.section) ? r['actions'] : const [])
                        TextButton(onPressed: busy ? null : () => run(r['id'], a), child: Text(a['label'])),
                    ]),
                  ]))),
      ]));
}
