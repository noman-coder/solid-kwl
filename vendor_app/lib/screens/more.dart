import 'package:flutter/material.dart';

import '../models/vendor.dart';
import '../services/app_state.dart';
import '../services/push.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/section_title.dart';
import 'alert_settings.dart';
import 'coupons.dart';
import 'help.dart';
import 'offers.dart';
import 'parchi.dart';
import 'permissions_help.dart';
import 'profile.dart';
import 'reviews.dart';
import 'rider_cash.dart';
import 'store_settings.dart';

/// More tab: store ka chhota card, Rider cash (Phase V12), Coupons + Offers (Phase V13), Reviews (Phase V14), Store settings (Phase V15),
/// Account (Profile, Password, Alert settings, Madad - Phase V16), Account delete, logout, version.
class MoreScreen extends StatelessWidget {
  final VoidCallback onLogout;
  const MoreScreen({super.key, required this.onLogout});

  Future<void> _confirmLogout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Logout'),
        content: const Text('Kya aap logout karna chahte hain?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Nahi')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(80, 44)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Logout'),
          ),
        ],
      ),
    );
    if (ok == true) onLogout();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final v = state.vendor;
    final cashPending = state.dashboard?.riderCash.count ?? 0;
    final ratingCount = v?.ratingCount ?? 0;
    return RefreshIndicator(
      onRefresh: state.refresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (v != null) _StoreCard(v: v),
          const SectionTitle('Alerts'),
          Card(
            child: Column(
              children: [
                const _AlertsTile(),
                const Divider(height: 1),
                ListTile(
                  onTap: () => openAlertSettingsScreen(context),
                  leading: const Icon(Icons.tune_outlined, color: kTeal),
                  title: const Text('Alert settings', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('Banner, awaaz, vibration (app khuli ho tab)',
                      style: TextStyle(color: Colors.black54, fontSize: 12.5)),
                  trailing: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          ),
          const SectionTitle('Paisa'),
          Card(
            child: ListTile(
              onTap: () => openRiderCashScreen(context),
              leading: Badge(
                isLabelVisible: cashPending > 0,
                label: Text('$cashPending'),
                child: const Icon(Icons.payments_outlined, color: kTeal),
              ),
              title: const Text('Rider se cash', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(
                cashPending > 0
                    ? 'Confirm karna baqi: ${rs(state.dashboard?.riderCash.amount ?? 0)}'
                    : 'Rider ka COD cash confirm / reject, history',
                style: TextStyle(
                    color: cashPending > 0 ? Colors.amber.shade900 : Colors.black54,
                    fontSize: 12.5,
                    fontWeight: cashPending > 0 ? FontWeight.w700 : FontWeight.w400),
              ),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          const SectionTitle('Orders'),
          Card(
            child: ListTile(
              onTap: () => Navigator.of(context)
                  .push<void>(MaterialPageRoute<void>(builder: (_) => const ParchiListScreen())),
              leading: const Icon(Icons.receipt_long_outlined, color: kTeal),
              title: const Text('Parchi orders', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Customer ki list ki photo: qeemat likhein',
                  style: TextStyle(color: Colors.black54, fontSize: 12.5)),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          const SectionTitle('Promotion'),
          Card(
            child: ListTile(
              onTap: () => openCouponsScreen(context),
              leading: const Icon(Icons.local_offer_outlined, color: kTeal),
              title: const Text('Coupons', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Customers ke liye coupon banayein, chalu / band karein, share karein',
                  style: TextStyle(color: Colors.black54, fontSize: 12.5)),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          Card(
            child: ListTile(
              onTap: () => openOffersScreen(context),
              leading: const Icon(Icons.bolt_outlined, color: kTeal),
              title: const Text('Offers', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Product par kuch din ka discount (start - end tareekh)',
                  style: TextStyle(color: Colors.black54, fontSize: 12.5)),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          const SectionTitle('Customers'),
          Card(
            child: ListTile(
              onTap: () => openReviewsScreen(context),
              leading: const Icon(Icons.star_outline_rounded, color: kTeal),
              title: const Text('Reviews', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(
                (v != null && ratingCount > 0)
                    ? 'Rating ${v.rating.toStringAsFixed(1)} ($ratingCount reviews) - dekhein aur jawab dein'
                    : 'Customers ki rating dekhein aur jawab dein',
                style: const TextStyle(color: Colors.black54, fontSize: 12.5),
              ),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          const SectionTitle('Store'),
          Card(
            child: ListTile(
              onTap: () => openStoreSettingsScreen(context),
              leading: v?.locationVerified == true
                  ? Icon(Icons.verified, color: Colors.blue.shade600)
                  : const Icon(Icons.storefront_outlined, color: kTeal),
              title: const Text('Store settings', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Timing, delivery, areas, logo / banner, location verify',
                  style: TextStyle(color: Colors.black54, fontSize: 12.5)),
              trailing: const Icon(Icons.chevron_right),
            ),
          ),
          const SectionTitle('Account'),
          Card(
            child: Column(
              children: [
                ListTile(
                  onTap: () => openProfileScreen(context),
                  leading: const Icon(Icons.person_outline, color: kTeal),
                  title: const Text('Profile', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('Naam, email, city, address',
                      style: TextStyle(color: Colors.black54, fontSize: 12.5)),
                  trailing: const Icon(Icons.chevron_right),
                ),
                const Divider(height: 1),
                ListTile(
                  onTap: () => openChangePasswordScreen(context),
                  leading: const Icon(Icons.lock_outline, color: kTeal),
                  title: const Text('Password badlein', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('Doosre phones par dobara login karna hoga',
                      style: TextStyle(color: Colors.black54, fontSize: 12.5)),
                  trailing: const Icon(Icons.chevron_right),
                ),
                const Divider(height: 1),
                ListTile(
                  onTap: () => openHelpScreen(context),
                  leading: const Icon(Icons.support_agent_outlined, color: kTeal),
                  title: const Text('Madad & support', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('WhatsApp, call, privacy policy',
                      style: TextStyle(color: Colors.black54, fontSize: 12.5)),
                  trailing: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _confirmLogout(context),
            icon: const Icon(Icons.logout),
            label: const Text('Logout'),
            style: OutlinedButton.styleFrom(foregroundColor: Colors.red.shade700),
          ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => openDeleteAccountScreen(context),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Account delete karein'),
          ),
          const SizedBox(height: 12),
          const Center(
            child: Text('Version $kAppVersion', style: TextStyle(color: Colors.black45, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

class _StoreCard extends StatelessWidget {
  final Vendor v;
  const _StoreCard({required this.v});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: kTeal.withValues(alpha: 0.12),
              child: Text(v.initial,
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: kTeal)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(v.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text([v.phone, v.city].where((e) => e.isNotEmpty).join('  •  '),
                      style: const TextStyle(color: Colors.black54)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.star_rounded, size: 18, color: Colors.amber),
                      const SizedBox(width: 3),
                      Text(v.ratingCount > 0 ? '${v.rating.toStringAsFixed(1)} (${v.ratingCount})' : 'Abhi rating nahi',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      const SizedBox(width: 12),
                      Text('Commission ${numText(v.commissionPercent)}%',
                          style: const TextStyle(color: Colors.black54, fontSize: 13)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Alerts & permissions": notification band ho to laal nishan; tap par madad screen (ijazat + battery).
class _AlertsTile extends StatefulWidget {
  const _AlertsTile();

  @override
  State<_AlertsTile> createState() => _AlertsTileState();
}

class _AlertsTileState extends State<_AlertsTile> {
  late Future<bool> _on = Push.notificationsOn();

  Future<void> _open() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PermissionsHelpScreen()));
    if (mounted) setState(() => _on = Push.notificationsOn());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _on,
      builder: (context, snap) {
        final off = snap.data == false;
        return ListTile(
          onTap: _open,
          leading: Icon(off ? Icons.notifications_off_outlined : Icons.notifications_active_outlined,
              color: off ? Colors.red.shade600 : kTeal),
          title: const Text('Alerts & permissions', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(
            off ? 'Notifications band hain - naye order ka alert nahi aayega' : 'Naya order ka alert, battery, awaaz',
            style: TextStyle(color: off ? Colors.red.shade700 : Colors.black54, fontSize: 12.5),
          ),
          trailing: const Icon(Icons.chevron_right),
        );
      },
    );
  }
}
