import 'dart:async';
import 'dart:io' show HttpOverrides;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'screens/shell.dart';
import 'screens/splash_screen.dart';
import 'services/app_state.dart';
import 'services/crash_report.dart';
import 'services/net_fix.dart';
import 'services/usage_tracker.dart';
import 'services/push.dart';
import 'theme.dart';
import 'utils.dart' show kAppName;
import 'widgets/crash_view.dart';

Future<void> main() async {
  // Crash safety: no unexpected error should close the app (it is logged and the app keeps running)
  runZonedGuarded<Future<void>>(() async {
    WidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = DnsFallbackOverrides(); // falls back to DoH when the ISP DNS is broken
    await DnsFallbackOverrides.start(); // local HTTPS tunnel (for DoH)
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      debugPrint('FlutterError: ${details.exceptionAsString()}');
      CrashReport.flutter(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Uncaught: $error');
      CrashReport.error(error, stack);
      return true; // handled - the app will not close
    };
    ErrorWidget.builder = (details) => kDebugMode ? ErrorWidget(details.exception) : const CrashView();
    unawaited(Push.init()); // Firebase + notification channels (silently skipped if not configured)
    final state = AppState();
    unawaited(state.init()); // read the token / saved customer (the splash is shown until then)
    runApp(CustomerApp(state: state));
    UsageTracker.instance.start(); // usage time: sirf jab app screen par ho
  }, (error, stack) {
    debugPrint('Zone error: $error');
    CrashReport.error(error, stack);
  });
}

class CustomerApp extends StatelessWidget {
  final AppState state;
  const CustomerApp({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: MaterialApp(
        title: kAppName,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        // Keep the layout intact even with a very large phone text size (never scales above 1.3)
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: 0.9,
          maxScaleFactor: 1.3,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const _Gate(),
      ),
    );
  }
}

/// Animated splash (shown at least [_kSplashMin] so the branding is seen), then the shell
/// (the shell opens for guests and logged-in customers alike).
const Duration _kSplashMin = Duration(milliseconds: 2800);

class _Gate extends StatefulWidget {
  const _Gate();

  @override
  State<_Gate> createState() => _GateState();
}

class _GateState extends State<_Gate> {
  bool _minDone = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_kSplashMin, () {
      if (mounted) setState(() => _minDone = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final showSplash = state.booting || !_minDone;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 400),
      child: showSplash ? const SplashScreen(key: ValueKey('splash')) : const CustomerShell(key: ValueKey('shell')),
    );
  }
}
