import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../models/account.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/skeleton.dart';
import 'address_form_screen.dart';

/// Phase C15: my addresses. Add / edit / delete / default. The GPS "My location" button sets the profile's delivery
/// location (coordinates are not saved with addresses).
/// If `pickMode` is true, tapping an address returns it (for checkout).
class AddressesScreen extends StatefulWidget {
  final bool pickMode;
  const AddressesScreen({super.key, this.pickMode = false});

  @override
  State<AddressesScreen> createState() => _AddressesScreenState();
}

class _AddressesScreenState extends State<AddressesScreen> {
  AddressListData? _data;
  bool _loading = true;
  String? _error;
  bool _changed = false;
  bool _gpsBusy = false;
  int? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await Api.addresses();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  void _toast(String m) => AppScope.read(context).say(m);

  Future<void> _openForm([SavedAddress? a]) async {
    final c = AppScope.read(context).customer;
    final r = await Navigator.of(context).push<AddressListData>(MaterialPageRoute<AddressListData>(
        builder: (_) => AddressFormScreen(address: a, defaultName: c?.name ?? '', defaultPhone: c?.phone ?? '')));
    if (r != null && mounted) {
      _changed = true;
      setState(() => _data = r);
      _toast(r.message.isNotEmpty ? r.message : 'Address saved.');
    }
  }

  Future<void> _makeDefault(SavedAddress a) async {
    setState(() => _busyId = a.id);
    try {
      final r = await Api.setDefaultAddress(a.id);
      if (!mounted) return;
      _changed = true;
      setState(() => _data = r);
    } on ApiException catch (e) {
      _toast(e.message);
    }
    if (mounted) setState(() => _busyId = null);
  }

  Future<void> _delete(SavedAddress a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove address?'),
        content: Text(a.fullAddress),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('No')),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = a.id);
    try {
      final r = await Api.deleteAddress(a.id);
      if (!mounted) return;
      _changed = true;
      setState(() => _data = r);
      _toast('Address removed.');
    } on ApiException catch (e) {
      _toast(e.message);
    }
    if (mounted) setState(() => _busyId = null);
  }

  /// Set the delivery location (profile) from GPS.
  Future<void> _useGps() async {
    setState(() => _gpsBusy = true);
    String msg;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        msg = 'Location (GPS) is off on your phone. Turn it on and try again.';
      } else {
        var perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
          msg = 'Location permission was denied. Turn it on in Settings > Apps > Permissions on your phone.';
        } else {
          final pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium, timeLimit: Duration(seconds: 15)),
          );
          await Api.saveLocationLocal(pos.latitude, pos.longitude);
          await Api.sendLocation(pos.latitude, pos.longitude);
          if (mounted) AppScope.read(context).locationChanged();
          msg = 'Your location has been saved.';
        }
      }
    } on TimeoutException {
      msg = 'Getting your location took too long. Try again in an open area.';
    } on ApiException catch (e) {
      msg = e.message;
    } catch (_) {
      msg = 'Could not get your location.';
    }
    if (!mounted) return;
    setState(() => _gpsBusy = false);
    _toast(msg);
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(widget.pickMode ? 'Choose address' : 'My addresses')),
        floatingActionButton: (d != null && d.canAdd)
            ? FloatingActionButton.extended(
                backgroundColor: kOrange,
                foregroundColor: Colors.white,
                onPressed: () => _openForm(),
                icon: const Icon(Icons.add_location_alt_outlined),
                label: const Text('New address'),
              )
            : null,
        body: SafeArea(
          child: _loading
              ? const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 3, height: 110))
              : d == null
                  ? EmptyState(
                      icon: Icons.cloud_off_rounded,
                      title: 'Could not load addresses',
                      message: _error,
                      action: FilledButton(onPressed: _load, child: const Text('Try again')),
                    )
                  : RefreshIndicator(color: kOrange, onRefresh: _load, child: _list(d)),
        ),
      ),
    );
  }

  Widget _list(AddressListData d) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      children: [
        ContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: _gpsBusy ? null : _useGps,
                icon: _gpsBusy
                    ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.my_location_rounded),
                label: const Text('Use my current location'),
              ),
              const SizedBox(height: 12),
              if (d.addresses.isEmpty)
                const SizedBox(
                  height: 320,
                  child: EmptyState(
                    icon: Icons.location_off_outlined,
                    title: 'No saved addresses',
                    message: 'To place an order, tap "New address" and add your address.',
                  ),
                )
              else
                for (final a in d.addresses) _card(a),
              if (!d.canAdd)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Maximum ${d.max} addresses. Remove an old one to add a new one.',
                      style: const TextStyle(color: kMuted, fontSize: 12)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _card(SavedAddress a) {
    final busy = _busyId == a.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: widget.pickMode ? () => Navigator.of(context).pop(a.id) : () => _openForm(a),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: a.isDefault ? kOrange : kBorder),
            boxShadow: kSoftShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(a.type == 'office' ? Icons.business_rounded : Icons.home_rounded, color: kOrange, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('${a.typeLabel} - ${a.fullName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
                  ),
                  if (a.isDefault)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: kOrangeSoft, borderRadius: BorderRadius.circular(20)),
                      child: const Text('Default',
                          style: TextStyle(color: kOrangeDark, fontSize: 11, fontWeight: FontWeight.w800)),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(a.fullAddress, style: const TextStyle(color: kInk, height: 1.3)),
              if (a.landmark.isNotEmpty) Text('Landmark: ${a.landmark}', style: const TextStyle(color: kMuted)),
              Text(a.phone, style: const TextStyle(color: kMuted)),
              if (!widget.pickMode) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (!a.isDefault)
                      TextButton(onPressed: busy ? null : () => _makeDefault(a), child: const Text('Make default')),
                    const Spacer(),
                    if (busy)
                      const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    else ...[
                      IconButton(
                        tooltip: 'Edit',
                        onPressed: () => _openForm(a),
                        icon: const Icon(Icons.edit_outlined, size: 20),
                      ),
                      IconButton(
                        tooltip: 'Remove',
                        onPressed: () => _delete(a),
                        icon: Icon(Icons.delete_outline, size: 20, color: Colors.red.shade700),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
