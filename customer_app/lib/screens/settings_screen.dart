import 'package:flutter/material.dart';

import '../models/notifications.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../services/push.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/section_header.dart';
import '../widgets/skeleton.dart';
import 'help_screen.dart';
import 'login.dart';
import 'permissions_help.dart';

/// Settings (Phase C16): alert ki pasand (Order updates / Offers - server par), phone ke alert ka status,
/// zaban, app ka version, privacy policy. Account tab se khulta hai.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  NotificationPrefs? _prefs;
  ApiException? _error;
  bool _loading = true;
  bool _saving = false;
  bool? _phoneAlerts; // phone ki settings mein notification ijazat
  bool? _phoneOffers; // 'Offers' channel phone ki settings mein on?

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _checkPhone();
      if (AppScope.read(context).loggedIn) {
        _load();
      } else {
        setState(() => _loading = false);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Phone ki settings se wapas aaye: status dobara dekho
    if (s == AppLifecycleState.resumed && mounted) _checkPhone();
  }

  Future<void> _checkPhone() async {
    final on = await Push.notificationsOn();
    final offers = await Push.channelOn(Push.offersChannel);
    if (!mounted) return;
    setState(() {
      _phoneAlerts = on;
      _phoneOffers = offers;
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await Api.notificationPrefs();
      if (!mounted) return;
      setState(() {
        _prefs = p;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = ApiException('Kuch masla aa gaya. Dobara koshish karein.', 0);
        _loading = false;
      });
    }
  }

  /// Switch foran badalta hai; server mana kare / net na ho to wapis purani halat + paigham.
  Future<void> _set({bool? orderUpdates, bool? offers}) async {
    final old = _prefs;
    if (old == null || _saving) return;
    setState(() {
      _saving = true;
      _prefs = old.copyWith(orderUpdates: orderUpdates, offers: offers);
    });
    try {
      final saved = await Api.saveNotificationPrefs(orderUpdates: orderUpdates, offers: offers);
      if (!mounted) return;
      setState(() {
        _prefs = saved;
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _prefs = old;
        _saving = false;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e is ApiException ? e.message : 'Save nahi ho saka. Dobara koshish karein.')));
    }
  }

  void _openPhoneHelp() => Navigator.of(context)
      .push<void>(MaterialPageRoute<void>(builder: (_) => const PermissionsHelpScreen()));

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ContentWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionHeader(title: 'Notifications'),
                _notificationsCard(state),
                const SectionHeader(title: 'Zaban'),
                _card([
                  const ListTile(
                    leading: Icon(Icons.translate_rounded, color: kOrange),
                    title: Text('App ki zaban'),
                    subtitle: Text('Roman Urdu'),
                    trailing: Text('English jald', style: TextStyle(color: kMuted, fontSize: 12)),
                  ),
                ]),
                const SectionHeader(title: 'App'),
                _card([
                  ListTile(
                    leading: const Icon(Icons.help_outline_rounded, color: kOrange),
                    title: const Text('Madad aur FAQ'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context)
                        .push<void>(MaterialPageRoute<void>(builder: (_) => const HelpScreen())),
                  ),
                  ListTile(
                    leading: const Icon(Icons.privacy_tip_outlined, color: kOrange),
                    title: const Text('Privacy Policy'),
                    trailing: const Icon(Icons.open_in_new, size: 18),
                    onTap: () async {
                      final ok = await openUrl(Api.absUrl('/privacy-policy/'));
                      if (!ok && context.mounted) {
                        ScaffoldMessenger.of(context)
                          ..hideCurrentSnackBar()
                          ..showSnackBar(const SnackBar(content: Text('Link nahi khul saka.')));
                      }
                    },
                  ),
                  const ListTile(
                    leading: Icon(Icons.info_outline_rounded, color: kOrange),
                    title: Text('App ka version'),
                    trailing: Text(kAppVersion, style: TextStyle(color: kMuted)),
                  ),
                ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(List<Widget> rows) {
    final out = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) out.add(const Divider(height: 1, color: kBorder));
      out.add(rows[i]);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Card(margin: EdgeInsets.zero, clipBehavior: Clip.antiAlias, child: Column(children: out)),
    );
  }

  Widget _notificationsCard(AppState state) {
    if (!state.loggedIn) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Card(
          margin: EdgeInsets.zero,
          child: EmptyStateInline(
            text: 'Alert ki pasand badalne ke liye login karein.',
            action: FilledButton(
              onPressed: () => Navigator.of(context)
                  .push<bool>(MaterialPageRoute<bool>(builder: (_) => const LoginScreen())),
              child: const Text('Login'),
            ),
          ),
        ),
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: SkeletonList(count: 2, height: 64),
      );
    }
    final p = _prefs;
    if (p == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Card(
          margin: EdgeInsets.zero,
          child: EmptyStateInline(
            text: _error?.message ?? 'Pasand load nahi ho saki.',
            action: OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Dobara koshish'),
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_phoneAlerts == false)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Material(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(14),
              child: ListTile(
                leading: Icon(Icons.notifications_off_rounded, color: Colors.red.shade600),
                title: const Text('Phone mein notifications band hain',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                subtitle: const Text('Order ka alert tab bhi nahi aayega. Chalu karne ke liye dabayein.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openPhoneHelp,
              ),
            ),
          ),
        _card([
          SwitchListTile(
            secondary: const Icon(Icons.receipt_long_outlined, color: kOrange),
            title: const Text('Order updates'),
            subtitle: const Text('Qubool, tayyar, rider, raste mein, deliver. Band karne par bhi inbox mein entry rahegi.'),
            value: p.orderUpdates,
            onChanged: _saving ? null : (v) => _set(orderUpdates: v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.local_offer_outlined, color: kOrange),
            title: const Text('Offers aur coupons'),
            subtitle: Text(_phoneOffers == false
                ? 'Phone ki settings mein "Offers" channel band hai.'
                : 'Naye offer ya coupon ki khabar.'),
            value: p.offers,
            onChanged: _saving ? null : (v) => _set(offers: v),
          ),
          ListTile(
            leading: const Icon(Icons.phonelink_setup_rounded, color: kOrange),
            title: const Text('Is phone ke alert'),
            subtitle: const Text('Ijazat, battery aur alert ka status'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openPhoneHelp,
          ),
        ]),
      ],
    );
  }
}

/// Card ke andar chhota paigham + button (login / retry).
class EmptyStateInline extends StatelessWidget {
  final String text;
  final Widget? action;
  const EmptyStateInline({super.key, required this.text, this.action});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
          if (action != null) ...[const SizedBox(height: 12), action!],
        ],
      ),
    );
  }
}
