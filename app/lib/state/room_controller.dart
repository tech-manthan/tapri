import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/content_filter.dart';
import '../core/flags.dart';
import '../core/models.dart';
import '../games/hub.dart';
import '../services/room_transport.dart';
import '../services/tapri_api.dart';

/// A message in a room: who sent it is kept with it, only in memory.
class RoomLine {
  final String from;
  final ChatMessage m;
  const RoomLine(this.from, this.m);
}

/// One room of up to 10 people: text for everyone, voice for speakers in
/// voice and creator rooms, tips in creator rooms, and group games.
class RoomController extends ChangeNotifier {
  static const keepLines = 200;
  static const reportWindow = 20;

  /// Each person can send at most this many messages in 10 seconds; the rest
  /// are dropped on everyone else's phone.
  static const perPersonPer10s = 8;

  final RoomJoin room;
  final RoomTransport transport;
  final TapriApi api;
  final ContentFilter filter;
  final String myId;
  late final GameHub games;

  final List<RoomLine> lines = [];
  List<RoomMember> members = const [];
  bool gone = false;
  bool micOn = false;
  String? notice;

  /// Set when the host makes us a speaker; the mic needs a new token then,
  /// which LiveKit sends itself when the server changes our permissions.
  late bool canSpeak = room.canSpeak;

  final _rand = Random.secure();
  final _recent = <String, List<DateTime>>{};
  StreamSubscription<RoomEvent>? _sub;
  Timer? _heartbeat;

  RoomController({required this.room, required this.transport, required this.api, required this.filter, required this.myId, required FeatureFlags flags}) {
    games = GameHub(
      me: myId,
      people: const [],
      send: (p, {to}) => transport.sendGame(p, to: to),
      flags: flags,
      displayText: (t) {
        final v = filter.check(t);
        return v == FilterResult.ok ? t : ContentFilter.hiddenNote(v);
      },
      refuseText: (t) {
        final v = filter.check(t);
        return v == FilterResult.ok ? null : ContentFilter.explain(v);
      },
    );
    games.onLine = (line) {
      _note('game', line);
    };
    games.onTyped = (from, text) {
      _addLine(from, ChatMessage(id: _id(), mine: from == myId, text: text, at: DateTime.now(), kind: 'gametext'));
    };
    games.addListener(notifyListeners);
  }

  bool get isHost => room.isHost;
  bool get hasVoice => room.kind != 'group';
  bool get tips => room.kind == 'creator';

  String nameOf(String id) => id == myId ? 'You' : members.firstWhere((m) => m.id == id, orElse: () => RoomMember(id: id, nickname: 'Someone')).nickname;

  Future<void> start() async {
    _sub = transport.events.listen(_on);
    await transport.connect(room.livekitUrl, room.token);
    await refreshMembers();
    // The server counts us as gone after a minute without this.
    _heartbeat = Timer.periodic(const Duration(seconds: 15), (_) => refreshMembers());
  }

  Future<void> refreshMembers() async {
    if (gone) return;
    try {
      members = await api.roomMembers(room.id);
      final me = members.where((m) => m.id == myId).firstOrNull;
      if (me == null) {
        _leftRoom("You're no longer in this room.");
        return;
      }
      canSpeak = hasVoice && me.speaker;
      if (!canSpeak && micOn) await setMic(false);
      games
        ..people = [for (final m in members) if (m.id != myId) m.id]
        ..names = {for (final m in members) m.id: m.nickname};
      notifyListeners();
    } on ApiException catch (e) {
      if (e.status == 404) _leftRoom(e.message);
    } catch (_) {}
  }

  void _leftRoom(String why) {
    if (gone) return;
    gone = true;
    notice = why;
    games.endAll();
    _heartbeat?.cancel();
    notifyListeners();
  }

  String _id() => '${DateTime.now().microsecondsSinceEpoch}${_rand.nextInt(1000)}';

  void _note(String kind, String text) => _addLine('', ChatMessage(id: _id(), mine: false, text: text, at: DateTime.now(), kind: kind));

