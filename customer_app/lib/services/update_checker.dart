import 'dart:async';

import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme.dart';
import '../utils.dart';
import 'api.dart';

/// What the server says about the newest version (GET /api/customer/app-version/).
class UpdateInfo {
  final int latestCode; // newest build number on Google Play
  final String latestVersion; // e.g. 1.0.5
  final int minCode; // builds below this MUST update (0 = nobody is forced)
  final String message; // optional text shown in the window
  final String storeUrl; // optional; empty = the default Play Store page

  const UpdateInfo({
    required this.latestCode,
    required this.latestVersion,
    required this.minCode,
    required this.message,
    required this.storeUrl,
  });

  factory UpdateInfo.fromJson(Map<String, dynamic> j) => UpdateInfo(
        latestCode: toI(j['latest_code']),
        latestVersion: s(j['latest_version']).trim(),
        minCode: toI(j['min_code']),
        message: s(j['message']).trim(),
        storeUrl: s(j['store_url']).trim(),
      );

  bool get hasUpdate => latestCode > UpdateChecker.currentBuild;

  /// The window cannot be closed (this build is too old).
  bool get mustUpdate => minCode > UpdateChecker.currentBuild;
}

/// "New version available" window + the "Check for update" button.
///  * [auto]   when the app opens / comes back to the foreground / an update notification arrives
///  * [manual] the "Check for update" button (About / Settings): always gives an answer
class UpdateChecker {
  static const String _kSnooze = 'update_snooze_';
  static const Duration _snooze = Duration(hours: 12); // after "Later", the same version is not shown again for this long
  static const Duration _gap = Duration(minutes: 20); // automatic checks are not repeated more often than this
  static DateTime? _last;
  static bool _showing = false;

  /// Build number of this app, read from kAppVersion ('1.0.4 (21)' -> 21).
  static int get currentBuild {
    final m = RegExp(r'\((\d+)\)').firstMatch(kAppVersion);
    return m == null ? 0 : int.parse(m.group(1)!);
  }

  static Future<UpdateInfo?> fetch() async {
    try {
      return UpdateInfo.fromJson(await Api.appVersionInfo(currentBuild));
    } catch (_) {
      return null; // no internet / server without this endpoint yet: stay silent
    }
  }

  static Future<bool> _isSnoozed(int code) async {
    try {
      final p = await SharedPreferences.getInstance();
      final t = p.getInt('$_kSnooze$code') ?? 0;
      return DateTime.now().millisecondsSinceEpoch - t < _snooze.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _setSnooze(int code) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('$_kSnooze$code', DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// Silent check: shows the window only if a newer version exists.
  /// [ignoreSnooze] / [force]: used when the customer tapped an "update" notification.
  static Future<void> auto(BuildContext context, {bool force = false}) async {
    if (_showing) return;
    final now = DateTime.now();
    if (!force && _last != null && now.difference(_last!) < _gap) return;
    _last = now;
    final info = await fetch();
    if (!context.mounted) return;
    // Google Play's own update window comes first; the server window below is the fallback.
    if (await _playUpdate(context, must: info?.mustUpdate ?? false, ignoreSnooze: force)) return;
    if (info == null || !info.hasUpdate) return;
    if (!info.mustUpdate && !force && await _isSnoozed(info.latestCode)) return;
    if (!context.mounted) return;
    await _show(context, info);
  }

  /// The "Check for update" button: always tells the customer what happened.
  static Future<void> manual(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Checking for updates...'), duration: Duration(seconds: 3)));
    final info = await fetch();
    messenger.hideCurrentSnackBar();
    if (!context.mounted) return;
    if (await _playUpdate(context, must: info?.mustUpdate ?? false, ignoreSnooze: true)) return;
    if (info == null) {
      messenger.showSnackBar(
          const SnackBar(content: Text('Couldn\'t check for updates. Please check your internet and try again.')));
    } else if (!info.hasUpdate) {
      messenger.showSnackBar(const SnackBar(content: Text('You\'re up to date. Version $kAppVersion')));
    } else if (context.mounted) {
      await _show(context, info);
    }
  }

  /// Play in-app update. Returns false if Play has nothing (or the app was not installed from Play).
  static Future<bool> _playUpdate(BuildContext context, {required bool must, bool ignoreSnooze = false}) async {
    if (_showing) return true;
    _showing = true;
    try {
      final p = await InAppUpdate.checkForUpdate();
      if (p.installStatus == InstallStatus.downloaded) {
        if (context.mounted) _offerRestart(context);
        return true;
      }
      if (p.updateAvailability != UpdateAvailability.updateAvailable) return false;
      if (must) {
        if (!p.immediateUpdateAllowed) return false;
        return await InAppUpdate.performImmediateUpdate() == AppUpdateResult.success;
      }
      if (!p.flexibleUpdateAllowed) return false;
      final code = p.availableVersionCode ?? 0;
      if (!ignoreSnooze && await _isSnoozed(code)) return true;
      final result = await InAppUpdate.startFlexibleUpdate(); // downloads while the app is used
      if (result == AppUpdateResult.success) {
        if (context.mounted) _offerRestart(context);
      } else {
        await _setSnooze(code);
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      _showing = false;
    }
  }

  static void _offerRestart(BuildContext context) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('Update downloaded.'),
        duration: const Duration(minutes: 5),
        action: SnackBarAction(label: 'Restart', onPressed: () => InAppUpdate.completeFlexibleUpdate()),
      ));
  }

  static Future<void> _show(BuildContext context, UpdateInfo info) async {
    if (_showing) return;
    _showing = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: !info.mustUpdate,
        builder: (_) => _UpdateDialog(info: info),
      );
    } finally {
      _showing = false;
    }
  }
}

class _UpdateDialog extends StatelessWidget {
  final UpdateInfo info;
  const _UpdateDialog({required this.info});

  Future<void> _update(BuildContext context) async {
    final url = info.storeUrl.isNotEmpty ? info.storeUrl : Api.playStoreUrl;
    final ok = await openUrl(url);
    if (!context.mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Couldn\'t open Google Play. Please open it and search for the app.')));
    } else if (!info.mustUpdate) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final newer = info.latestVersion.isEmpty ? 'A new version of $kAppName is ready.' : 'Version ${info.latestVersion} is ready.';
    return PopScope(
      canPop: !info.mustUpdate,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(color: kOrangeSoft, shape: BoxShape.circle),
              child: const Icon(Icons.system_update_rounded, color: kOrange, size: 32),
            ),
            const SizedBox(height: 16),
            const Text('New version available',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: kInk)),
            const SizedBox(height: 8),
            Text(
              info.mustUpdate
                  ? '$newer Please update to keep using $kAppName.'
                  : '$newer Update now to get the latest features and fixes.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: kMuted, height: 1.35),
            ),
            if (info.message.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(info.message,
                  textAlign: TextAlign.center, style: const TextStyle(color: kInk, fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 10),
            const Text('Your version: $kAppVersion', style: TextStyle(color: kMuted, fontSize: 12)),
          ],
        ),
        actionsAlignment: MainAxisAlignment.center,
        actionsOverflowAlignment: OverflowBarAlignment.center,
        actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        actions: [
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => _update(context),
              icon: const Icon(Icons.download_rounded, size: 20),
              label: const Text('Update now'),
            ),
          ),
          if (!info.mustUpdate)
            TextButton(
              onPressed: () async {
                await UpdateChecker._setSnooze(info.latestCode);
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Later'),
            ),
        ],
      ),
    );
  }
}
