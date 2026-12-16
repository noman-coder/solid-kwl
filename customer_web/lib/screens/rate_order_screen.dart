import 'package:flutter/material.dart';

import '../models/reviews.dart';
import '../services/api.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/busy_button.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';
import '../widgets/skeleton.dart';
import '../widgets/stars.dart';

/// Order rating (Phase C14): stars + short tags + a comment for the store and (if there was one) the rider. For a delivered order, once only.
/// If already rated, shows the user's own rating and the vendor's reply (read-only). Returns `true` on success.
class RateOrderScreen extends StatefulWidget {
  final int orderId;
  final String orderNo;
  const RateOrderScreen({super.key, required this.orderId, this.orderNo = ''});

  @override
  State<RateOrderScreen> createState() => _RateOrderScreenState();
}

const List<String> _goodTags = ['Fast delivery', 'Good packing', 'Fresh items', 'Good behavior'];
const List<String> _badTags = ['Arrived late', 'Items missing / damaged', 'Bad packing', 'Poor behavior'];
const List<String> _riderGood = ['On time', 'Good behavior', 'Handled with care'];
const List<String> _riderBad = ['Arrived late', 'Poor behavior', 'Items got damaged'];

/// Combines the selected tags + the written comment into one comment ("Fast delivery, Good packing. Thank you").
String composeComment(Set<String> tags, List<String> order, String text) {
  final picked = [for (final t in order) if (tags.contains(t)) t];
  final body = text.trim();
  if (picked.isEmpty) return body;
  return body.isEmpty ? picked.join(', ') : '${picked.join(', ')}. $body';
}

class _RateOrderScreenState extends State<RateOrderScreen> {
  OrderRateForm? _form;
  ApiException? _error;
  bool _loading = true;
  bool _sending = false;
  String? _sendError;

  int _storeStars = 0;
  int _riderStars = 0;
  final Set<String> _storeTags = {};
  final Set<String> _riderTags = {};
  final TextEditingController _storeText = TextEditingController();
  final TextEditingController _riderText = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _storeText.dispose();
    _riderText.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final f = await Api.orderRateForm(widget.orderId);
      if (!mounted) return;
      setState(() {
        _form = f;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.authExpired) {
        Navigator.of(context).pop(false);
        return;
      }
      setState(() {
        _error = e;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = ApiException('Something went wrong. Please try again.', 0);
        _loading = false;
      });
    }
  }

  bool get _ready => _storeStars > 0 || _riderStars > 0;

  Future<void> _submit() async {
    final f = _form;
    if (f == null || _sending || !_ready) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      await Api.rateOrder(
        f.orderId,
        vendorRating: f.hasStore && _storeStars > 0 ? _storeStars : null,
        vendorComment: composeComment(_storeTags, [..._goodTags, ..._badTags], _storeText.text),
        riderRating: f.hasRider && _riderStars > 0 ? _riderStars : null,
        riderComment: composeComment(_riderTags, [..._riderGood, ..._riderBad], _riderText.text),
      );
      if (!mounted) return;
      AppScope.read(context).say('Thank you for your rating!');
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.authExpired) {
        Navigator.of(context).pop(false);
        return;
      }
      if (e.code == 'already_rated') {
        // Already submitted elsewhere (web): show the existing rating.
        setState(() => _sending = false);
        await _load();
        return;
      }
      setState(() {
        _sending = false;
        _sendError = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sendError = 'Something went wrong. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.orderNo.isNotEmpty ? 'Rating - Order #${widget.orderNo}' : 'Rating';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 2, height: 170));
    }
    final e = _error;
    if (e != null) {
      return EmptyState(
        icon: e.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: e.status == 404 ? 'Order not found' : 'Could not open rating',
        message: e.message,
        action: e.status == 404
            ? FilledButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Go back'))
            : FilledButton(onPressed: _load, child: const Text('Try again')),
      );
    }
    final f = _form!;
    if (f.rated && f.review != null) return _readOnly(f, f.review!);
    if (!f.canRate) {
      return EmptyState(
        icon: Icons.star_border_rounded,
        title: 'Rating is not available yet',
        message: f.message.isNotEmpty ? f.message : 'Rate after the order is delivered.',
        action: FilledButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Go back')),
      );
    }
    return _formView(f);
  }

  // ---------------------------------------------------------------- rating form

  Widget _formView(OrderRateForm f) {
    return Column(
      children: [
        Expanded(
          child: ContentWidth(
            maxWidth: 560,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                const Text('How was your order?',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: kInk)),
                const SizedBox(height: 4),
                const Text('Your rating helps other customers. You can rate one or both.',
                    style: TextStyle(color: kMuted, height: 1.3)),
                const SizedBox(height: 14),
                if (f.hasStore)
                  _RateCard(
                    icon: Icons.storefront_rounded,
                    title: f.storeName.isNotEmpty ? f.storeName : 'Store',
                    subtitle: 'Items and store experience',
                    stars: _storeStars,
                    onStars: (v) => setState(() {
                      if ((_storeStars >= 4) != (v >= 4)) _storeTags.clear(); // tags change with the star rating
                      _storeStars = v;
                    }),
                    tags: _storeStars == 0 ? const [] : (_storeStars >= 4 ? _goodTags : _badTags),
                    picked: _storeTags,
                    onTag: (t) => setState(() => _storeTags.contains(t) ? _storeTags.remove(t) : _storeTags.add(t)),
                    controller: _storeText,
                    hint: 'Write something about the store (optional)',
                    enabled: !_sending,
                  ),
                if (f.hasStore && f.hasRider) const SizedBox(height: 12),
                if (f.hasRider)
                  _RateCard(
                    icon: Icons.delivery_dining_rounded,
                    title: f.riderName.isNotEmpty ? 'Rider: ${f.riderName}' : 'Rider',
                    subtitle: 'Delivery experience',
                    stars: _riderStars,
                    onStars: (v) => setState(() {
                      if ((_riderStars >= 4) != (v >= 4)) _riderTags.clear();
                      _riderStars = v;
                    }),
                    tags: _riderStars == 0 ? const [] : (_riderStars >= 4 ? _riderGood : _riderBad),
                    picked: _riderTags,
                    onTag: (t) => setState(() => _riderTags.contains(t) ? _riderTags.remove(t) : _riderTags.add(t)),
                    controller: _riderText,
                    hint: 'Write something about the rider (optional)',
                    enabled: !_sending,
                  ),
                if (_sendError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_sendError!, style: TextStyle(color: Colors.red.shade700, fontSize: 13.5)),
                  ),
                const SizedBox(height: 8),
                const Text('A rating cannot be changed after it is sent.',
                    style: TextStyle(color: kMuted, fontSize: 12.5)),
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: kBorder))),
            child: ContentWidth(
              maxWidth: 560,
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _sending ? null : () => Navigator.of(context).pop(false),
                      child: const Text('Later'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: BusyButton(label: 'Submit rating', busy: _sending, onPressed: _ready ? _submit : null),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- previous rating

  Widget _readOnly(OrderRateForm f, MyReview r) {
    return ContentWidth(
      maxWidth: 560,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        children: [
          const Text('Your rating', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: kInk)),
          if (r.createdAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(dateTimeText(r.createdAt), style: const TextStyle(color: kMuted, fontSize: 12.5)),
            ),
          const SizedBox(height: 12),
          if (r.vendorRating != null)
            _GivenCard(
              icon: Icons.storefront_rounded,
              title: f.storeName.isNotEmpty ? f.storeName : 'Store',
              stars: r.vendorRating!,
              comment: r.vendorComment,
              reply: r.reply,
            ),
          if (r.vendorRating != null && r.riderRating != null) const SizedBox(height: 12),
          if (r.riderRating != null)
            _GivenCard(
              icon: Icons.delivery_dining_rounded,
              title: f.riderName.isNotEmpty ? 'Rider: ${f.riderName}' : 'Rider',
              stars: r.riderRating!,
              comment: r.riderComment,
              reply: '',
            ),
        ],
      ),
    );
  }
}

