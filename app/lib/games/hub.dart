import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/flags.dart';
import 'catalog.dart';
import 'session.dart';

/// The games in one chat: starts them, routes packets to them, and turns
/// invitations it can't accept into a polite "no".
class GameHub extends ChangeNotifier {
  static const maxInvitesPerMinute = 5;

  final String me;

  /// Everyone else in the chat, by identity.
  List<String> people;
  final GameSend send;
  FeatureFlags flags;

  /// Names for the game screens, by identity.
  Map<String, String> names;
  String Function(String text) displayText;
  String? Function(String text) refuseText;

  /// A line for the chat ("They invited you to Chess").
  void Function(String line)? onLine;

  /// Text someone typed in a game, for the chat's report window.
  void Function(String from, String text)? onTyped;

  /// Coin games: told when one starts and ends.
  void Function(GameSession s)? onRatedStart;
  void Function(GameSession s)? onRatedEnd;

  final Map<String, GameSession> sessions = {};
  GameSession? current;
  final Map<String, int> _seenLog = {};
  final List<DateTime> _invites = [];

  GameHub({
    required this.me,
    required this.people,
    required this.send,
    required this.flags,
    this.names = const {},
    String Function(String text)? displayText,
    String? Function(String text)? refuseText,
  })  : displayText = displayText ?? ((t) => t),
        refuseText = refuseText ?? ((_) => null);

  bool get busy => current?.active ?? false;

  List<GameSpec> available() => availableGames(flags, people: people.length + 1);

  GameSession _wire(GameSession s, GameSpec spec) {
    s
      ..names = names
      ..displayText = displayText
      ..refuseText = refuseText
      ..onExtra = spec.extra == null ? null : (seat, d) => spec.extra!(s, seat, d);
    if (spec.rated) {
      s.onStart = (x) => onRatedStart?.call(x);
      s.onEnd = (x) => onRatedEnd?.call(x);
    }
    s.addListener(() => _changed(s, spec));
    sessions[s.gid] = s;
    current = s;
    notifyListeners();
    return s;
  }

  void _changed(GameSession s, GameSpec spec) {
    // Pass typed text up to the chat once per move.
    final seen = _seenLog[s.gid] ?? 0;
    for (var i = seen; i < s.log.length; i++) {
      final m = s.log[i];
      for (final k in const ['w', 'q', 'g', 's']) {
        final v = m.mv[k];
        for (final text in v is List ? v.whereType<String>() : [if (v is String) v]) {
          if (text.trim().isNotEmpty) onTyped?.call(s.seats[m.seat], text);
        }
      }
    }
    _seenLog[s.gid] = s.log.length;
    if (s.phase == SessionPhase.over && _seenLog['${s.gid}:end'] == null) {
      _seenLog['${s.gid}:end'] = 1;
      final line = s.engine == null ? s.endLine : '${spec.name}: ${_resultLine(s)}';
      if (line.isNotEmpty) onLine?.call(line);
    }
    // Our own automatic moves run after the change, not inside it.
    if (s.active && spec.autoplay != null) {
      scheduleMicrotask(() {
        if (s.active) spec.autoplay!(s);
      });
    }
    notifyListeners();
  }

  String _resultLine(GameSession s) {
    final r = s.result;
    if (s.forfeit || r == null) return s.endLine;
    if (r.draw) return 'a draw.';
    if (r.winners.isEmpty) return r.summary;
    final who = r.winners.map(s.nameOf).join(' and ');
    return who == 'You' ? 'you won!' : '$who won.';
  }

  /// Invite everyone else to [spec]. Null while another game is on.
  GameSession? start(GameSpec spec) {
    if (busy || !available().contains(spec)) return null;
    final s = GameSession.host(gid: newGameId(), kind: spec, me: me, others: List.of(people), send: send);
    onLine?.call('You started ${spec.name}.');
    return _wire(s, spec);
  }

  /// A game packet from [from].
  void handle(String from, Map<String, dynamic> p) {
    if (!people.contains(from)) return;
    final gid = p['gid'];
    if (gid is! String) return;
    if (p['t'] == 'inv') {
      _invite(from, p, gid);
      return;
    }
    sessions[gid]?.handle(from, p);
  }

  void _invite(String from, Map<String, dynamic> p, String gid) {
    final now = DateTime.now();
    _invites.removeWhere((t) => now.difference(t).inSeconds >= 60);
    if (_invites.length >= maxInvitesPerMinute || sessions.containsKey(gid)) return;
    _invites.add(now);
    final key = p['key'];
    final spec = key is String ? gameByKey(key) : null;
    // A game we don't have, haven't switched on, or one already running.
    if (spec == null || busy || !flags.usable(gamesFlag) || !flags.usable(spec.flag)) {
      send({'t': 'dec', 'gid': gid}, to: [from]);
      return;
    }
    final s = GameSession.fromInvite(from: from, p: p, kind: spec, me: me, send: send);
    if (s == null) return;
    onLine?.call('${names[from] ?? 'They'} invited you to ${spec.name}.');
    _wire(s, spec);
  }

  GameSpec? specOf(GameSession s) => gameByKey(s.kind.key);

  /// The chat ended: every game ends with it.
  void endAll() {
    for (final s in sessions.values) {
      s.abandon();
    }
  }

  /// Hide a finished game.
  void dismiss() {
    if (current?.active ?? false) return;
    current = null;
    notifyListeners();
  }
}
