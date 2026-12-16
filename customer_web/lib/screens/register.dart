import 'package:flutter/material.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/auth_scaffold.dart';
import '../widgets/busy_button.dart';
import '../widgets/notice_card.dart';
import 'otp.dart';

/// New account (follows the rules of the server `api/customer/register/`). On success the user is logged in,
/// then (optionally) the phone verification screen is shown, and finally `Navigator.pop(true)`.
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});
  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _city = TextEditingController();
  final _address = TextEditingController();
  final _pass = TextEditingController();
  final _confirm = TextEditingController();
  bool _hide = true;
  bool _accept = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    _city.dispose();
    _address.dispose();
    _pass.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return; // no duplicate account on double tap
    FocusScope.of(context).unfocus();
    if (!(_form.currentState?.validate() ?? false)) return;
    if (!_accept) {
      setState(() => _error = 'Please accept the Privacy Policy to create an account.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await Api.register(
        fullName: _name.text.trim(),
        phone: _phone.text.trim(),
        email: _email.text.trim(),
        city: _city.text.trim(),
        address: _address.text.trim(),
        password: _pass.text,
        confirmPassword: _confirm.text,
      );
      if (!mounted) return;
      AppScope.read(context).onAuthenticated(r.customer, message: r.message);
      // Phone verification (OTP): can be skipped with "Later"; if it is required before an order, checkout will ask again
      await Navigator.of(context)
          .push<bool>(MaterialPageRoute<bool>(builder: (_) => const OtpScreen(skippable: true)));
      if (mounted) Navigator.of(context).pop(true);
      return;
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return AuthScaffold(
      appBarTitle: 'New account',
      showLogo: false,
      title: 'Create account',
      subtitle: 'A few details, then start ordering',
      children: [
        Form(
          key: _form,
          child: AutofillGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.name],
                  decoration: const InputDecoration(
                      labelText: 'Full name', prefixIcon: Icon(Icons.person_outline)),
                  validator: (v) => (v ?? '').trim().length < 3 ? 'Enter your full name' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.telephoneNumber],
                  decoration: const InputDecoration(
                      labelText: 'Phone (03xx...)', prefixIcon: Icon(Icons.phone_outlined)),
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.isEmpty) return 'Enter your phone number';
                    if (!isValidPhone(t)) return 'Enter a valid phone number (03XXXXXXXXX)';
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  decoration: const InputDecoration(
                      labelText: 'Email (the OTP will be sent here)', prefixIcon: Icon(Icons.mail_outline)),
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.isEmpty) return 'Email is required (for the OTP)';
                    if (!isValidEmail(t)) return 'Enter a valid email';
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _city,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.addressCity],
                  decoration: const InputDecoration(
                      labelText: 'City', prefixIcon: Icon(Icons.location_city_outlined)),
                  validator: (v) => (v ?? '').trim().isEmpty ? 'Enter your city' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _address,
                  minLines: 2,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.fullStreetAddress],
                  decoration: const InputDecoration(
                      labelText: 'Full address (house / street / area)',
                      prefixIcon: Icon(Icons.home_outlined)),
                  validator: (v) => (v ?? '').trim().length < 10 ? 'Enter your full address' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _pass,
                  obscureText: _hide,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: InputDecoration(
                    labelText: 'Password',
                    helperText: 'At least $kMinPassword characters, with letters and numbers',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      tooltip: _hide ? 'Show password' : 'Hide password',
                      icon: Icon(_hide ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setState(() => _hide = !_hide),
                    ),
                  ),
                  validator: (v) => passwordProblem(v ?? '', [_name.text, _phone.text, _email.text]),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _confirm,
                  obscureText: _hide,
                  textInputAction: TextInputAction.done,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: const InputDecoration(
                      labelText: 'Confirm password', prefixIcon: Icon(Icons.lock_outline)),
                  validator: (v) => v != _pass.text ? 'Both passwords must match' : null,
                  onFieldSubmitted: (_) => _submit(),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          value: _accept,
          onChanged: _busy ? null : (v) => setState(() => _accept = v ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          dense: true,
          activeColor: kOrange,
          title: const Text('I agree to the Privacy Policy', style: TextStyle(fontSize: 14)),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => openUrl(Api.absUrl('/privacy-policy/')),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: const Text('Read the Privacy Policy'),
          ),
        ),
        if (_error != null) ...[
          NoticeCard(text: _error!, level: NoticeLevel.error),
          const SizedBox(height: 12),
        ],
        BusyButton(label: 'Create account', busy: _busy, onPressed: _submit),
      ],
    );
  }
}
