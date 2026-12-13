import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import '../utils.dart';
import '../widgets/app_logo.dart';
import '../widgets/content_width.dart';
import 'splash_screen.dart' show kDevName, kDevEmail, kDevBrand, kDevHandle, kSplashTagline;

/// About & Developer: app info, who built it, and a short note for people who want their own app.
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  Future<void> _mail(BuildContext context, String subject) async {
    final ok = await openUrl('mailto:$kDevEmail?subject=${Uri.encodeComponent(subject)}');
    if (!ok && context.mounted) {
      await Clipboard.setData(const ClipboardData(text: kDevEmail));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Email address copied.')));
    }
  }

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(const ClipboardData(text: kDevEmail));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Email address copied.')));
  }

  @override
  Widget build(BuildContext context) {
    const info = Column(
      children: [
        AppLogo(size: 84),
        SizedBox(height: 12),
        Text(kAppName,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: kInk)),
        SizedBox(height: 4),
        Text(kSplashTagline, textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
        SizedBox(height: 4),
        SizedBox(height: 12),
        Text('Made with care in Pakistan',
            textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 12)),
      ],
    );
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 18, 14, 24),
          child: ContentWidth(
            maxWidth: 900,
            shrinkHeight: true,
            child: LayoutBuilder(
              builder: (context, box) {
                final card = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _featuresCard(),
                    const SizedBox(height: 14),
                    _appInfoCard(),
                    const SizedBox(height: 14),
                    _developerCard(context),
                  ],
                );
                // Tablet / landscape: two columns; phone: stacked
                if (box.maxWidth >= 640) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Expanded(flex: 2, child: info),
                      const SizedBox(width: 18),
                      Expanded(flex: 3, child: card),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [info, const SizedBox(height: 22), card],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _featuresCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kBorder),
        boxShadow: kSoftShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('What you can do with $kAppName',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
          const SizedBox(height: 14),
          _service(Icons.storefront_rounded, 'Browse local stores and search products'),
          _service(Icons.shopping_cart_rounded, 'Order from your cart with coupons and offers'),
          _service(Icons.delivery_dining_rounded, 'Track your order and get status alerts'),
          _service(Icons.favorite_rounded, 'Save favourite stores and products'),
          _service(Icons.star_rounded, 'Rate and review your delivered orders'),
        ],
      ),
    );
  }

  Widget _appInfoCard() {
    // kAppVersion format: "1.0.4 (21)" = version (build number)
    final parts = kAppVersion.split(' ');
    final build = parts.length > 1 ? parts[1].replaceAll(RegExp(r'[()]'), '') : '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kBorder),
        boxShadow: kSoftShadow,
      ),
      child: Column(
        children: [
          _infoRow('App name', kAppName),
          const Divider(height: 1, color: kBorder),
          _infoRow('Version', parts.first),
          if (build.isNotEmpty) ...[
            const Divider(height: 1, color: kBorder),
            _infoRow('Build number', build),
          ],
          const Divider(height: 1, color: kBorder),
          _infoRow('Developed by', kDevBrand),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 2, child: Text(label, style: const TextStyle(color: kMuted))),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: Text(value,
                textAlign: TextAlign.right,
                style: const TextStyle(color: kInk, fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }

  Widget _developerCard(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kBorder),
        boxShadow: kSoftShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Brand header: dark, clean, one orange accent
          Container(
            color: kInk,
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 22),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(kDevBrand,
                      style: TextStyle(
                          color: Colors.white, fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: -0.5)),
                ),
                SizedBox(height: 4),
                Text(kDevHandle,
                    style: TextStyle(
                        color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 1.5)),
                SizedBox(height: 14),
                SizedBox(
                  width: 48,
                  height: 4,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(color: kOrange, shape: StadiumBorder()),
                  ),
                ),
                SizedBox(height: 14),
                Text(kDevName,
                    style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
                SizedBox(height: 2),
                Text('Android and web developer', style: TextStyle(color: Colors.white70)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Want an app or website for your business?',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
                const SizedBox(height: 14),
                _service(Icons.devices_rounded, 'Android apps and web applications'),
                _service(Icons.storefront_rounded, 'Custom solutions for shops, delivery and services'),
                _service(Icons.rocket_launch_rounded, 'Publishing on Google Play'),
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => _mail(context, 'I want an app built'),
                  icon: const Icon(Icons.mail_outline_rounded, size: 20),
                  label: const Text('Get in touch'),
                ),
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text(kDevEmail, textAlign: TextAlign.center),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _service(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: kOrangeSoft, borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 20, color: kOrangeDark),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(color: kInk, height: 1.3))),
        ],
      ),
    );
  }
}
