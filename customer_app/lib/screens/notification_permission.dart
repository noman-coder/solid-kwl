import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../theme.dart';
import 'permissions_help.dart';

/// Shown once after login: a clear notification-permission screen (the Android 13+ system prompt comes right after this).
/// Tapping "Later" will not show it again - you can turn it on any time from Account > Notification help.
class NotificationPermissionScreen extends StatefulWidget {
  const NotificationPermissionScreen({super.key});

  @override
  State<NotificationPermissionScreen> createState() => _NotificationPermissionScreenState();
}

class _NotificationPermissionScreenState extends State<NotificationPermissionScreen> {
  bool _busy = false;
  bool _granted = false;
  String? _note;

  Future<void> _allow() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    PermissionStatus? st;
    try {
      st = await Permission.notification.request();
    } catch (_) {}
    if (!mounted) return;
    if (st != null && st.isGranted) {
      setState(() {
        _busy = false;
        _granted = true;
      });
      return;
    }
    if (st != null && st.isPermanentlyDenied) {
      await openAppSettings();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = 'Turn on Notifications in Settings, then come back.';
      });
      return;
    }
    setState(() {
      _busy = false;
      _note = 'Permission was not granted. You can turn it on later from Account > Notification help.';
    });
  }

  void _openBattery() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const PermissionsHelpScreen()),
    );
  }

  Widget _point(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: kOrange, size: 22),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 15, height: 1.35, color: kInk))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 18),
                      Center(
                        child: CircleAvatar(
                          radius: 48,
                          backgroundColor: kOrangeSoft,
                          child: Icon(_granted ? Icons.check_circle_rounded : Icons.notifications_active_rounded,
                              size: 54, color: kOrange),
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        _granted ? 'Alerts are on' : 'Know your order status instantly',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w900, color: kInk),
                      ),
                      const SizedBox(height: 18),
                      if (!_granted) ...[
                        _point(Icons.phonelink_lock_outlined, 'Get order alerts even when the app is closed or the screen is locked.'),
                        _point(Icons.two_wheeler_outlined, 'Order accepted, ready, rider assigned and arrived - you hear about everything.'),
                        _point(Icons.touch_app_outlined, 'Tap an alert to open that exact order.'),
                      ] else ...[
                        const Text(
                          'Order alerts are now on. One last thing: please also set "Battery: Unrestricted", '
                          'otherwise some phones close the app in the background and alerts arrive late.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 15, height: 1.4, color: kInk),
                        ),
                      ],
                      if (_note != null) ...[
                        const SizedBox(height: 14),
                        Text(_note!,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.orange.shade800, fontWeight: FontWeight.w600)),
                      ],
                    ],
                  ),
                ),
              ),
              if (!_granted) ...[
                FilledButton(
                  onPressed: _busy ? null : _allow,
                  child: Text(_busy ? 'One moment...' : 'Allow'),
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: const Text('Later'),
                ),
              ] else ...[
                FilledButton(onPressed: _openBattery, child: const Text('View battery settings')),
                const SizedBox(height: 6),
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('OK')),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
