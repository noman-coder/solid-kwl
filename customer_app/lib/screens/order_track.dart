import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/track.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/notice_card.dart';

/// Live map (Phase C10): markers for the store, home and rider (OpenStreetMap). The rider's
/// location refreshes every 10-15 seconds; once delivered / cancelled the map goes away by itself ("Order is no longer on the way").
/// On going back it returns `true` if the order state changed (to refresh the detail).
class OrderTrackScreen extends StatefulWidget {
  final int orderId;
  final String orderNo;
  const OrderTrackScreen({super.key, required this.orderId, this.orderNo = ''});

  @override
  State<OrderTrackScreen> createState() => _OrderTrackScreenState();
}

class _OrderTrackScreenState extends State<OrderTrackScreen> {
  static const LatLng _fallbackCenter = LatLng(30.3753, 69.3451); // Pakistan

  final MapController _mc = MapController();
  TrackData? _t;
  ApiException? _error;
  bool _loading = true;
  bool _netIssue = false; // fresh location not received, showing the old one
  bool _mapReady = false;
  bool _autoFit = true; // until the customer moves the map themselves
  bool _ended = false;
  Timer? _timer;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _mc.dispose();
    super.dispose();
  }

  void _schedule(int sec) {
    _timer?.cancel();
    if (_ended) return;
    _timer = Timer(Duration(seconds: sec), () {
      if (mounted) _load(silent: true);
    });
  }

  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final t = await Api.orderTrack(widget.orderId);
      if (!mounted || seq != _seq) return;
      setState(() {
        _t = t;
        _loading = false;
        _error = null;
        _netIssue = false;
        _ended = !t.active;
      });
      if (t.active) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _fit());
      }
      _schedule(t.refreshSec);
    } on ApiException catch (e) {
      if (!mounted || seq != _seq) return;
      if (e.authExpired) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _loading = false;
        if (_t == null) {
          _error = e;
        } else {
          _netIssue = true;
        }
      });
      if (e.status != 404) _schedule(15);
    }
  }

  List<LatLng> _points(TrackData t) => [
        if (t.pos != null) LatLng(t.pos!.lat, t.pos!.lng),
        if (t.dest != null) LatLng(t.dest!.lat, t.dest!.lng),
        if (t.store != null) LatLng(t.store!.lat, t.store!.lng),
      ];

  void _fit({bool force = false}) {
    final t = _t;
    if (!mounted || !_mapReady || t == null || !t.active) return;
    if (!_autoFit && !force) return;
    final pts = _points(t);
    if (pts.isEmpty) return;
    try {
      if (pts.length == 1) {
        _mc.move(pts.first, 16);
      } else {
        _mc.fitCamera(CameraFit.coordinates(coordinates: pts, padding: const EdgeInsets.all(64), maxZoom: 16));
      }
    } catch (_) {
      // map not ready yet: try again on the next refresh
    }
  }

  Future<void> _call(String phone) async {
    final ok = await openUrl('tel:$phone');
    if (!ok && mounted) AppScope.read(context).say('Could not place the call. Number: $phone');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.orderNo.isEmpty ? 'Live map' : 'Live map  #${widget.orderNo}')),
      body: _body(),
    );
  }

  Widget _body() {
    final t = _t;
    if (_loading && t == null) return const Center(child: CircularProgressIndicator());
    if (t == null) {
      final e = _error;
      final notFound = e?.status == 404;
      return EmptyState(
        icon: notFound ? Icons.search_off_rounded : (e?.isNetwork == true ? Icons.wifi_off_rounded : Icons.error_outline_rounded),
        title: notFound ? 'Order not found' : (e?.isNetwork == true ? 'No internet connection' : 'Could not load the map'),
        message: e?.message,
        action: notFound
            ? FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Go back'))
            : FilledButton(onPressed: _load, child: const Text('Try again')),
      );
    }
    if (!t.active) return _endState(t);

    final pts = _points(t);
    final center = pts.isNotEmpty ? pts.first : _fallbackCenter;
    return Stack(
      children: [
        FlutterMap(
          mapController: _mc,
          options: MapOptions(
            initialCenter: center,
            initialZoom: pts.isEmpty ? 5 : 15,
            minZoom: 3,
            maxZoom: 18,
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
            onMapReady: () {
              _mapReady = true;
              _fit(force: true);
            },
            onPositionChanged: (pos, hasGesture) {
              if (hasGesture && _autoFit) setState(() => _autoFit = false);
            },
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.khanewal.customer.app',
            ),
            MarkerLayer(markers: [
              if (t.store != null)
                _marker(LatLng(t.store!.lat, t.store!.lng), Icons.storefront_rounded, kOrangeDark, 'Store'),
              if (t.dest != null) _marker(LatLng(t.dest!.lat, t.dest!.lng), Icons.home_rounded, kGreen, 'You'),
              if (t.pos != null)
                _marker(LatLng(t.pos!.lat, t.pos!.lng), Icons.two_wheeler_rounded, kOrange, 'Rider', big: true),
            ]),
            const RichAttributionWidget(
              alignment: AttributionAlignment.bottomLeft,
              attributions: [TextSourceAttribution('© OpenStreetMap contributors')],
            ),
          ],
        ),
        if (_netIssue)
          const Positioned(
            top: 10,
            left: 12,
            right: 12,
            child: NoticeCard(level: NoticeLevel.warn, text: 'Network problem - showing the old location'),
          ),
        if (!_autoFit)
          Positioned(
            right: 12,
            bottom: 190,
            child: FloatingActionButton.small(
              heroTag: 'recenter',
              backgroundColor: Colors.white,
              foregroundColor: kOrange,
              onPressed: () {
                setState(() => _autoFit = true);
                _fit(force: true);
              },
              child: const Icon(Icons.my_location_rounded),
            ),
          ),
        Positioned(left: 0, right: 0, bottom: 0, child: _infoCard(t)),
      ],
    );
  }

  Marker _marker(LatLng p, IconData icon, Color color, String label, {bool big = false}) {
    final size = big ? 46.0 : 38.0;
    return Marker(
      point: p,
      width: 70,
      height: 66,
      child: Semantics(
        label: label,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: kSoftShadow,
              ),
              child: Icon(icon, color: Colors.white, size: big ? 26 : 21),
            ),
            Container(
              margin: const EdgeInsets.only(top: 2),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
              child: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: kInk)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoCard(TrackData t) {
    final r = t.rider;
    final eta = t.etaMin;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: ContentWidth(
          child: Card(
            elevation: 4,
            shadowColor: Colors.black26,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const CircleAvatar(backgroundColor: kOrangeSoft, child: Icon(Icons.two_wheeler_rounded, color: kOrange)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(r?.name ?? 'Rider',
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                            Text(
                              eta != null
                                  ? 'About $eta min${t.distanceText.isEmpty ? '' : '  •  ${t.distanceText} away'}'
                                  : (t.pos == null ? 'Rider location not available yet' : 'Rider is on the way'),
                              style: const TextStyle(color: kMuted),
                            ),
                          ],
                        ),
                      ),
                      if (r != null && r.phone.isNotEmpty)
                        IconButton.filled(
                          tooltip: 'Call rider',
                          style: IconButton.styleFrom(backgroundColor: kGreen),
                          onPressed: () => _call(r.phone),
                          icon: const Icon(Icons.call_rounded),
                        ),
                    ],
                  ),
                  if (t.pos != null && t.stale) ...[
                    const SizedBox(height: 10),
                    const NoticeCard(level: NoticeLevel.warn, text: 'The rider location has not updated for a while.'),
                  ],
                  if (t.dest == null) ...[
                    const SizedBox(height: 10),
                    const Text('Your location is not saved, so the ETA cannot be shown.',
                        style: TextStyle(color: kMuted, fontSize: 12.5)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _endState(TrackData t) {
    final delivered = t.status == 'delivered' || t.status == 'invoiced';
    return EmptyState(
      icon: delivered ? Icons.check_circle_outline_rounded : Icons.map_outlined,
      title: delivered ? 'Order has arrived' : 'No live map right now',
      message: delivered
          ? 'The map is no longer needed. Thank you!'
          : 'The map will appear here when the rider is on the way.',
      action: FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Back to order')),
    );
  }
}
