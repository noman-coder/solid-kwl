// Parchi order on / off.
import 'package:flutter/material.dart';
import 'home.dart';
import 'main.dart';
import 'more.dart';

class ParchiPage extends StatefulWidget {
  const ParchiPage({super.key});
  @override
  State<ParchiPage> createState() => _ParchiPage();
}

class _ParchiPage extends State<ParchiPage> {
  bool enabled = false, busy = true, loaded = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([bool? value]) async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final d = value == null
          ? await getJson('parchi/')
          : await read(await post('parchi/', {'enabled': value}, await tok()));
      enabled = d['enabled'] == true;
      loaded = true;
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> change(bool value) async {
    if (value) {
      final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('Parchi order on karein?'),
                  content: const Text('Vendor app pehle update honi chahiye, warna vendor parchi nahi dekh sakega.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan, on karein')),
                  ]));
      if (ok != true) return;
    }
    await load(value);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Parchi order'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: load)]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (busy) const LinearProgressIndicator(),
        if (error.isNotEmpty) Text(error, style: const TextStyle(color: Colors.red)),
        SwitchListTile(
            title: const Text('Parchi order chalu'),
            subtitle: Text(!loaded ? '...' : enabled ? 'On: customer list ki photo bhej sakta hai' : 'Off'),
            value: enabled,
            onChanged: busy || !loaded ? null : change),
        const Text('Off karne par nayi parchi band ho jati hai. Jo parchi pehle se chal rahi ho woh mukammal ho sakti hai.'),
      ]));
}
