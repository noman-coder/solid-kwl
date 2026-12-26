import 'package:url_launcher/url_launcher.dart';

/// The name shown inside the app (the phone icon name comes from the workflow's APP_NAME).
/// The name comes only from the workflow's `APP_NAME` (--dart-define=APP_NAME=...); if missing, this placeholder is used.
const String kAppName = String.fromEnvironment('APP_NAME', defaultValue: 'Customer App');

/// App version (keep in sync with the version in pubspec.yaml).
const String kAppVersion = '1.0.10 (27)';

/// Turn any value into safe text (null -> '').
String s(dynamic v) => v == null ? '' : v.toString();

Map<String, dynamic> asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// Turn a JSON list into a list of [Map] (an empty list for invalid / null).
List<Map<String, dynamic>> listOfMaps(dynamic v) => v is List
    ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <Map<String, dynamic>>[];

double toD(dynamic v, [double fallback = 0]) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? fallback;
  return fallback;
}

int toI(dynamic v, [int fallback = 0]) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

bool toB(dynamic v) => v == true || v == 1 || v == '1' || v == 'true' || v == 'True';

/// 4500 -> "4,500", 12.5 -> "12.5"
String numText(dynamic v) {
  if (v is! num) return s(v);
  final isWhole = v == v.roundToDouble();
  final str = isWhole ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  final parts = str.split('.');
  final neg = parts[0].startsWith('-');
  final digits = neg ? parts[0].substring(1) : parts[0];
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
    buf.write(digits[i]);
  }
  return '${neg ? '-' : ''}$buf${parts.length > 1 ? '.${parts[1]}' : ''}';
}

/// "Rs 4,500"
String rs(dynamic v) => 'Rs ${numText(v)}';

const List<String> _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
];

/// "2026-11-05" -> "5 Nov 2026" (date only). Empty if it cannot be parsed.
String dateText(String ymd) {
  final d = DateTime.tryParse(ymd);
  if (d == null) return '';
  return '${d.day} ${_months[d.month - 1]} ${d.year}';
}

/// "5 Nov, 3:45 PM" (if the date is today: "Today, 3:45 PM"). Empty if null.
String dateTimeText(DateTime? t) {
  if (t == null) return '';
  final n = DateTime.now();
  final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final mm = t.minute.toString().padLeft(2, '0');
  final clock = '$h12:$mm ${t.hour >= 12 ? 'PM' : 'AM'}';
  if (t.year == n.year && t.month == n.month && t.day == n.day) return 'Today, $clock';
  final y = t.year == n.year ? '' : ' ${t.year}';
  return '${t.day} ${_months[t.month - 1]}$y, $clock';
}

/// Time left: "3 days left" / "5 hours left" / "20 minutes left". "Expired" when it is over.
String timeLeftText(Duration d) {
  if (d.inSeconds <= 0) return 'Expired';
  if (d.inDays >= 1) return '${d.inDays} ${d.inDays == 1 ? 'day' : 'days'} left';
  if (d.inHours >= 1) return '${d.inHours} ${d.inHours == 1 ? 'hour' : 'hours'} left';
  if (d.inMinutes >= 1) return '${d.inMinutes} ${d.inMinutes == 1 ? 'minute' : 'minutes'} left';
  return 'Less than 1 minute left';
}

// ------------------------------------------------------------------ form check (same rules as the server)

/// Pakistani mobile: 03XXXXXXXXX / +923XXXXXXXXX / 923XXXXXXXXX (same as the server `is_valid_phone`).
final RegExp _phoneRe = RegExp(r'^(\+92|92|0)?3\d{9}$');
bool isValidPhone(String v) => _phoneRe.hasMatch(v.replaceAll(' ', '').replaceAll('-', ''));

final RegExp _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
bool isValidEmail(String v) => _emailRe.hasMatch(v.trim());

const int kMinPassword = 8;

/// The first problem with a password (null = OK). The server has an even stricter check (common passwords); its
/// message is shown clearly in the app.
String? passwordProblem(String pw, List<String> hints) {
  if (pw.length < kMinPassword) return 'Password must be at least $kMinPassword characters.';
  if (pw.length > 128) return 'Password must not be longer than 128 characters.';
  if (!RegExp(r'[A-Za-z]').hasMatch(pw) || !RegExp(r'\d').hasMatch(pw)) {
    return 'Password must contain at least one letter and one number.';
  }
  if (pw.split('').toSet().length <= 2) return 'Password must not just repeat one or two characters.';
  final low = pw.toLowerCase();
  for (final h in hints) {
    final t = h.trim().toLowerCase();
    if (t.length >= 4 && low.contains(t)) return 'Password must not contain your name, phone or username.';
  }
  return null;
}

/// Open an external link / the phone dialer. Returns false if it cannot be opened.
Future<bool> openUrl(String url) async {
  try {
    return await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}
