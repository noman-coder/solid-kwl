import 'package:flutter/material.dart';

const red = Color(0xFFC8161D), darkRed = Color(0xFF8E0E14);
const redGradient = LinearGradient(colors: [Color(0xFFE5252A), darkRed], begin: Alignment.topLeft, end: Alignment.bottomRight);

class _Slide extends PageTransitionsBuilder {
  const _Slide();
  @override
  Widget buildTransitions<T>(route, context, animation, secondary, child) {
    final a = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
    return FadeTransition(
        opacity: a, child: SlideTransition(position: Tween(begin: const Offset(.15, 0), end: Offset.zero).animate(a), child: child));
  }
}

ThemeData adminTheme() {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
  return ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: red).copyWith(primary: red, surface: Colors.white),
    scaffoldBackgroundColor: const Color(0xFFFBF5F5),
    appBarTheme: const AppBarTheme(backgroundColor: red, foregroundColor: Colors.white, centerTitle: true),
    cardTheme: CardThemeData(
        color: Colors.white, elevation: 2, shadowColor: const Color(0x33C8161D), margin: const EdgeInsets.symmetric(vertical: 6), shape: shape),
    inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.all(16),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14))),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: shape, minimumSize: const Size(96, 48))),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {TargetPlatform.android: _Slide()}),
  );
}

/// Neeche se halka sa ubharta hua animation
class Appear extends StatelessWidget {
  final Widget child;
  final int index;
  const Appear({required this.child, this.index = 0, super.key});
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 350 + 60 * (index > 8 ? 8 : index)),
      curve: Curves.easeOutCubic,
      builder: (_, v, c) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, 24 * (1 - v)), child: c)),
      child: child);
}

class FadeCard extends StatelessWidget {
  final Widget child;
  const FadeCard({required this.child, super.key});
  @override
  Widget build(BuildContext context) => Appear(child: Card(child: child));
}
