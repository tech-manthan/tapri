import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/content_filter.dart';
import '../core/flags.dart';
import '../core/models.dart';
import '../games/hub.dart';
import '../services/chat_transport.dart';
import '../services/media.dart';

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

  /// Icebreakers by number, from the server's list.
  Map<int, String> icebreakerTexts = const {};
  DateTime _lastIce = DateTime.fromMillisecondsSinceEpoch(0);

  /// View-once photos. Only photos the server announced may arrive; their
  /// bytes live in memory until opened once, then they're gone.
  NudityScanner? scanner;
  final Map<String, int> _allowedPhotos = {};
  final Map<String, Map<int, List<int>>> _incoming = {};
  final Map<String, Uint8List> _photos = {};

  /// Live translation of the other person's messages, on the phone.
  Translator? translator;
  String translateTo = 'en';
  bool translateOn = false;
  final Map<String, String> translations = {};

  /// Watch together.
  final watch = WatchTogether();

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
      case ServerNotice(:final data):
        _onServer(data);
      case PeerIcebreaker(:final id):
        final text = icebreakerTexts[id];
        final now = DateTime.now();
        if (text == null || now.difference(_lastIce).inMilliseconds < 2000) return;
        _lastIce = now;
        _add(ChatMessage(id: 'i${now.microsecondsSinceEpoch}', mine: false, text: text, at: now, kind: 'ice'));
      case PeerPhotoChunk(:final pid, :final index, :final count, :final bytes):
        _onPhotoChunk(pid, index, count, bytes);
        return;
      case PeerWatch(:final action, :final videoId, :final positionMs):
        watch.fromPeer(action, videoId, positionMs);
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
        if (translateOn && verdict == FilterResult.ok) _translate(id, text);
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

  // --- Icebreakers ----------------------------------------------------------

  /// Shows an icebreaker from the list and sends the other side its number.
  Future<void> sendIcebreaker(int id) async {
    final text = icebreakerTexts[id];
    if (text == null || phase != ChatPhase.live) return;
    final now = DateTime.now();
    _add(ChatMessage(id: 'i${now.microsecondsSinceEpoch}', mine: true, text: text, at: now, kind: 'ice'));
    notifyListeners();
    try {
      await transport.sendRaw(ChatWire.icebreaker(id));
    } catch (_) {}
  }

  // --- Server notices and view-once photos ---------------------------------

  void _onServer(Map<String, dynamic> d) {
    if (d['t'] == 'photo_ok' && d['from']?.toString() == match.peer.id) {
      final pid = d['pid']?.toString();
      final secs = d['seconds'];
      if (pid != null && _allowedPhotos.length < 20) _allowedPhotos[pid] = secs is int ? secs.clamp(3, 30) : 10;
    }
  }

  void _onPhotoChunk(String pid, int index, int count, List<int> bytes) {
    // A photo the server didn't announce is dropped.
    if (!_allowedPhotos.containsKey(pid) || _photos.containsKey(pid)) return;
    final parts = _incoming.putIfAbsent(pid, () => {});
    if (_incoming.length > 2) {
      _incoming.remove(pid);
      return;
    }
    parts[index] = bytes;
    if (parts.length < count) return;
    _incoming.remove(pid);
    final all = <int>[for (var i = 0; i < count; i++) ...?parts[i]];
    if (parts.length != count || all.length > 200 * 1024) return;
    _checkIncoming(pid, Uint8List.fromList(all));
  }

  Future<void> _checkIncoming(String pid, Uint8List jpeg) async {
    final size = jpegSize(jpeg);
    final sane = size != null && size.$1 <= maxIncomingPhotoSide && size.$2 <= maxIncomingPhotoSide;
    final score = sane ? await scanner?.score(jpeg) : null;
    final now = DateTime.now();
    final safe = score != null && score < NudityScanner.blockAt;
    if (safe) _photos[pid] = jpeg;
    _add(ChatMessage(id: pid, mine: false, text: safe ? 'Photo' : photoBlockedNote, at: now, kind: 'photo', hiddenNote: safe ? null : photoBlockedNote));
    notifyListeners();
  }

  bool hasPhoto(String pid) => _photos.containsKey(pid);

  /// How long a photo shows once opened.
  int photoSeconds(String pid) => _allowedPhotos[pid] ?? 10;

  /// Opens a view-once photo. After this it's gone from the phone.
  Uint8List? openPhoto(String pid) => _photos.remove(pid);

  /// Sends a photo the server gave a ticket for. [jpeg] has been checked.
  Future<void> sendPhoto(String pid, Uint8List jpeg) async {
    if (phase != ChatPhase.live) return;
    final n = (jpeg.length / ChatWire.photoChunkBytes).ceil();
    if (n > ChatWire.maxPhotoChunks) return;
    for (var i = 0; i < n; i++) {
      final end = (i + 1) * ChatWire.photoChunkBytes;
      await transport.sendRaw(ChatWire.photoChunk(pid, i, n, jpeg.sublist(i * ChatWire.photoChunkBytes, end > jpeg.length ? jpeg.length : end)));
    }
    _add(ChatMessage(id: pid, mine: true, text: 'You sent a view-once photo', at: DateTime.now(), kind: 'photo'));
    notifyListeners();
  }

  // --- Translation ---------------------------------------------------------

  void setTranslate(bool on) {
    translateOn = on && translator != null;
    if (translateOn) {
      for (final m in messages.where((m) => !m.mine && m.kind == 'text' && !m.isHidden && !translations.containsKey(m.id))) {
        _translate(m.id, m.text);
      }
    }
    notifyListeners();
  }

  Future<void> _translate(String id, String text) async {
    final t = await translator?.translate(text, translateTo);
    if (t == null || t.trim().isEmpty || t == text) return;
    // The translation goes through the same filter: a number written out in
    // one language comes back as digits in another.
    if (filter.check(t) != FilterResult.ok) return;
    translations[id] = t;
    notifyListeners();
  }

  // --- Watch together ------------------------------------------------------

  Future<void> sendWatch(String action, {String? videoId, int positionMs = 0}) async {
    if (phase != ChatPhase.live) return;
    watch.fromMe(action, videoId, positionMs);
    notifyListeners();
    try {
      await transport.sendRaw(ChatWire.watch(action, videoId, positionMs));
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
    _photos.clear();
    _incoming.clear();
    translations.clear();
    super.dispose();
  }
}