  void _addLine(String from, ChatMessage m) {
    lines.add(RoomLine(from, m));
    if (lines.length > keepLines) lines.removeRange(0, lines.length - keepLines);
    notifyListeners();
  }

  bool _tooFast(String from) {
    final now = DateTime.now();
    final list = _recent.putIfAbsent(from, () => [])..removeWhere((t) => now.difference(t).inSeconds >= 10);
    if (list.length >= perPersonPer10s) return true;
    list.add(now);
    return false;
  }

  /// Packets from someone not (yet) on the server's member list wait for the
  /// next refresh; if they still aren't a member then, they're dropped. The
  /// server also takes such people out of the LiveKit room.
  final _waiting = <RoomEvent>[];
  bool _refreshing = false;

  bool _isMember(String id) => members.any((m) => m.id == id);

  Future<void> _hold(RoomEvent e) async {
    if (_waiting.length < 20) _waiting.add(e);
    if (_refreshing) return;
    _refreshing = true;
    await refreshMembers();
    _refreshing = false;
    final held = List.of(_waiting);
    _waiting.clear();
    for (final h in held) {
      final from = switch (h) {
        RoomText(:final from) => from,
        RoomGame(:final from) => from,
        _ => '',
      };
      if (_isMember(from)) _on(h);
    }
  }

  void _on(RoomEvent e) {
    if (gone) return;
    final from = switch (e) {
      RoomText(:final from) => from,
      RoomGame(:final from) => from,
      _ => null,
    };
    if (from != null && from != myId && !_isMember(from)) {
      unawaited(_hold(e));
      return;
    }
    switch (e) {
      case RoomText(:final from, :final id, :final text):
        if (from == myId || _tooFast(from)) return;
        final v = filter.check(text);
        _addLine(from, ChatMessage(id: id, mine: false, text: text, at: DateTime.now(), hiddenNote: v == FilterResult.ok ? null : ContentFilter.hiddenNote(v)));
      case RoomGame(:final from, :final packet):
        games.handle(from, packet);
      case RoomNotice(:final data):
        if (data['t'] == 'tip') {
          final who = data['from'];
          final coins = data['coins'];
          if (who is String && coins is int && who.length <= 40) _note('gift', '🪙 $who tipped the host $coins coins');
        }
      case RoomPeople():
        unawaited(refreshMembers());
      case RoomGone():
        _leftRoom('You left the room.');
    }
  }

  Future<String?> send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || gone) return null;
    if (text.length > 500) return 'Keep it under 500 characters.';
    final v = filter.check(text);
    if (v != FilterResult.ok) return ContentFilter.explain(v);
    final id = _id();
    final at = DateTime.now();
    _addLine(myId, ChatMessage(id: id, mine: true, text: text, at: at));
    try {
      await transport.sendText(id, text, at);
    } catch (_) {
      notice = "That message didn't send. Check your internet.";
      notifyListeners();
    }
    return null;
  }

  Future<void> setMic(bool on) async {
    if (on && !canSpeak) return;
    await transport.setMicrophone(on);
    micOn = on;
    notifyListeners();
  }

  /// What a report on [userId] carries: their last 20 lines in this room,
  /// and ours in between. Nobody else's messages go to moderators.
  List<ChatMessage> forReport(String userId) {
    final picked = [for (final l in lines) if (!l.m.isNote && (l.from == userId || l.from == myId)) l.m];
    return picked.length <= reportWindow ? picked : picked.sublist(picked.length - reportWindow);
  }

  Future<void> report(String userId, String reason) async {
    await api.report(roomId: room.id, userId: userId, reason: reason, lastMessages: forReport(userId));
    await api.leaveRoom(room.id).catchError((_) {});
    _leftRoom('Thanks. We got your report, blocked them and took you out of the room.');
  }

  Future<void> leave() async {
    if (!gone) {
      try {
        await api.leaveRoom(room.id);
      } catch (_) {}
    }
    _leftRoom('You left the room.');
    await transport.close().catchError((_) {});
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _heartbeat?.cancel();
    _sub?.cancel();
    games.removeListener(notifyListeners);
    games.endAll();
    lines.clear();
    transport.close().catchError((_) {});
    super.dispose();
  }
}
