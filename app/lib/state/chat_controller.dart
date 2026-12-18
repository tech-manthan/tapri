import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/content_filter.dart';
import '../core/models.dart';
import '../services/chat_transport.dart';

enum ChatPhase { connecting, live, ended }

/// One chat with one stranger. Messages live only in this object and vanish
/// when it is disposed. The last [reportWindow] are kept so a report can
/// carry them to moderators, which is the only time a chat leaves the phone.
class ChatController extends ChangeNotifier {
  static const reportWindow = 20;
  static const maxLength = ChatWire.maxText;

  final MatchFound match;
  final ChatTransport transport;
  final ContentFilter filter;

  final List<ChatMessage> messages = [];
  ChatPhase phase = ChatPhase.connecting;
  bool peerTyping = false;
  String? endReason;
  String? notice;

  StreamSubscription<TransportEvent>? _sub;
  Timer? _typingTimer;
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);
  final _seen = <String>{};
  final _rand = Random();

  ChatController({required this.match, required this.transport, ContentFilter? filter})
      : filter = filter ?? ContentFilter();

  Future<void> start() async {
    _sub = transport.events.listen(_onEvent);
    try {
      await transport.connect(match.livekitUrl, match.token);
    } catch (_) {
      _end('connect_failed');
    }
  }

  void _onEvent(TransportEvent e) {
    if (phase == ChatPhase.ended) return;
    switch (e) {
      case TransportConnected():
        phase = ChatPhase.live;
      case PeerMessage(:final id, :final text, :final at):
        if (!_seen.add('p$id')) return;
        peerTyping = false;
        _typingTimer?.cancel();
        _add(ChatMessage(id: id, mine: false, text: text, at: at));
      case PeerTyping():
        peerTyping = true;
        _typingTimer?.cancel();
        _typingTimer = Timer(const Duration(seconds: 4), () {
          peerTyping = false;
          notifyListeners();
        });
      case PeerLeft(:final reason):
        _end(reason == 'disconnected' ? 'disconnected' : 'peer_left');
        return;
    }
    notifyListeners();
  }

  void _add(ChatMessage m) {
    messages.add(m);
    // Keep memory small on long chats; the screen only needs recent ones.
    if (messages.length > 500) messages.removeRange(0, messages.length - 500);
  }

  /// Sends a message. Returns why it was refused, or null when it went.
  Future<String?> send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || phase != ChatPhase.live) return null;
    if (text.length > maxLength) return 'Keep it under $maxLength characters.';
    final verdict = filter.check(text);
    if (verdict != FilterResult.ok) {
      notice = ContentFilter.explain(verdict);
      notifyListeners();
      return notice;
    }
    notice = null;
    final id = '${DateTime.now().microsecondsSinceEpoch}${_rand.nextInt(1000)}';
    final at = DateTime.now();
    _add(ChatMessage(id: id, mine: true, text: text, at: at));
    notifyListeners();
    try {
      await transport.sendMessage(id, text, at);
    } catch (_) {
      notice = "That message didn't send. Check your internet.";
      notifyListeners();
    }
    return null;
  }

  /// Tells the other side we're typing, at most every 3 seconds.
  void typing() {
    if (phase != ChatPhase.live) return;
    final now = DateTime.now();
    if (now.difference(_lastTypingSent).inSeconds < 3) return;
    _lastTypingSent = now;
    transport.sendTyping().catchError((_) {});
  }

  /// The messages a report carries: the last 20, both sides.
  List<ChatMessage> lastForReport() =>
      messages.length <= reportWindow ? List.of(messages) : messages.sublist(messages.length - reportWindow);

  /// We're leaving: tell the other side, then hang up.
  Future<void> leave(String reason) async {
    if (phase == ChatPhase.ended) return;
    await transport.sendBye(reason);
    _end(reason);
  }

  void _end(String reason) {
    if (phase == ChatPhase.ended) return;
    phase = ChatPhase.ended;
    endReason = reason;
    peerTyping = false;
    _typingTimer?.cancel();
    notifyListeners();
  }

  @override
  void dispose() {
    _typingTimer?.cancel();
    _sub?.cancel();
    transport.close();
    messages.clear();
    super.dispose();
  }
}
