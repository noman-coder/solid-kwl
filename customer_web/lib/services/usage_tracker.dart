import 'dart:async';

import 'package:flutter/widgets.dart';

import 'api.dart';

/// Usage time: app jab SCREEN PAR KHULI ho (foreground) tab har 30 second server ko chhota ping.
/// App minimize / band / phone lock ho to timer ruk jata hai - background mein kuch nahi bheja jata
/// (Play policy ke mutabiq). Login na ho to bhi kuch nahi jata. Koi error user ko nahi dikhta.
class UsageTracker with WidgetsBindingObserver {
  UsageTracker._();
  static final UsageTracker instance = UsageTracker._();

  static const Duration _every = Duration(seconds: 30);
  Timer? _timer;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _resume();
  }

  void _resume() {
    _timer?.cancel();
    unawaited(Api.usagePing());
    _timer = Timer.periodic(_every, (_) => unawaited(Api.usagePing()));
  }

  void _pause() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resume();
    } else {
      _pause();
    }
  }
}
