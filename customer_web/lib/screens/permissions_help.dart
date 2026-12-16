import 'package:flutter/material.dart';

/// WEB version: there is nothing to configure (no push / battery settings on the web).
class PermissionsHelpScreen extends StatelessWidget {
  const PermissionsHelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Push notifications are available in the mobile app. '
            'On the web, please open My Orders to see the latest status.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
