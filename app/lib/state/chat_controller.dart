import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/content_filter.dart';
import '../core/flags.dart';
import '../core/models.dart';
import '../games/hub.dart';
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

  /// Gifts we know how to show. A gift packet naming anything else is dropped.
  Map<String, Gift> giftCatalog = const {};
  ChatPhase phase = ChatPhase.connecting;
  bool micOn = false;
  bool cameraOn = false;
  DateTime _lastPeerGift = DateTime.fromMillisecondsSinceEpoch(0);
  bool peerTyping = false;
  String? endReason;
  String? notice;

  StreamSubscription<TransportEvent>? _sub;
  Timer? _typingTimer;
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);
  final _seen = <String>{};
  final _rand = Random();

  /// Games in this chat, when games are switched on and we know who we are.
  GameHub? games;

  ChatController({required this.match, required this.transport, ContentFilter? filter, String? myId, FeatureFlags flags = FeatureFlags.empty})
      : filter = filter ?? ContentFilter() {
    if (myId != null) {
      games = GameHub(
        me: myId,
        people: [match.peer.id],
        send: (p, {to}) => transport.sendGame(p, to: to),
        flags: flags,
        names: {match.peer.id: match.peer.nickname},
        displayText: (t) {
          final v = this.filter.check(t);
          return v == FilterResult.ok ? t : ContentFilter.hiddenNote(v);
        },
        refuseText: (t) {
          final v = this.filter.check(t);
          return v == FilterResult.ok ? null : ContentFilter.explain(v);
        },
      )
        ..onLine = _gameLine
        ..onTyped = _gameTyped;
    }
  }

  void _gameLine(String line) {
    final now = DateTime.now();
    _add(ChatMessage(id: 'G${now.microsecondsSinceEpoch}', mine: false, text: line, at: now, kind: 'game'));
    notifyListeners();
  }

  /// Text typed in a game joins the chat's history, so a report carries it
  /// like any other message.
  void _gameTyped(String from, String text) {
    final now = DateTime.now();
    final mine = from != match.peer.id;
    final v = filter.check(text);
    _add(ChatMessage(
        id: 'T${now.microsecondsSinceEpoch}',
        mine: mine,
        text: text,
        at: now,
        kind: 'gametext',
        hiddenNote: mine || v == FilterResult.ok ? null : ContentFilter.hiddenNote(v)));
  }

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
        _startMedia();
      case PeerGift(:final key):
        final g = giftCatalog[key];
        final now = DateTime.now();
        // At most one gift line every 2 seconds, so nobody can flood the chat.
        if (g == null || now.difference(_lastPeerGift).inMilliseconds < 2000) return;
        _lastPeerGift = now;
        _add(ChatMessage(id: 'g${now.microsecondsSinceEpoch}', mine: false, text: '${g.emoji} ${g.name}', at: now, kind: 'gift'));
      case PeerMediaChanged():
        break;
      case PeerGamePacket(:final from, :final packet):
        games?.handle(from, packet);
        return;
      case PeerMessage(:final id, :final text, :final at):
        if (!_seen.add('p$id')) return;
        peerTyping = false;
        _typingTimer?.cancel();
        // Check what arrives too: a modified app can skip the send-side filter.
        final verdict = filter.check(text);
        _add(ChatMessage(
            id: id,
            mine: false,
            text: text,
            at: at,
            hiddenNote: verdict == FilterResult.ok ? null : ContentFilter.hiddenNote(verdict)));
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

  bool get isVoice => match.mode == 'voice';
  bool get isVideo => match.mode == 'video';
  bool get hasMedia => isVoice || isVideo;

  Future<void> _startMedia() async {
    if (!hasMedia) return;
    await toggleMic(true);
    if (isVideo) await toggleCamera(true);
  }

  Future<void> toggleMic([bool? on]) async {
    if (!hasMedia || phase != ChatPhase.live) return;
    final want = on ?? !micOn;
    try {
      await transport.setMicrophone(want);
      micOn = want;
    } catch (_) {
      notice = "Couldn't use the microphone. Check Tapri's permissions in Settings.";
    }
    notifyListeners();
  }

  Future<void> toggleCamera([bool? on]) async {
    if (!isVideo || phase != ChatPhase.live) return;
    final want = on ?? !cameraOn;
    try {
      await transport.setCamera(want);
      cameraOn = want;
    } catch (_) {
      notice = "Couldn't use the camera. Check Tapri's permissions in Settings.";
    }
    notifyListeners();
  }

  /// Shows a gift we paid for and tells the other side. Call it after the
  /// server has taken the coins.
  Future<void> showSentGift(Gift g) async {
    if (phase != ChatPhase.live) return;
    final now = DateTime.now();
    _add(ChatMessage(id: 'g${now.microsecondsSinceEpoch}', mine: true, text: '${g.emoji} ${g.name}', at: now, kind: 'gift'));
    notifyListeners();
    try {
      await transport.sendGift(g.key);
    } catch (_) {}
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
  List<ChatMessage> lastForReport() {
    final typed = messages.where((m) => !m.isNote).toList();
    return typed.length <= reportWindow ? typed : typed.sublist(typed.length - reportWindow);
  }

  /// We're leaving: tell the other side, then hang up.
  Future<void> leave(String reason) async {
    if (phase == ChatPhase.ended) return;
    await transport.sendBye(reason);
    // End here first, so our own hang-up below isn't mistaken for the other
    // person leaving (it fires a "disconnected" event).
    _end(reason);
    // Hang up straight away. The server decides who used a skip partly by
    // who is still in the room, so lingering after goodbye would make the
    // other person look like the one who left.
    await transport.hangUp();
  }

  void _end(String reason) {
    if (phase == ChatPhase.ended) return;
    games?.endAll();
    phase = ChatPhase.ended;
    endReason = reason;
    peerTyping = false;
    _typingTimer?.cancel();
    if (micOn) transport.setMicrophone(false).catchError((_) {});
    if (cameraOn) transport.setCamera(false).catchError((_) {});
    micOn = false;
    cameraOn = false;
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
