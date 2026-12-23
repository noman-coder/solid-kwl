import 'package:flutter/material.dart';

import '../contact.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/whatsapp_button.dart';

/// Our Team: the people behind the app and the office contact.
class TeamScreen extends StatelessWidget {
  const TeamScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Our Team')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 18, 14, 24),
          child: ContentWidth(
            maxWidth: 600,
            shrinkHeight: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _member('Baqir Bhatti', 'Founder & CEO'),
                _member('Hammad Yaseen', 'Order Management'),
                _member('Mujtaba Ali', 'Office Management'),
                const SizedBox(height: 8),
                const Text('Office contact',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
                const SizedBox(height: 4),
                const Text(kOfficePhoneText, style: TextStyle(color: kMuted)),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => openUrl('tel:$kOfficePhoneDial'),
                  icon: const Icon(Icons.call_rounded),
                  label: const Text('Call office'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => WhatsappButton.open(context),
                  icon: const Icon(Icons.chat_rounded),
                  label: const Text('Chat on WhatsApp'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _member(String name, String role) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kBorder),
        boxShadow: kSoftShadow,
      ),
      child: ListTile(
        leading: const CircleAvatar(
          backgroundColor: kOrangeSoft,
          child: Icon(Icons.person_rounded, color: kOrangeDark),
        ),
        title: Text(name, style: const TextStyle(color: kInk, fontWeight: FontWeight.w800)),
        subtitle: Text(role, style: const TextStyle(color: kMuted)),
      ),
    );
  }
}
