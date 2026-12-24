import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/update_checker.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/app_logo.dart';
import '../widgets/content_width.dart';
import 'splash_screen.dart' show kDevName, kDevEmail, kDevBrand, kSplashTagline;
import 'team_screen.dart';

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
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.of(context)
                          .push<void>(MaterialPageRoute<void>(builder: (_) => const TeamScreen())),
                      icon: const Icon(Icons.groups_rounded, size: 20),
                      label: const Text('Our Team'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () => UpdateChecker.manual(context),
                      icon: const Icon(Icons.system_update_rounded, size: 20),
                      label: const Text('Check for update'),
                    ),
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
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kBorder),
        boxShadow: kSoftShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Image.asset('assets/icon/h88_logo.png', width: 96, height: 96),
            ),
          ),
          const SizedBox(height: 10),
          const FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(text: 'Hadi', children: [TextSpan(text: '88', style: TextStyle(color: kOrange))]),
              style: TextStyle(
                  color: kInk, fontSize: 44, fontWeight: FontWeight.w900, fontStyle: FontStyle.italic),
            ),
          ),
          Text(kDevBrand.toUpperCase(),
              textAlign: TextAlign.center,
              style: const TextStyle(color: kOrangeDark, fontSize: 18, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          const Text('WE BUILD & PUBLISH YOUR APPS',
              textAlign: TextAlign.center,
              style: TextStyle(color: kInk, fontWeight: FontWeight.w800, fontStyle: FontStyle.italic)),
          const SizedBox(height: 6),
          const Text('$kDevName, Android and web developer',
              textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 13)),
          const SizedBox(height: 20),
          _service(Icons.tune_rounded, 'Apps made to your requirements'),
          _service(Icons.devices_rounded, 'Android apps and web applications'),
          _service(Icons.rocket_launch_rounded, 'Design and Play Store publishing'),
          const SizedBox(height: 8),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: kOrange,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: () => _mail(context, 'I want an app built'),
            icon: const Icon(Icons.mail_outline_rounded, size: 20),
            label: const Text('Get in touch'),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: kOrangeDark),
            onPressed: () => _copy(context),
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text(kDevEmail, textAlign: TextAlign.center),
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
