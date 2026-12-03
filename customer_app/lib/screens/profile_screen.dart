import 'package:flutter/material.dart';

import '../models/account.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/notice_card.dart';
import '../widgets/skeleton.dart';

/// Phase C15: profile edit. Phone badla nahi ja sakta; email badli to dobara verify hoga.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  ProfileData? _data;
  String _gender = '';
  DateTime? _dob;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  String? _error;
  String? _errorCode;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final p = await Api.profile();
      if (!mounted) return;
      _fill(p);
      setState(() {
        _data = p;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = e.message;
      });
    }
  }

  void _fill(ProfileData p) {
    _name.text = p.customer.name;
    _email.text = p.customer.email;
    _gender = p.gender;
    _dob = DateTime.tryParse(p.dateOfBirth);
  }

  String get _dobText =>
      _dob == null ? '' : '${_dob!.year}-${_dob!.month.toString().padLeft(2, '0')}-${_dob!.day.toString().padLeft(2, '0')}';

  Future<void> _pickDob() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _dob ?? DateTime(now.year - 25),
      firstDate: DateTime(1900),
      lastDate: now,
      helpText: 'Tareekh-e-paidaish',
    );
    if (d != null) setState(() => _dob = d);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final email = _email.text.trim();
    if (name.length < 3) return setState(() {
      _error = 'Poora naam likhein (kam az kam 3 harf).';
      _errorCode = 'name';
    });
    if (!isValidEmail(email)) return setState(() {
      _error = 'Sahi email likhein.';
      _errorCode = 'email';
    });
    setState(() {
      _saving = true;
      _error = null;
      _errorCode = null;
    });
    final state = AppScope.read(context);
    try {
      final p = await Api.saveProfile(name: name, email: email, gender: _gender, dateOfBirth: _dobText);
      if (!mounted) return;
      state.setCustomer(p.customer);
      state.say('Profile save ho gayi.');
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
        _errorCode = e.code;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Meri profile')),
      body: SafeArea(
        child: _loading
            ? const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 4, height: 64))
            : _data == null
                ? EmptyState(
                    icon: Icons.cloud_off_rounded,
                    title: 'Profile nahi khul saki',
                    message: _loadError,
                    action: FilledButton(onPressed: _load, child: const Text('Dobara koshish')),
                  )
                : _form(),
      ),
    );
  }

  Widget _form() {
    final c = _data!.customer;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                maxLength: 100,
                decoration: InputDecoration(
                  labelText: 'Poora naam',
                  counterText: '',
                  prefixIcon: const Icon(Icons.person_outline),
                  errorText: _errorCode == 'name' ? _error : null,
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: c.phone,
                enabled: false,
                decoration: const InputDecoration(
                  labelText: 'Phone (badla nahi ja sakta)',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Email',
                  prefixIcon: const Icon(Icons.mail_outline),
                  helperText: 'Email badli to dobara verify karni hogi.',
                  errorText: (_errorCode == 'email' || _errorCode == 'email_exists') ? _error : null,
                ),
              ),
              const SizedBox(height: 16),
              const Text('Gender (zaroori nahi)', style: TextStyle(fontWeight: FontWeight.w700, color: kInk)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final g in const [['male', 'Mard'], ['female', 'Aurat'], ['other', 'Doosra']])
                    ChoiceChip(
                      label: Text(g[1]),
                      selected: _gender == g[0],
                      selectedColor: kOrangeSoft,
                      onSelected: (v) => setState(() => _gender = v ? g[0] : ''),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _pickDob,
                icon: const Icon(Icons.cake_outlined),
                label: Text(_dob == null ? 'Tareekh-e-paidaish (zaroori nahi)' : dateText(_dobText)),
              ),
              if (_dob != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(onPressed: () => setState(() => _dob = null), child: const Text('Tareekh hatao')),
                ),
              if (_error != null && !const ['name', 'email', 'email_exists'].contains(_errorCode)) ...[
                const SizedBox(height: 8),
                NoticeCard(level: NoticeLevel.error, text: _error!),
              ],
              const SizedBox(height: 20),
              BusyButton(label: 'Save karein', busy: _saving, onPressed: _save, icon: Icons.check_rounded),
            ],
          ),
        ),
      ],
    );
  }
}
