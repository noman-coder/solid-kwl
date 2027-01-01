// Delivery PIN on / off.
import 'package:flutter/material.dart';
import 'home.dart';
import 'main.dart';
import 'more.dart';

class DeliveryPinPage extends StatefulWidget {
  const DeliveryPinPage({super.key});
  @override
  State<DeliveryPinPage> createState() => _DeliveryPinPage();
}

class _DeliveryPinPage extends State<DeliveryPinPage> {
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
          ? await getJson('delivery-pin/')
          : await read(await post('delivery-pin/', {'enabled': value}, await tok()));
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
                  title: const Text('Delivery PIN on karein?'),
                  content: const Text('Rider aur vendor apps pehle update honi chahiye. '
                      'Purani app se order deliver nahi ho sakega.'),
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
      appBar: AppBar(title: const Text('Delivery PIN'), actions: [IconButton(icon: const Icon(Icons.refresh), onPressed: load)]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (busy) const LinearProgressIndicator(),
        if (error.isNotEmpty) Text(error, style: const TextStyle(color: Colors.red)),
        SwitchListTile(
            title: const Text('Delivery PIN zaroori'),
            subtitle: Text(!loaded ? '...' : enabled ? 'On: rider / vendor ko customer ka PIN daalna hoga' : 'Off'),
            value: enabled,
            onChanged: busy || !loaded ? null : change),
        const Text('Customer ko 4 hindson ka PIN milta hai. Sahi PIN ke baghair order Delivered nahi hota. '
            'Admin app se aap PIN ke baghair deliver kar sakte hain.'),
      ]));
}
