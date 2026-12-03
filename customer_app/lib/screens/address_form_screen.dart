import 'package:flutter/material.dart';

import '../models/account.dart';
import '../services/api.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/notice_card.dart';

/// Phase C15: naya address ya purana badlo. Kamyab hone par `AddressListData` ke saath pop hota hai.
class AddressFormScreen extends StatefulWidget {
  final SavedAddress? address; // null = naya
  final String defaultName;
  final String defaultPhone;
  const AddressFormScreen({super.key, this.address, this.defaultName = '', this.defaultPhone = ''});

  @override
  State<AddressFormScreen> createState() => _AddressFormScreenState();
}

class _AddressFormScreenState extends State<AddressFormScreen> {
  late final TextEditingController _name;
  late final TextEditingController _phone;
  late final TextEditingController _alt;
  late final TextEditingController _line1;
  late final TextEditingController _city;
  late final TextEditingController _postal;
  late final TextEditingController _landmark;
  late String _type;
  late bool _default;
  bool _busy = false;
  String? _error;
  String? _errorCode;

  bool get _editing => widget.address != null;

  @override
  void initState() {
    super.initState();
    final a = widget.address;
    _name = TextEditingController(text: a?.fullName ?? widget.defaultName);
    _phone = TextEditingController(text: a?.phone ?? widget.defaultPhone);
    _alt = TextEditingController(text: a?.alternatePhone ?? '');
    _line1 = TextEditingController(text: a?.line1 ?? '');
    _city = TextEditingController(text: a?.city ?? '');
    _postal = TextEditingController(text: a?.postalCode ?? '');
    _landmark = TextEditingController(text: a?.landmark ?? '');
    _type = (a?.type.isNotEmpty ?? false) ? a!.type : 'home';
    _default = a?.isDefault ?? false;
  }

  @override
  void dispose() {
    for (final c in [_name, _phone, _alt, _line1, _city, _postal, _landmark]) {
      c.dispose();
    }
    super.dispose();
  }

  void _fail(String code, String msg) => setState(() {
        _errorCode = code;
        _error = msg;
      });

  Future<void> _save() async {
    if (_name.text.trim().length < 3) return _fail('name', 'Poora naam likhein.');
    if (!isValidPhone(_phone.text)) return _fail('phone', 'Sahi phone number likhein (03XXXXXXXXX).');
    if (_alt.text.trim().isNotEmpty && !isValidPhone(_alt.text)) {
      return _fail('alternate_phone', 'Doosra phone number sahi likhein.');
    }
    if (_line1.text.trim().length < 5) return _fail('address', 'Poora address likhein (ghar / gali / mohalla).');
    if (_city.text.trim().isEmpty) return _fail('city', 'Shehar likhein.');
    setState(() {
      _busy = true;
      _error = null;
      _errorCode = null;
    });
    try {
      final r = await Api.saveAddress({
        'address_type': _type,
        'full_name': _name.text.trim(),
        'phone': _phone.text.trim(),
        'alternate_phone': _alt.text.trim(),
        'address_line_1': _line1.text.trim(),
        'city': _city.text.trim(),
        'postal_code': _postal.text.trim(),
        'landmark': _landmark.text.trim(),
        'is_default': _default,
      }, id: widget.address?.id);
      if (mounted) Navigator.of(context).pop(r);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
        _errorCode = e.code;
      });
    }
  }

  InputDecoration _dec(String label, String code, IconData icon, {String? hint}) => InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon),
        counterText: '',
        errorText: _errorCode == code ? _error : null,
      );

  @override
  Widget build(BuildContext context) {
    const fieldGap = SizedBox(height: 12);
    final shown = const ['name', 'phone', 'alternate_phone', 'address', 'city', 'postal_code'];
    return Scaffold(
      appBar: AppBar(title: Text(_editing ? 'Address badlein' : 'Naya address')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ContentWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final t in const [['home', 'Ghar'], ['office', 'Office'], ['other', 'Doosra']])
                        ChoiceChip(
                          label: Text(t[1]),
                          selected: _type == t[0],
                          selectedColor: kOrangeSoft,
                          onSelected: (_) => setState(() => _type = t[0]),
                        ),
                    ],
                  ),
                  fieldGap,
                  TextField(
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    maxLength: 100,
                    decoration: _dec('Wasool karne wale ka naam', 'name', Icons.person_outline),
                  ),
                  fieldGap,
                  TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    maxLength: 20,
                    decoration: _dec('Phone', 'phone', Icons.phone_outlined, hint: '03XXXXXXXXX'),
                  ),
                  fieldGap,
                  TextField(
                    controller: _alt,
                    keyboardType: TextInputType.phone,
                    maxLength: 20,
                    decoration: _dec('Doosra phone (zaroori nahi)', 'alternate_phone', Icons.phone_forwarded_outlined),
                  ),
                  fieldGap,
                  TextField(
                    controller: _line1,
                    textCapitalization: TextCapitalization.sentences,
                    maxLines: 2,
                    maxLength: 250,
                    decoration: _dec('Address (ghar no, gali, mohalla)', 'address', Icons.home_outlined),
                  ),
                  fieldGap,
                  TextField(
                    controller: _city,
                    textCapitalization: TextCapitalization.words,
                    maxLength: 80,
                    decoration: _dec('Shehar', 'city', Icons.location_city_outlined),
                  ),
                  fieldGap,
                  TextField(
                    controller: _postal,
                    keyboardType: TextInputType.number,
                    maxLength: 10,
                    decoration: _dec('Postal code (zaroori nahi)', 'postal_code', Icons.markunread_mailbox_outlined),
                  ),
                  fieldGap,
                  TextField(
                    controller: _landmark,
                    maxLength: 150,
                    decoration: const InputDecoration(
                      labelText: 'Nishani (zaroori nahi)',
                      hintText: 'Masjid / dukaan ke saath',
                      prefixIcon: Icon(Icons.flag_outlined),
                      counterText: '',
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: kOrange,
                    title: const Text('Default address banayein'),
                    subtitle: const Text('Checkout mein pehle yehi dikhega'),
                    value: _default,
                    onChanged: (widget.address?.isDefault ?? false) ? null : (v) => setState(() => _default = v),
                  ),
                  if (_error != null && !shown.contains(_errorCode)) ...[
                    NoticeCard(level: NoticeLevel.error, text: _error!),
                    const SizedBox(height: 12),
                  ],
                  BusyButton(label: 'Save karein', busy: _busy, onPressed: _save, icon: Icons.check_rounded),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
