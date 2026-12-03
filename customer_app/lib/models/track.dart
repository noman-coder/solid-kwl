import '../utils.dart';

/// Server ke `api/customer/orders/{id}/track/` aur `.../chat/` jawab ke hisse (Phase C10).
/// Sab fields safe parse hote hain (null / ghalat type par crash nahi).

class GeoPoint {
  final double lat;
  final double lng;
  final String name;
  const GeoPoint(this.lat, this.lng, {this.name = ''});

  /// {lat, lng} na ho / ghalat ho to null.
  static GeoPoint? from(dynamic j) {
    if (j is! Map) return null;
    final la = j['lat'];
    final lo = j['lng'];
    if (la is! num || lo is! num) return null;
    final lat = la.toDouble();
    final lng = lo.toDouble();
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return GeoPoint(lat, lng, name: s(j['name']));
  }
}

class TrackRider {
  final String name;
  final String phone;
  final String vehicle;
  const TrackRider({required this.name, required this.phone, required this.vehicle});

  factory TrackRider.fromJson(Map<String, dynamic> j) =>
      TrackRider(name: s(j['name']), phone: s(j['phone']), vehicle: s(j['vehicle']));
}

/// Rider ki live location. `active` false = map band (deliver / cancel / rider abhi raste mein nahi).
class TrackData {
  final bool active;
  final String status;
  final TrackRider? rider;
  final GeoPoint? pos;
  final GeoPoint? store;
  final GeoPoint? dest;
  final bool stale;
  final int? ageSec;
  final int? etaMin;
  final double? distanceKm;
  final int refreshSec;

  const TrackData({
    required this.active,
    required this.status,
    required this.rider,
    required this.pos,
    required this.store,
    required this.dest,
    required this.stale,
    required this.ageSec,
    required this.etaMin,
    required this.distanceKm,
    required this.refreshSec,
  });

  factory TrackData.fromJson(Map<String, dynamic> j) {
    final refresh = toI(j['refresh_sec'], 12);
    return TrackData(
      active: toB(j['active']),
      status: s(j['status']),
      rider: j['rider'] is Map ? TrackRider.fromJson(asMap(j['rider'])) : null,
      pos: GeoPoint.from(j['pos']),
      store: GeoPoint.from(j['store']),
      dest: GeoPoint.from(j['dest']),
      stale: toB(j['stale']),
      ageSec: j['age_sec'] == null ? null : toI(j['age_sec']),
      etaMin: j['eta_min'] == null ? null : toI(j['eta_min']),
      distanceKm: j['distance_km'] == null ? null : toD(j['distance_km']),
      refreshSec: refresh < 5 ? 5 : (refresh > 60 ? 60 : refresh),
    );
  }

  String get distanceText {
    final d = distanceKm;
    if (d == null) return '';
    return d < 1 ? '${(d * 1000).round()} m' : '${d.toStringAsFixed(1)} km';
  }
}

class ChatMsg {
  final int id;
  final bool mine;
  final String sender; // customer / support / bot
  final String text;
  final DateTime? time;
  final bool read;

  const ChatMsg({
    required this.id,
    required this.mine,
    required this.sender,
    required this.text,
    required this.time,
    required this.read,
  });

  factory ChatMsg.fromJson(Map<String, dynamic> j) => ChatMsg(
        id: toI(j['id']),
        mine: toB(j['mine']),
        sender: s(j['sender']),
        text: s(j['text']),
        time: DateTime.tryParse(s(j['time']))?.toLocal(),
        read: toB(j['read']),
      );
}

class ChatData {
  final int? conversationId;
  final String status; // none / active / closed
  final List<ChatMsg> messages;
  final bool hasMore;
  final bool supportTyping;

  const ChatData({
    required this.conversationId,
    required this.status,
    required this.messages,
    required this.hasMore,
    required this.supportTyping,
  });

  factory ChatData.fromJson(Map<String, dynamic> j) => ChatData(
        conversationId: j['conversation_id'] == null ? null : toI(j['conversation_id']),
        status: s(j['status']),
        messages: listOfMaps(j['messages']).map(ChatMsg.fromJson).toList(),
        hasMore: toB(j['has_more']),
        supportTyping: toB(j['is_support_typing']),
      );

  bool get closed => status == 'closed';
}
