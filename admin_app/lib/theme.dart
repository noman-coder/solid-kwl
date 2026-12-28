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
    scaffoldBackgroundColor: const Color(0xFFF6F7F9),
    appBarTheme: const AppBarTheme(
        backgroundColor: red,
        foregroundColor: Colors.white,
        elevation: 0,
        titleTextStyle: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)))),
    navigationBarTheme: const NavigationBarThemeData(backgroundColor: Colors.white, indicatorColor: Color(0x22C8161D), elevation: 8),
    chipTheme: const ChipThemeData(backgroundColor: Colors.white, selectedColor: Color(0x22C8161D), shape: StadiumBorder()),
    cardTheme: CardThemeData(
        color: Colors.white, elevation: 1, shadowColor: const Color(0x22000000), margin: const EdgeInsets.symmetric(vertical: 6), shape: shape),
    inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.all(16),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFE3E5E8)))),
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

Color statusColor(String s) {
  final t = s.toLowerCase();
  if (t.contains('cancel') || t.contains('block') || t.contains('suspend')) return red;
  if (t.contains('pending')) return const Color(0xFFD97706);
  if (t.contains('deliver') || t.contains('active')) return const Color(0xFF15803D);
  return const Color(0xFF1D4ED8);
}

class Badge2 extends StatelessWidget {
  final String text;
  const Badge2(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: statusColor(text).withValues(alpha: .12), borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(color: statusColor(text), fontSize: 12, fontWeight: FontWeight.w700)));
}
