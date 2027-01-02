import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/api.dart';
import '../widgets/content_width.dart';
import 'login.dart';
import 'otp.dart';

/// Login ke baad parchi screen. `vendorId` ho to us store ko nayi list bheji ja sakti hai.
Future<void> openParchi(BuildContext context, {int? vendorId, String storeName = ''}) async {
  if (!await ensureLoggedIn(context) || !context.mounted) return;
  await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => ParchiScreen(vendorId: vendorId, storeName: storeName)));
}

class ParchiScreen extends StatefulWidget {
  final int? vendorId;
  final String storeName;
  const ParchiScreen({super.key, this.vendorId, this.storeName = ''});

  @override
  State<ParchiScreen> createState() => _ParchiScreenState();
}

class _ParchiScreenState extends State<ParchiScreen> {
  final _note = TextEditingController();
  List<Map<String, dynamic>> _rows = [];
  String? _photo;
  String _error = '';
  bool _loading = true;
  bool _busy = false;
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await Api.parchiList();
      if (!mounted) return;
      setState(() {
        _enabled = d['enabled'] == true;
        _rows = [for (final r in (d['parchis'] as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
        _error = '';
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _pick(ImageSource source) async {
    try {
      // chhoti aur JPG: upload jaldi, likhai phir bhi parhi jati hai
      final x = await ImagePicker().pickImage(source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 80);
      if (x != null && mounted) setState(() => _photo = x.path);
    } catch (_) {
      if (mounted) _say('Could not open the camera / gallery.');
    }
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) _say(done);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'otp_required') {
        final ok = await Navigator.of(context)
            .push<bool>(MaterialPageRoute<bool>(builder: (_) => const OtpScreen()));
        if (ok == true && mounted) _say('Verified. Please tap Confirm again.');
      } else {
        _say(e.message);
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
  }

  Future<void> _send() => _run(() async {
        await Api.parchiSend(vendorId: widget.vendorId!, imagePath: _photo!, note: _note.text.trim());
        _photo = null;
        _note.clear();
      }, 'Sent! The store will send you the price.');

  Widget _form() => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('New list for ${widget.storeName}', style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            const Text('Take a clear photo of your list. The store adds the prices and you confirm. '
                'Cash on delivery, to your default address.'),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                  child: OutlinedButton.icon(
                      onPressed: _busy ? null : () => _pick(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('Camera'))),
              const SizedBox(width: 10),
              Expanded(
                  child: OutlinedButton.icon(
                      onPressed: _busy ? null : () => _pick(ImageSource.gallery),
                      icon: const Icon(Icons.photo_outlined),
                      label: const Text('Gallery'))),
            ]),
            if (_photo != null)
              const Padding(padding: EdgeInsets.only(top: 8), child: Text('Photo selected ✓')),
            TextField(
                controller: _note,
                maxLength: 500,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Note (optional)')),
            FilledButton(
                onPressed: _busy || _photo == null ? null : _send,
                child: Text(_busy ? 'Please wait...' : 'Send list')),
          ]),
        ),
      );

  Widget _item(Map<String, dynamic> p) {
    final id = (p['id'] as num).toInt();
    final status = '${p['status']}';
    final label = const {
          'sent': 'Waiting for the store',
          'quoted': 'Price received - please confirm',
          'accepted': 'Order placed',
          'rejected': 'Not accepted',
          'cancelled': 'Cancelled',
        }[status] ??
        status;
    final priced = status == 'quoted' || status == 'accepted';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${p['store']}', style: const TextStyle(fontWeight: FontWeight.bold)),
          Text(status == 'accepted' ? '$label: #${p['order_no']}' : label),
          const SizedBox(height: 6),
          Image.network('${p['image']}'.startsWith('http') ? '${p['image']}' : '${Api.server}${p['image']}',
              height: 140,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Icon(Icons.image_not_supported_outlined)),
          if (priced) ...[
            const Divider(),
            for (final i in (p['items'] as List? ?? const []))
              Row(children: [
                Expanded(child: Text('${i['name']}${'${i['qty']}'.isEmpty ? '' : '  (${i['qty']})'}')),
                Text('Rs. ${i['price']}'),
              ]),
            const SizedBox(height: 6),
            Text('Delivery: Rs. ${p['delivery_fee']}'),
            Text('Total: Rs. ${p['total']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ],
          if ('${p['vendor_note']}'.isNotEmpty) Text('Store: ${p['vendor_note']}'),
          if (status == 'quoted')
            FilledButton(
                onPressed: _busy ? null : () => _run(() => Api.parchiAccept(id), 'Order placed!'),
                child: const Text('Confirm order')),
          if (status == 'sent' || status == 'quoted')
            TextButton(
                onPressed: _busy ? null : () => _run(() => Api.parchiCancel(id), 'Cancelled.'),
                child: const Text('Cancel this list')),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('List orders')),
      body: ContentWidth(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(padding: const EdgeInsets.all(12), children: [
                  if (_error.isNotEmpty) Text(_error),
                  if (widget.vendorId != null && _enabled) _form(),
                  for (final p in _rows) _item(p),
                  if (_rows.isEmpty && _error.isEmpty)
                    const Padding(padding: EdgeInsets.all(24), child: Text('No lists yet.', textAlign: TextAlign.center)),
                ]),
              ),
      ),
    );
  }
}
