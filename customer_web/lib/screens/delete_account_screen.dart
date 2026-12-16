import 'package:flutter/material.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/notice_card.dart';

/// Phase C15: delete account (same as the web). Needs password + confirmation; the server refuses if an order is in progress.
class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key});

  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  final _password = TextEditingController();
  bool _confirm = false;
  bool _busy = false;
  String? _error;
  bool _blocked = false; // order in progress

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    if (_password.text.isEmpty) return setState(() => _error = 'Enter your password.');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Final confirmation'),
        content: const Text('Your account and personal data will be removed permanently. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('No')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _blocked = false;
    });
    final state = AppScope.read(context);
    final nav = Navigator.of(context);
    try {
      await Api.deleteAccount(_password.text);
      await state.accountDeleted();
      nav.popUntil((r) => r.isFirst);
      state.say('Your account has been deleted.');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
        _blocked = e.code == 'active_order';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Delete account')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ContentWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const NoticeCard(
                    level: NoticeLevel.warn,
                    text: 'Deleting your account removes your name, phone, email, addresses and login. '
                        'Past orders stay in the store records. You cannot delete your account while an order is in progress.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'Your password', prefixIcon: Icon(Icons.lock_outline)),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _confirm,
                    onChanged: (v) => setState(() => _confirm = v == true),
                    title: const Text('I understand that this cannot be undone.'),
                  ),
                  if (_error != null) ...[
                    NoticeCard(level: _blocked ? NoticeLevel.warn : NoticeLevel.error, text: _error!),
                    const SizedBox(height: 12),
                  ],
                  BusyButton(
                    label: 'Delete account',
                    busy: _busy,
                    onPressed: _confirm ? _delete : null,
                    icon: Icons.delete_forever_outlined,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