/// Watch together: one side suggests a YouTube video, the other must say
/// yes before anything loads, then play, pause and seek stay in step.
class WatchTogether extends ChangeNotifier {
  /// A video the other person suggested that we haven't said yes to.
  String? offered;

  /// The video both have agreed to.
  String? videoId;
  bool playing = false;
  int positionMs = 0;

  /// Set when the other side wants us to jump to a time.
  int? seekTo;

  void fromPeer(String action, String? video, int pos) {
    switch (action) {
      case 'load':
        if (video != null) offered = video;
      case 'accept':
        if (video != null && video == _proposed) videoId = video;
      case 'play' || 'pause' || 'seek':
        if (videoId == null) return;
        playing = action == 'play' || (action == 'seek' && playing);
        positionMs = pos;
        seekTo = pos;
      case 'stop':
        videoId = null;
        offered = null;
        playing = false;
    }
    notifyListeners();
  }

  String? _proposed;

  void fromMe(String action, String? video, int pos) {
    switch (action) {
      case 'load':
        _proposed = video;
      case 'accept':
        videoId = offered;
        offered = null;
      case 'play' || 'pause' || 'seek':
        playing = action == 'play' || (action == 'seek' && playing);
        positionMs = pos;
      case 'stop':
        videoId = null;
        offered = null;
        _proposed = null;
        playing = false;
    }
    notifyListeners();
  }

  bool get waitingForThem => _proposed != null && videoId == null;
}
