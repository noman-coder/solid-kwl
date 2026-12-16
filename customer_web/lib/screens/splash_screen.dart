import 'package:flutter/material.dart';

import '../theme.dart';
import '../utils.dart' show kAppName;
import '../widgets/app_logo.dart';

/// Branding text of the opening screen (the app name itself comes from kAppName / the workflow's APP_NAME).
const String kSplashTagline = 'Every shop in your city, at your doorstep';
const String kDevName = 'M.Noman Ikram';
const String kDevBrand = 'A.Hadi Dev';
const String kDevHandle = 'Hadi88';
const String kDevEmail = 'nomistorage3@gmail.com';

/// Animated opening screen: logo pops in, the name and tagline slide up,
/// and the developer credit fades in at the bottom.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with TickerProviderStateMixin {
  late final AnimationController _enter =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2000))..forward();
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat(reverse: true);

  @override
  void dispose() {
    _enter.dispose();
    _pulse.dispose();
    super.dispose();
  }

  Animation<double> _iv(double a, double b, [Curve c = Curves.easeOut]) =>
      CurvedAnimation(parent: _enter, curve: Interval(a, b, curve: c));

  Widget _slideFade(Animation<double> a, Widget child) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 0.35), end: Offset.zero).animate(a),
          child: child,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final logoA = _iv(0.0, 0.45, Curves.elasticOut);
    final logoFade = _iv(0.0, 0.2);
    final titleA = _iv(0.3, 0.6);
    final tagA = _iv(0.45, 0.75);
    final credA = _iv(0.65, 1.0);

    return Scaffold(
      backgroundColor: kOrange,
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [kOrange, kOrangeDark],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              const Spacer(flex: 5),
              // Logo with a soft pulsing glow
              FadeTransition(
                opacity: logoFade,
                child: ScaleTransition(
                  scale: logoA,
                  child: SizedBox(
                    width: 170,
                    height: 170,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        AnimatedBuilder(
                          animation: _pulse,
                          builder: (_, __) => Container(
                            width: 130 + 36 * _pulse.value,
                            height: 130 + 36 * _pulse.value,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.16 - 0.08 * _pulse.value),
                            ),
                          ),
                        ),
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(30),
                            boxShadow: const [
                              BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 8)),
                            ],
                          ),
                          child: const AppLogo(size: 112),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              _slideFade(
                titleA,
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    kAppName,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 32, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 0.4),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _slideFade(
                tagA,
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 32),
                  child: Text(
                    kSplashTagline,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14.5, color: Color(0xE6FFFFFF), fontWeight: FontWeight.w500),
                  ),
                ),
              ),
              const Spacer(flex: 4),
              // Developer credit
              FadeTransition(
                opacity: credA,
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(24, 0, 24, 22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 26,
                        height: 26,
                        child: CircularProgressIndicator(strokeWidth: 2.6, color: Colors.white70),
                      ),
                      SizedBox(height: 18),
                      Text('Developed by',
                          style: TextStyle(fontSize: 11.5, color: Color(0xB3FFFFFF), letterSpacing: 0.6)),
                      SizedBox(height: 2),
                      Text(kDevName,
                          style: TextStyle(fontSize: 16, color: Colors.white, fontWeight: FontWeight.w800)),
                      SizedBox(height: 2),
                      Text(kDevEmail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: Color(0xCCFFFFFF))),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
