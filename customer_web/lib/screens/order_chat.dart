import 'dart:async';

import 'package:flutter/material.dart';

import '../models/track.dart';
import '../services/api.dart';
import '../theme.dart';
import '../utils.dart';
import '../widgets/content_width.dart';
import '../widgets/empty_state.dart';

/// A message that is being sent (or failed) - before it appears in the server list.
class _Pending {
  final int key;
  final String text;
  bool failed;
  String error;
  _Pending(this.key, this.text, {this.failed = false, this.error = ''});
}

/// Order chat (Phase C10): bubbles, "support is typing", new messages refresh automatically (every 5 seconds).
/// This is a chat with Support (admin / AI); each order has its own chat so support knows which order is being discussed.
/// To talk to the store / rider there is a call button (on order detail / the live map).
class OrderChatScreen extends StatefulWidget {
  final int orderId;
  final String orderNo;
  const OrderChatScreen({super.key, required this.orderId, required this.orderNo});

  @override
  State<OrderChatScreen> createState() => _OrderChatScreenState();
}

class _OrderChatScreenState extends State<OrderChatScreen> {
  static const Duration _poll = Duration(seconds: 5);
  static const List<String> _quick = ['When will my order arrive?', 'I want to change my order', 'Where is my rider?'];

  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<ChatMsg> _msgs = [];
  final List<_Pending> _pending = [];
  ApiException? _error;
  bool _loading = true;
  bool _typing = false;
  bool _closed = false;
  bool _fetching = false;
  bool _sending = false;
  bool _stickBottom = true;
  Timer? _timer;
  int _tempKey = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients) _stickBottom = _scroll.position.maxScrollExtent - _scroll.position.pixels < 80;
    });
    _fetch(first: true);
    _timer = Timer.periodic(_poll, (_) {
      if (mounted && !_loading && _error == null) _fetch();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  int get _lastId => _msgs.isEmpty ? 0 : _msgs.last.id;

  Future<void> _fetch({bool first = false}) async {
    if (_fetching) return;
    _fetching = true;
    if (first && !_loading) setState(() => _loading = true);
    try {
      final d = await Api.orderChat(widget.orderId, afterId: first ? 0 : _lastId);
      if (!mounted) return;
      final seen = _msgs.map((m) => m.id).toSet();
      final fresh = d.messages.where((m) => !seen.contains(m.id)).toList();
      setState(() {
        _loading = false;
        _error = null;
        _typing = d.supportTyping;
        _closed = d.closed;
        if (fresh.isNotEmpty) {
          _msgs.addAll(fresh);
          // your own sent messages that now appear in the server list (remove from pending)
          for (final m in fresh.where((m) => m.mine)) {
            final i = _pending.indexWhere((p) => !p.failed && p.text == m.text);
            if (i >= 0) _pending.removeAt(i);
          }
        }
      });
      if (fresh.isNotEmpty || first) _toBottom(force: first);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.authExpired) {
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _loading = false;
        if (_msgs.isEmpty && first) _error = e;
      });
    } finally {
      _fetching = false;
    }
  }

  void _toBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (force || _stickBottom) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _input.text).trim();
    if (text.isEmpty || _sending) return;
    final p = _Pending(++_tempKey, text);
    setState(() {
      _pending.add(p);
      _sending = true;
      if (preset == null) _input.clear();
    });
    _stickBottom = true;
    _toBottom(force: true);
    await _deliver(p);
  }

  Future<void> _deliver(_Pending p) async {
    setState(() {
      p.failed = false;
      p.error = '';
      _sending = true;
    });
    try {
      final m = await Api.sendChat(widget.orderId, p.text);
      if (!mounted) return;
      setState(() {
        _pending.remove(p);
        if (!_msgs.any((x) => x.id == m.id)) _msgs.add(m);
        _closed = false;
      });
      _toBottom(force: true);
      // to show the support / bot reply quickly
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) _fetch();
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.authExpired) {
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        p.failed = true;
        p.error = e.message;
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Chat with support', style: TextStyle(fontSize: 18)),
            Text('Order #${widget.orderNo}', style: const TextStyle(fontSize: 12.5, color: kMuted, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(child: _list()),
          _composer(),
        ],
      ),
    );
  }

  Widget _list() {
    if (_loading && _msgs.isEmpty) return const Center(child: CircularProgressIndicator());
    if (_error != null && _msgs.isEmpty) {
      final e = _error!;
      return EmptyState(
        icon: e.status == 404 ? Icons.search_off_rounded : (e.isNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded),
        title: e.status == 404 ? 'Order not found' : (e.isNetwork ? 'No internet connection' : 'Could not load chat'),
        message: e.message,
        action: e.status == 404
            ? FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Go back'))
            : FilledButton(onPressed: () => _fetch(first: true), child: const Text('Try again')),
      );
    }
    final empty = _msgs.isEmpty && _pending.isEmpty;
    final total = _msgs.length + _pending.length;
    return ContentWidth(
      maxWidth: 640,
      child: Column(
        children: [
          if (_closed)
            Container(
              width: double.infinity,
              color: const Color(0xFFFEF3C7),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: const Text('The previous chat has ended. Sending a new message will start a new chat.',
                  style: TextStyle(color: Color(0xFF92400E), fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          Expanded(
            child: empty
                ? _intro()
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    itemCount: total + (_typing ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i < _msgs.length) return _Bubble(text: _msgs[i].text, mine: _msgs[i].mine, bot: _msgs[i].sender == 'bot', time: _msgs[i].time);
                      if (i < total) {
                        final p = _pending[i - _msgs.length];
                        return _Bubble(
                          text: p.text,
                          mine: true,
                          pending: !p.failed,
                          failed: p.failed,
                          errorText: p.error,
                          onRetry: p.failed ? () => _deliver(p) : null,
                        );
                      }
                      return const Padding(
                        padding: EdgeInsets.only(left: 4, top: 4),
                        child: Text('Support is typing…', style: TextStyle(color: kMuted, fontStyle: FontStyle.italic)),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _intro() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(height: 24),
          const CircleAvatar(radius: 36, backgroundColor: kOrangeSoft, child: Icon(Icons.support_agent_rounded, size: 38, color: kOrange)),
          const SizedBox(height: 14),
          Text('Ask about Order #${widget.orderNo}',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
          const SizedBox(height: 6),
          const Text('Our team or assistant will reply.', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final q in _quick) ActionChip(label: Text(q), onPressed: _sending ? null : () => _send(q)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _composer() {
    return Material(
      color: Colors.white,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: ContentWidth(
            maxWidth: 640,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: 2000,
                    textCapitalization: TextCapitalization.sentences,
                    keyboardType: TextInputType.multiline,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(hintText: 'Type a message…', counterText: '', isDense: true),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  tooltip: 'Send',
                  onPressed: _sending || _input.text.trim().isEmpty ? null : _send,
                  icon: const Icon(Icons.send_rounded),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final String text;
  final bool mine;
  final bool bot;
  final DateTime? time;
  final bool pending;
  final bool failed;
  final String errorText;
  final VoidCallback? onRetry;

  const _Bubble({
    required this.text,
    required this.mine,
    this.bot = false,
    this.time,
    this.pending = false,
    this.failed = false,
    this.errorText = '',
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final bg = mine ? (failed ? const Color(0xFFFEE2E2) : kOrange) : (bot ? kGreenSoft : Colors.white);
    final fg = mine && !failed ? Colors.white : kInk;
    final maxW = MediaQuery.sizeOf(context).width * 0.78;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Column(
          crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(16),
                    topRight: const Radius.circular(16),
                    bottomLeft: Radius.circular(mine ? 16 : 4),
                    bottomRight: Radius.circular(mine ? 4 : 16),
                  ),
                  border: mine ? null : Border.all(color: kBorder),
                ),
                child: Opacity(
                  opacity: pending ? 0.7 : 1,
                  child: Text(text, style: TextStyle(color: fg, height: 1.3, fontSize: 15)),
                ),
              ),
            ),
            if (failed)
              InkWell(
                onTap: onRetry,
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(errorText.isEmpty ? 'Not sent. Tap to send again.' : '$errorText  •  Resend',
                      style: const TextStyle(color: Color(0xFFB91C1C), fontSize: 12, fontWeight: FontWeight.w700)),
                ),
              )
            else if (bot || (!mine && !pending))
              Padding(
                padding: const EdgeInsets.only(top: 2, left: 4),
                child: Text('${bot ? 'Assistant' : 'Support'}  •  ${dateTimeText(time)}',
                    style: const TextStyle(color: kMuted, fontSize: 11.5)),
              )
            else if (!pending && time != null)
              Padding(
                padding: const EdgeInsets.only(top: 2, right: 4),
                child: Text(dateTimeText(time), style: const TextStyle(color: kMuted, fontSize: 11.5)),
              ),
          ],
        ),
      ),
    );
  }
}
