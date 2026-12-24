import 'package:flutter/material.dart';

import '../contact.dart';
import '../utils.dart';

/// Floating WhatsApp button: opens a chat with the office number.
class WhatsappButton extends StatelessWidget {
  const WhatsappButton({super.key});

  static Future<void> open(BuildContext context) async {
    final ok = await openUrl(kOfficeWhatsappUrl);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Could not open WhatsApp. Please call $kOfficePhoneText.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton(
      heroTag: 'whatsapp_fab',
      mini: true,
      tooltip: 'Chat on WhatsApp',
      backgroundColor: const Color(0xFF128C4A),
      foregroundColor: Colors.white,
      onPressed: () => open(context),
      child: const Icon(Icons.chat_rounded),
    );
  }
}
