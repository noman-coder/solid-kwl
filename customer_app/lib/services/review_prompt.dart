import 'package:in_app_review/in_app_review.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Google Play's own rating box, after a delivered order.
/// Play decides whether the box really appears, so no message or button is shown around it.
class ReviewPrompt {
  static const String _kLast = 'review_asked_at';
  static const Duration _gap = Duration(days: 90);
  static bool _busy = false;

  static Future<void> afterDelivery() async {
    if (_busy) return;
    _busy = true;
    try {
      final p = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - (p.getInt(_kLast) ?? 0) < _gap.inMilliseconds) return;
      final review = InAppReview.instance;
      if (!await review.isAvailable()) return;
      await review.requestReview();
      await p.setInt(_kLast, now);
    } catch (_) {
      // no Play Store on this phone: nothing to do
    } finally {
      _busy = false;
    }
  }
}
