import 'package:flutter/material.dart';

/// If a widget fails while building, show a clean, short message instead of the red/black screen
/// (in release, Flutter's default looks bad). The rest of the app keeps running.
class CrashView extends StatelessWidget {
  const CrashView({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      color: const Color(0xFFFAF7F4),
      padding: const EdgeInsets.all(20),
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline_rounded, size: 40, color: Colors.black38),
          SizedBox(height: 8),
          Text('This section could not be opened',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: Colors.black87, decoration: TextDecoration.none)),
          SizedBox(height: 4),
          Text('Go back and try again.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.black54, decoration: TextDecoration.none)),
        ],
      ),
    );
  }
}