class _RateCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final int stars;
  final ValueChanged<int> onStars;
  final List<String> tags;
  final Set<String> picked;
  final ValueChanged<String> onTag;
  final TextEditingController controller;
  final String hint;
  final bool enabled;

  const _RateCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.stars,
    required this.onStars,
    required this.tags,
    required this.picked,
    required this.onTag,
    required this.controller,
    required this.hint,
    required this.enabled,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: kOrangeSoft,
                child: Icon(icon, color: kOrange, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5, color: kInk)),
                    Text(subtitle, style: const TextStyle(color: kMuted, fontSize: 12.5)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          StarPicker(value: stars, onChanged: onStars, enabled: enabled),
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final t in tags)
                  FilterChip(
                    label: Text(t),
                    selected: picked.contains(t),
                    showCheckmark: false,
                    onSelected: enabled ? (_) => onTag(t) : null,
                    selectedColor: kOrangeSoft,
                    labelStyle: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                        color: picked.contains(t) ? kOrangeDark : kInk),
                  ),
              ],
            ),
          ],
          if (stars > 0) ...[
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              enabled: enabled,
              maxLength: 200,
              maxLines: 3,
              minLines: 2,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(hintText: hint, counterText: ''),
            ),
          ],
        ],
      ),
    );
  }
}

class _GivenCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final int stars;
  final String comment;
  final String reply;

  const _GivenCard({
    required this.icon,
    required this.title,
    required this.stars,
    required this.comment,
    required this.reply,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: kOrange, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
              ),
              StarsView(stars: stars, size: 20),
            ],
          ),
          if (comment.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(comment, style: const TextStyle(color: kInk, height: 1.3)),
          ],
          if (reply.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: kGreenSoft, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Store reply',
                      style: TextStyle(fontWeight: FontWeight.w800, color: kGreen, fontSize: 12.5)),
                  const SizedBox(height: 2),
                  Text(reply, style: const TextStyle(color: kInk, height: 1.3)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
