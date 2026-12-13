import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import '../utils.dart';
import '../widgets/app_logo.dart';
import '../widgets/content_width.dart';
import '../widgets/section_header.dart';
import 'splash_screen.dart' show kDevName, kDevEmail, kSplashTagline;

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
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          ContentWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 24),
                const Center(child: AppLogo(size: 92)),
                const SizedBox(height: 14),
                const Text(kAppName,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: kInk)),
                const SizedBox(height: 4),
                const Text('Version $kAppVersion',
                    textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 4),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 32),
                  child: Text(kSplashTagline,
                      textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 13)),
                ),
                const SectionHeader(title: 'Developed by'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        const ListTile(
                          leading: CircleAvatar(
                            backgroundColor: kOrangeSoft,
                            child: Icon(Icons.code_rounded, color: kOrange),
                          ),
                          title: Text(kDevName, style: TextStyle(fontWeight: FontWeight.w800)),
                          subtitle: Text('App developer'),
                        ),
                        const Divider(height: 1, color: kBorder),
                        ListTile(
                          leading: const Icon(Icons.mail_outline_rounded, color: kOrange),
                          title: const Text(kDevEmail),
                          subtitle: const Text('Tap to send an email'),
                          trailing: IconButton(
                            tooltip: 'Copy email',
                            icon: const Icon(Icons.copy_rounded, size: 20),
                            onPressed: () => _copy(context),
                          ),
                          onTap: () => _mail(context, 'Hello from the $kAppName app'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SectionHeader(title: 'Want an app for your business?'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: kOrangeSoft,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: kBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Like this app? I can build one for you.',
                          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: kInk),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Custom Android apps for shops, delivery, services and more, '
                          'designed, built and published on Google Play for you.',
                          style: TextStyle(color: kMuted, height: 1.35),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: () => _mail(context, 'I want an app built'),
                          icon: const Icon(Icons.rocket_launch_rounded, size: 20),
                          label: const Text('Get in touch'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                const Text('Made with care in Pakistan',
                    textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
