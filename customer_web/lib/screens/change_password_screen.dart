import 'package:flutter/material.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../services/push.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/notice_card.dart';

/// Phase C15: change password. On success other phones are logged out; this phone stays logged in.
class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  bool _show = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final c = AppScope.read(context).customer;
    if (_current.text.isEmpty) return setState(() => _error = 'Enter your current password.');
    final problem = passwordProblem(_new.text, [c?.name ?? '', c?.phone ?? '']);
    if (problem != null) return setState(() => _error = problem);
    if (_new.text != _confirm.text) return setState(() => _error = 'Enter the same new password in both fields.');
    setState(() {
      _busy = true;
      _error = null;
    });
    final state = AppScope.read(context);
    try {
      final msg = await Api.changePassword(
        current: _current.text,
        next: _new.text,
        confirm: _confirm.text,
        pushToken: Push.token,
      );
      state.say(msg.isEmpty ? 'Password changed.' : msg);
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Change password')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ContentWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const NoticeCard(
                    level: NoticeLevel.info,
                    text: 'After you change your password, you will be logged out on your other phones. This phone stays logged in.',
                  ),
                  const SizedBox(height: 16),
                  _field(_current, 'Current password'),
                  const SizedBox(height: 12),
                  _field(_new, 'New password'),
                  const SizedBox(height: 12),
                  _field(_confirm, 'Confirm new password', last: true),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _show = !_show),
                      icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                      label: Text(_show ? 'Hide' : 'Show'),
                    ),
                  ),
                  if (_error != null) ...[
                    NoticeCard(level: NoticeLevel.error, text: _error!),
                    const SizedBox(height: 12),
                  ],
                  BusyButton(label: 'Change password', busy: _busy, onPressed: _submit, icon: Icons.lock_reset_rounded),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String label, {bool last = false}) => TextField(
        controller: c,
        obscureText: !_show,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onSubmitted: last ? (_) => _submit() : null,
        decoration: InputDecoration(labelText: label, prefixIcon: const Icon(Icons.lock_outline)),
      );
}
