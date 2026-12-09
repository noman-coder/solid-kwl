import 'package:flutter/services.dart';

/// Play Integrity token (Android native code `IntegrityChannel.kt` se, build par tool/patch_integrity.py lagata hai).
/// Koi bhi galti (side-load, emulator, Play Services nahi, net nahi) -> null. App phir bhi request bhejti hai,
/// faisla server karta hai (PLAY_INTEGRITY_MODE: off / monitor / enforce).
class Integrity {
  static const MethodChannel _ch = MethodChannel('kconn/integrity');

  /// Google Cloud project number (optional): --dart-define=INTEGRITY_PROJECT=123456789
  static const String _project = String.fromEnvironment('INTEGRITY_PROJECT', defaultValue: '');

  static Future<String?> token(String nonce) async {
    try {
      final t = await _ch.invokeMethod<String>('token', {
        'nonce': nonce,
        'project': int.tryParse(_project) ?? 0,
      }).timeout(const Duration(seconds: 12));
      return (t == null || t.isEmpty) ? null : t;
    } catch (_) {
      return null;
    }
  }
}
