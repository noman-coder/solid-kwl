import 'package:flutter/material.dart';

import '../models/customer.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/skeleton.dart';
import 'about_screen.dart';
import 'addresses_screen.dart';
import 'change_password_screen.dart';
import 'coupons_screen.dart';
import 'delete_account_screen.dart';
import 'favorites_screen.dart';
import 'help_screen.dart';
import 'login.dart';
import 'notifications_screen.dart';
import 'offers_screen.dart';
import 'parchi_screen.dart';
import 'otp.dart';
import 'profile_screen.dart';
import 'register.dart';
import 'settings_screen.dart';

/// Account tab: Login / Register for guests; for logged-in users a profile card + menu + logout.
/// Favorites (C12), coupons / offers (C13), profile / addresses / password / delete account (C15),
/// notifications inbox / settings / help (C16).
class AccountTab extends StatelessWidget {
  const AccountTab({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return RefreshIndicator(
      color: kOrange,
      onRefresh: state.refreshMe,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          ContentWidth(
            child: state.loggedIn
                ? _LoggedIn(customer: state.customer!)
                : state.sessionLoading
                    ? const SkeletonList(count: 3, height: 70)
                    : const _Guest(),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- guest

class _Guest extends StatelessWidget {
  const _Guest();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: const LinearGradient(
              colors: [Color(0xFFF46A14), kOrangeDark],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            boxShadow: kSoftShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.account_circle_rounded, color: Colors.white, size: 46),
              const SizedBox(height: 10),
              const Text('Create your account',
                  style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              const Text('Log in to place orders, track them, and save your addresses and favorites.',
                  style: TextStyle(color: Colors.white70, height: 1.35)),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: kOrangeDark),
                      onPressed: () => Navigator.of(context)
                          .push<bool>(MaterialPageRoute<bool>(builder: (_) => const LoginScreen())),
                      child: const Text('Login'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white70),
                          minimumSize: const Size(64, 52)),
                      onPressed: () => Navigator.of(context)
                          .push<bool>(MaterialPageRoute<bool>(builder: (_) => const RegisterScreen())),
                      child: const Text('Register'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _Menu(children: [_HelpTile(), _PolicyTile(), _AboutTile()]),
        const SizedBox(height: 16),
        const _VersionText(),
      ],
    );
  }
}

// ---------------------------------------------------------------- logged in

class _LoggedIn extends StatelessWidget {
  final Customer customer;
  const _LoggedIn({required this.customer});

  Future<void> _logout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text('You will need to log in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('No')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      await AppScope.read(context).logout();
    }
  }

  Future<void> _verifyPhone(BuildContext context) async {
    final ok = await Navigator.of(context)
        .push<bool>(MaterialPageRoute<bool>(builder: (_) => const OtpScreen()));
    if (ok == true && context.mounted) await AppScope.read(context).refreshMe();
  }

  @override
  Widget build(BuildContext context) {
    final since = dateText(customer.memberSince);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: kBorder),
            boxShadow: kSoftShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 30,
                    backgroundColor: kOrange,
                    child: Text(customer.initial,
                        style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900)),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(customer.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: kInk)),
                        if (customer.phone.isNotEmpty)
                          Text(customer.phone,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted)),
                        if (customer.email.isNotEmpty)
                          Text(customer.email,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _Chip(
                    text: customer.phoneVerified ? 'Phone verified' : 'Phone not verified',
                    good: customer.phoneVerified,
                  ),
                  if (customer.emailVerified) const _Chip(text: 'Email verified', good: true),
                  if (since.isNotEmpty) _Chip(text: 'Member: $since', good: null),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _Menu(children: [
          ListTile(
            leading: const Icon(Icons.person_outline, color: kOrange),
            title: const Text('Edit profile'),
            subtitle: const Text('Name, email, gender'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<bool>(MaterialPageRoute<bool>(builder: (_) => const ProfileScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.lock_outline, color: kOrange),
            title: const Text('Change password'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<bool>(MaterialPageRoute<bool>(builder: (_) => const ChangePasswordScreen())),
          ),
          if (!customer.phoneVerified)
            ListTile(
              leading: const Icon(Icons.verified_user_outlined, color: kOrange),
              title: const Text('Verify phone'),
              subtitle: const Text('An OTP will be sent to your email'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _verifyPhone(context),
            ),
          ListTile(
            leading: const Icon(Icons.location_on_outlined, color: kOrange),
            title: const Text('My addresses'),
            subtitle: const Text('Delivery addresses'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<bool>(MaterialPageRoute<bool>(builder: (_) => const AddressesScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.favorite_border, color: kOrange),
            title: const Text('Favorites'),
            subtitle: const Text('Products and stores'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<void>(MaterialPageRoute<void>(builder: (_) => const FavoritesScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.local_offer_outlined, color: kOrange),
            title: const Text('My coupons'),
            subtitle: const Text('Available, used and expired'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<void>(MaterialPageRoute<void>(builder: (_) => const CouponsScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.percent_rounded, color: kOrange),
            title: const Text('Offers'),
            subtitle: const Text('Current offers and discounts'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<void>(MaterialPageRoute<void>(builder: (_) => const OffersScreen())),
          ),
          ListTile(
            leading: const Icon(Icons.receipt_long_outlined, color: kOrange),
            title: const Text('My list orders'),
            subtitle: const Text('Shopping lists you sent as a photo'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openParchi(context),
          ),
          const _InboxTile(),
          ListTile(
            leading: const Icon(Icons.settings_outlined, color: kOrange),
            title: const Text('Settings'),
            subtitle: const Text('Alert preferences, language, version'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push<void>(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
          ),
          const _HelpTile(),
          const _PolicyTile(),
        ]),
        const SizedBox(height: 12),
        _Menu(children: [
          ListTile(
            leading: Icon(Icons.logout_rounded, color: Colors.red.shade700),
            title: Text('Log out', style: TextStyle(color: Colors.red.shade700, fontWeight: FontWeight.w700)),
            onTap: () => _logout(context),
          ),
          ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: Colors.red.shade700),
            title: Text('Delete account', style: TextStyle(color: Colors.red.shade700)),
            onTap: () => Navigator.of(context)
                .push<void>(MaterialPageRoute<void>(builder: (_) => const DeleteAccountScreen())),
          ),
        ]),
        const SizedBox(height: 16),
        const _VersionText(),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  final String text;
  final bool? good; // true = green, false = orange, null = plain
  const _Chip({required this.text, required this.good});

  @override
  Widget build(BuildContext context) {
    final Color bg = good == null ? const Color(0xFFF3F4F6) : (good! ? kGreenSoft : kOrangeSoft);
    final Color fg = good == null ? kMuted : (good! ? kGreen : kOrangeDark);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

class _Menu extends StatelessWidget {
  final List<Widget> children;
  const _Menu({required this.children});

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(const Divider(height: 1, color: kBorder));
      rows.add(children[i]);
    }
    return Card(clipBehavior: Clip.antiAlias, child: Column(children: rows));
  }
}

class _HelpTile extends StatelessWidget {
  const _HelpTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.support_agent_rounded, color: kOrange),
      title: const Text('Help and support'),
      subtitle: const Text('WhatsApp, FAQ, alert help'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context)
          .push<void>(MaterialPageRoute<void>(builder: (_) => const HelpScreen())),
    );
  }
}

class _InboxTile extends StatelessWidget {
  const _InboxTile();

  @override
  Widget build(BuildContext context) {
    final unread = AppScope.of(context).unreadNotifications;
    return ListTile(
      leading: const Icon(Icons.notifications_none_rounded, color: kOrange),
      title: const Text('Notifications'),
      subtitle: Text(unread > 0 ? '$unread new' : 'Order and offer updates'),
      trailing: unread > 0
          ? Badge(label: Text(unread > 99 ? '99+' : '$unread'), child: const Icon(Icons.chevron_right))
          : const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context)
          .push<void>(MaterialPageRoute<void>(builder: (_) => const NotificationsScreen())),
    );
  }
}

class _PolicyTile extends StatelessWidget {
  const _PolicyTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.privacy_tip_outlined, color: kOrange),
      title: const Text('Privacy Policy'),
      trailing: const Icon(Icons.open_in_new, size: 18),
      onTap: () async {
        final ok = await openUrl(Api.absUrl('/privacy-policy/'));
        if (!ok && context.mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(content: Text('Could not open the link.')));
        }
      },
    );
  }
}

class _VersionText extends StatelessWidget {
  const _VersionText();

  @override
  Widget build(BuildContext context) {
    return Text('$kAppName  -  Version $kAppVersion',
        textAlign: TextAlign.center, style: const TextStyle(color: kMuted, fontSize: 12));
  }
}

/// About & Developer for guests (logged-in users reach it from Settings). No login needed.
class _AboutTile extends StatelessWidget {
  const _AboutTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.info_outline_rounded, color: kOrange),
      title: const Text('About & Developer'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const AboutScreen())),
    );
  }
}
