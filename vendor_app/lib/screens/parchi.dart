import 'package:flutter/material.dart';

import '../services/api.dart';
import '../theme.dart';

const Map<String, String> _labels = {
  'sent': 'Nayi - qeemat likhein',
  'quoted': 'Customer ke jawab ka intezar',
  'accepted': 'Order ban gaya',
  'rejected': 'Aap ne mana kiya',
  'cancelled': 'Customer ne cancel kiya',
};

class ParchiListScreen extends StatefulWidget {
  const ParchiListScreen({super.key});

  @override
  State<ParchiListScreen> createState() => _ParchiListScreenState();
}

class _ParchiListScreenState extends State<ParchiListScreen> {
  List<Map<String, dynamic>> _rows = [];
  String _error = '';
  bool _loading = true;
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    _load();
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

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Parchi orders'), actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ]),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(padding: const EdgeInsets.all(12), children: [
                  if (_error.isNotEmpty) Text(_error, style: const TextStyle(color: Colors.red)),
                  if (!_enabled) const Text('Parchi order abhi admin ne band kiya hua hai.'),
                  if (_rows.isEmpty && _error.isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(24), child: Text('Koi parchi nahi.', textAlign: TextAlign.center)),
                  for (final p in _rows)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.receipt_long_outlined, color: kTeal),
                        title: Text('${p['customer']}'),
                        subtitle: Text(p['status'] == 'accepted'
                            ? 'Order #${p['order_no']}'
                            : _labels['${p['status']}'] ?? '${p['status']}'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await Navigator.of(context)
                              .push<void>(MaterialPageRoute<void>(builder: (_) => _ParchiDetail(p)));
                          await _load();
                        },
                      ),
                    ),
                ]),
              ),
      );
}

class _Line {
  final TextEditingController name, qty, price;
  _Line([Map<dynamic, dynamic>? i])
      : name = TextEditingController(text: '${i?['name'] ?? ''}'),
        qty = TextEditingController(text: '${i?['qty'] ?? ''}'),
        price = TextEditingController(text: '${i?['price'] ?? ''}');
  bool get empty => name.text.trim().isEmpty && price.text.trim().isEmpty;
  void dispose() {
    name.dispose();
    qty.dispose();
    price.dispose();
  }
}

class _ParchiDetail extends StatefulWidget {
  final Map<String, dynamic> p;
  const _ParchiDetail(this.p);

  @override
  State<_ParchiDetail> createState() => _ParchiDetailState();
}

class _ParchiDetailState extends State<_ParchiDetail> {
  late final List<_Line> _lines = [
    for (final i in (widget.p['items'] as List? ?? const [])) _Line(i as Map),
  ];
  late final _note = TextEditingController(text: '${widget.p['vendor_note'] ?? ''}');
  bool _busy = false;

  bool get _open => widget.p['status'] == 'sent' || widget.p['status'] == 'quoted';
  double get _total => _lines.fold(0.0, (a, l) => a + (double.tryParse(l.price.text.trim()) ?? 0));

  @override
  void initState() {
    super.initState();
    if (_lines.isEmpty) _lines.add(_Line());
  }

  @override
  void dispose() {
    for (final l in _lines) {
      l.dispose();
    }
    _note.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      setState(() => _busy = false);
    }
  }

  Future<void> _reject() async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: const Text('Parchi mana karein?'), actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan')),
            ]));
    if (ok == true) await _run(() => Api.parchiReject((widget.p['id'] as num).toInt(), _note.text.trim()));
  }

  Widget _field(TextEditingController c, String label, {int flex = 1, bool number = false}) => Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.only(right: 6),
          child: TextField(
            controller: c,
            enabled: _open,
            keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: label, isDense: true),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return Scaffold(
      appBar: AppBar(title: Text('${p['customer']}')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Text('${p['phone']}\n${p['address']}'),
        if ('${p['note']}'.isNotEmpty) Text('Customer: ${p['note']}'),
        const SizedBox(height: 8),
        SizedBox(
          height: 280,
          child: InteractiveViewer(
            maxScale: 5,
            child: Image.network(Api.absUrl('${p['image']}'),
                fit: BoxFit.contain, errorBuilder: (_, __, ___) => const Center(child: Text('Photo nahi khuli'))),
          ),
        ),
        const Text('Har line mein us item ki KUL qeemat likhein (photo zoom ho sakti hai).'),
        for (var i = 0; i < _lines.length; i++)
          Row(key: ObjectKey(_lines[i]), children: [
            _field(_lines[i].name, 'Item', flex: 4),
            _field(_lines[i].qty, 'Miqdaar', flex: 2),
            _field(_lines[i].price, 'Rs.', flex: 2, number: true),
          ]),
        if (_open)
          TextButton.icon(
              onPressed: () => setState(() => _lines.add(_Line())),
              icon: const Icon(Icons.add),
              label: const Text('Aur item')),
        Text('Items: Rs. ${_total.toStringAsFixed(0)} (delivery fee alag lagegi)',
            style: const TextStyle(fontWeight: FontWeight.bold)),
        TextField(
            controller: _note,
            enabled: _open,
            maxLength: 300,
            decoration: const InputDecoration(labelText: 'Customer ke liye note (optional)')),
        if (_open) ...[
          FilledButton(
            onPressed: _busy
                ? null
                : () => _run(() => Api.parchiQuote(
                    (p['id'] as num).toInt(),
                    [
                      for (final l in _lines)
                        if (!l.empty)
                          {'name': l.name.text.trim(), 'qty': l.qty.text.trim(), 'price': l.price.text.trim()}
                    ],
                    _note.text.trim())),
            child: Text(_busy ? 'Bhej rahe hain...' : 'Qeemat bhejein'),
          ),
          TextButton(onPressed: _busy ? null : _reject, child: const Text('Mana karein')),
        ],
      ]),
    );
  }
}
