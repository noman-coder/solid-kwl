import 'package:flutter/material.dart';

/// The app icon (rounded corners), shown on login / splash.
class AppLogo extends StatelessWidget {
  final double size;
  const AppLogo({super.key, this.size = 96});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.23),
      child: Image.asset('assets/icon/app_icon.png', width: size, height: size, fit: BoxFit.cover),
    );
  }
}
