import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

/// Sends errors to Firebase Crashlytics. These errors do not close the app, so they are recorded as "non-fatal".
/// Native crashes are collected by Crashlytics on its own.
/// Without the Firebase config (or before Firebase has started) nothing is sent.
class CrashReport {
  static bool get _on => !kDebugMode && Firebase.apps.isNotEmpty;

  static void flutter(FlutterErrorDetails details) {
    if (details.silent) return; // e.g. an image that could not be downloaded
    try {
      if (_on) unawaited(FirebaseCrashlytics.instance.recordFlutterError(details).catchError((Object _) {}));
    } catch (_) {} // reporting must never cause a new error
  }

  static void error(Object error, StackTrace stack) {
    try {
      if (_on) unawaited(FirebaseCrashlytics.instance.recordError(error, stack).catchError((Object _) {}));
    } catch (_) {}
  }
}
