import 'package:flutter/material.dart';

import '../models/notifications.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/section_header.dart';
import '../widgets/skeleton.dart';
import 'permissions_help.dart';

/// Help (Phase C16): WhatsApp / phone / email + answers to common questions (FAQ) + help with permissions.
/// Guests can open it too. If `orderId` is given (logged in), WhatsApp opens with a pre-written message about that order.
class HelpScreen extends StatefulWidget {
  final int? orderId;
  final String orderNo;
  const HelpScreen({super.key, this.orderId, this.orderNo = ''});

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  SupportInfo? _info;
  ApiException? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && _info == null) setState(() => _loading = true);
    final st = AppScope.read(context);
    try {
      final d = await Api.support(orderId: st.loggedIn ? widget.orderId : null);
      if (!mounted) return;
      setState(() {
        _info = d;
        _error = null;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        if (_info == null) _error = e;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (_info == null) _error = ApiException('Something went wrong. Please try again.', 0);
        _loading = false;
      });
    }
  }

  Future<void> _launch(String url, String failMessage) async {
    final ok = await openUrl(url);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(failMessage)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.orderNo.isEmpty ? 'Help' : 'Help - Order #${widget.orderNo}')),
      body: RefreshIndicator(color: kOrange, onRefresh: () => _load(silent: true), child: _body()),
    );
  }

  Widget _body() {
    if (_loading && _info == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: const [ContentWidth(child: SkeletonList(count: 5, height: 60))],
      );
    }
    final info = _info;
    if (info == null) {
      return EmptyState(
        icon: _error?.isNetwork == true ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: _error?.isNetwork == true ? 'No internet connection' : 'Could not load help',
        message: _error?.message,
        action: FilledButton.icon(
          onPressed: () => _load(),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Try again'),
        ),
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        ContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _contactCard(info),
              if (info.faq.isNotEmpty) ...[
                const SectionHeader(title: 'Common questions'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (var i = 0; i < info.faq.length; i++) ...[
                          if (i > 0) const Divider(height: 1, color: kBorder),
                          Theme(
                            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                            child: ExpansionTile(
                              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                              expandedCrossAxisAlignment: CrossAxisAlignment.start,
                              title: Text(info.faq[i].q,
                                  style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                              children: [Text(info.faq[i].a, style: const TextStyle(color: kMuted, height: 1.4))],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
              const SectionHeader(title: 'Phone settings'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: const Icon(Icons.notifications_active_outlined, color: kOrange),
                    title: const Text('Notifications, location and battery'),
                    subtitle: const Text('See here if alerts are not arriving'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context)
                        .push<void>(MaterialPageRoute<void>(builder: (_) => const PermissionsHelpScreen())),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _contactCard(SupportInfo info) {
    if (!info.hasContact) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Card(
          margin: EdgeInsets.zero,
          child: const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Contact information is not available right now. See the common questions below for answers.',
                style: TextStyle(color: kMuted)),
          ),
        ),
      );
    }
    final waLabel = info.orderWhatsappUrl.isNotEmpty ? 'WhatsApp for this order' : 'Chat on WhatsApp';
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: kBorder),
          boxShadow: kSoftShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const CircleAvatar(
                  radius: 22,
                  backgroundColor: kOrangeSoft,
                  child: Icon(Icons.support_agent_rounded, color: kOrange),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Contact us',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: kInk)),
                      if (info.name.isNotEmpty)
                        Text(info.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (info.whatsappAvailable)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: kGreen),
                onPressed: () => _launch(info.bestWhatsappUrl, 'Could not open WhatsApp.'),
                icon: const Icon(Icons.chat_rounded),
                label: Text(waLabel),
              ),
            if (info.phone.isNotEmpty) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _launch('tel:${info.phone.replaceAll(RegExp(r'[^0-9+]'), '')}', 'Could not place the call.'),
                icon: const Icon(Icons.call_rounded),
                label: Text('Call: ${info.phone}', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ],
            if (info.email.isNotEmpty) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _launch('mailto:${info.email}', 'Could not open the email app.'),
                icon: const Icon(Icons.email_outlined),
                label: Text(info.email, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
