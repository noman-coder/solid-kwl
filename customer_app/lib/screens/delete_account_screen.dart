import 'package:flutter/material.dart';

import '../services/api.dart';
import '../services/app_state.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/notice_card.dart';

/// Phase C15: account hatao (web jaisa). Password + tasdeeq chahiye; chalta hua order ho to server mana karta hai.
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
  bool _blocked = false; // chalta hua order

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    if (_password.text.isEmpty) return setState(() => _error = 'Apna password likhein.');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Akhri tasdeeq'),
        content: const Text('Aap ka account aur zaati data hamesha ke liye hat jayega. Yeh wapas nahi ho sakta.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nahi')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Account hata dein'),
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
      state.say('Aap ka account hata diya gaya hai.');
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
      appBar: AppBar(title: const Text('Account hatayein')),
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
                    text: 'Account hatane par aap ka naam, phone, email, pate aur login hat jate hain. '
                        'Purane orders ka hisaab store ke records mein rehta hai. Chalta hua order ho to account nahi hat sakta.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'Apna password', prefixIcon: Icon(Icons.lock_outline)),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _confirm,
                    onChanged: (v) => setState(() => _confirm = v == true),
                    title: const Text('Main samajhta/samajhti hoon ke yeh wapas nahi ho sakta.'),
                  ),
                  if (_error != null) ...[
                    NoticeCard(level: _blocked ? NoticeLevel.warn : NoticeLevel.error, text: _error!),
                    const SizedBox(height: 12),
                  ],
                  BusyButton(
                    label: 'Account hata dein',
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
