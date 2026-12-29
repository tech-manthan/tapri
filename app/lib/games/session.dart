import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import 'core.dart';

/// Sends one game packet to everyone in the chat, or only to [to].
typedef GameSend = Future<void> Function(Map<String, dynamic> packet, {List<String>? to});

/// What a game needs from the catalog to start.
abstract class GameKind {
  String get key;
  String get name;
  int get minPlayers;
  int get maxPlayers;

  /// Finished games of this kind can earn coins, so the server replays them.
  bool get rated;
  GameEngine create(int seats, GameRng rng);
}

enum SessionPhase { invited, waiting, seeding, playing, over }

/// One game between the people in a chat, played over the chat's data
/// channel. Nothing about it goes to our server except, for coin games, the
/// list of moves at the end so the server can replay it with its own copy of
/// the rules.
///
/// The protocol:
/// 1. The host sends `inv` with a hash of a random seed. Each guest answers
///    `acc` with a hash of its own seed (or `dec`).
/// 2. The host sends `go` with the final seats. Everyone reveals their seed;
///    the game's random numbers come from all of them together, so no single
///    phone can choose the dice.
/// 3. Moves are `mv` packets numbered in order. Every phone checks every move
///    with the same rules and stops the game if one isn't allowed.
/// 4. Sealed rounds (where everyone moves at once) send a hash first (`sc`)
///    and the move itself (`sr`) only once everyone has committed.
class GameSession extends ChangeNotifier {
  static const maxBuffered = 64;
  static const awayAfter = Duration(seconds: 90);

  final String gid;
  final GameKind kind;
  final String me;
  final GameSend _send;

  /// Everyone invited, host first. Becomes the seats once the game starts.
  List<String> seats;
  final Set<String> accepted = {};
  SessionPhase phase;
  GameEngine? engine;
  final List<LoggedMove> log = [];

  /// Why the game ended early: someone left, or broke the rules.
  String? endNote;

  /// Ended because someone quit (no coins for that).
  bool forfeit = false;

  /// Who sent the move that broke the rules, if anyone.
  int? cheater;

  final String _mySeed = randomHex(16);
  final Map<String, String> _seedCommits = {};
  final Map<String, String> _seeds = {};

  int _round = 0;
  Map<String, dynamic>? _myPending;
  String? _mySalt;
  final Map<int, String> _commits = {};
  final Map<int, Map<String, dynamic>> _reveals = {};
  final Map<int, (int, Map<String, dynamic>)> _buffer = {};
  final List<(String, Map<String, dynamic>)> _early = [];
  final List<(String, Map<String, dynamic>)> _nextRound = [];

  DateTime lastActivity = DateTime.now();

  /// Display names by identity, for the game screen.
  Map<String, String> names = {};

  /// This phone's own secrets for the game (a hidden fleet, the word being
  /// drawn, the lie). Never sent; only hashes of them are.
  final Map<String, Object?> private = {};

  /// Shows text another player typed, after the chat's content filter. The
  /// chat sets this; text that fails the filter comes back as a note.
  String Function(String text) displayText = (t) => t;

  /// Why typed text can't be sent (a phone number, a link, abuse), or null.
  /// The chat sets this to its content filter.
  String? Function(String text) refuseText = (_) => null;

  /// Typed text the game shows, for the chat to keep in its report window.
  void Function(int seat, String text)? onTyped;

  /// A label for [seat]: "You" for us, otherwise their name.
  String nameOf(int seat) {
    if (seat < 0 || seat >= seats.length) return 'Someone';
    final id = seats[seat];
    return id == me ? 'You' : (names[id] ?? 'Them');
  }

  /// Called once the game starts and once it ends, for coin games.
  void Function(GameSession s)? onStart;
  void Function(GameSession s)? onEnd;

  /// Packets a game uses for things that aren't moves (drawing strokes,
  /// guesses to the drawer). Already checked to come from a seat.
  void Function(int seat, Map<String, dynamic> data)? onExtra;

  final Map<String, List<DateTime>> _recent = {};

  GameSession._(this.gid, this.kind, this.me, this.seats, this._send, this.phase);

  /// Start a game with [others] (in seat order after us).
  factory GameSession.host({required String gid, required GameKind kind, required String me, required List<String> others, required GameSend send}) {
    final s = GameSession._(gid, kind, me, [me, ...others], send, SessionPhase.waiting);
    s._seedCommits[me] = s._commitSeed();
    s.accepted.add(me);
    s._send({'t': 'inv', 'gid': gid, 'key': kind.key, 'seats': s.seats, 'c': s._seedCommits[me]});
    return s;
  }

  /// An invitation arrived. Returns null when it isn't well formed.
  static GameSession? fromInvite({
    required String from,
    required Map<String, dynamic> p,
    required GameKind kind,
    required String me,
    required GameSend send,
  }) {
    final gid = p['gid'];
    final seats = p['seats'];
    final c = p['c'];
    if (gid is! String || !_gidOk(gid) || seats is! List || !isHash(c)) return null;
    final ids = seats.whereType<String>().toList();
    if (ids.length != seats.length || ids.isEmpty || ids.first != from || !ids.contains(me)) return null;
    if (ids.toSet().length != ids.length || ids.length < kind.minPlayers || ids.length > kind.maxPlayers) return null;
    final s = GameSession._(gid, kind, me, ids, send, SessionPhase.invited);
    s._seedCommits[from] = c as String;
    s.accepted.add(from);
    return s;
  }

  static final _gidRe = RegExp(r'^[0-9a-f]{16,32}$');
  static bool _gidOk(String g) => _gidRe.hasMatch(g);

  String _commitSeed() => sha256.convert(utf8.encode(_mySeed)).toString();

  int get mySeat => seats.indexOf(me);
  bool get isHost => seats.isNotEmpty && seats.first == me;
  bool get active => phase != SessionPhase.over;

  /// Whose turn it is, as an identity, or null.
  String? get turnOf {
    final t = engine?.turn;
    return t == null || t < 0 || t >= seats.length ? null : seats[t];
  }

  bool get myTurn => engine?.turn == mySeat;

  /// Waiting on our own sealed move this round.
  bool get needMySealed => (engine?.sealedSeats.contains(mySeat) ?? false) && _myPending == null;

  /// Seats that still have to send their sealed move.
  Set<int> get sealedWaiting {
    final e = engine;
    if (e == null) return const {};
    return e.sealedSeats.where((s) => !_commits.containsKey(s)).toSet();
  }

  /// Nobody has moved for a while and it isn't on us.
  bool get othersAway => phase == SessionPhase.playing && !myTurn && !needMySealed && DateTime.now().difference(lastActivity) > awayAfter;

  // --- Our actions ---------------------------------------------------------

  Future<void> accept() async {
    if (phase != SessionPhase.invited) return;
    phase = SessionPhase.waiting;
    _seedCommits[me] = _commitSeed();
    accepted.add(me);
    notifyListeners();
    await _send({'t': 'acc', 'gid': gid, 'c': _seedCommits[me]});
  }

  Future<void> decline() async {
    if (phase != SessionPhase.invited) return;
    _finish(note: 'You said no to the game.');
    await _send({'t': 'dec', 'gid': gid});
  }

  /// Host only: start with whoever has accepted so far.
  Future<void> startNow() async {
    if (!isHost || phase != SessionPhase.waiting) return;
    final ready = seats.where(accepted.contains).toList();
    if (ready.length < kind.minPlayers) return;
    seats = ready;
    await _send({'t': 'go', 'gid': gid, 'seats': seats});
    await _beginSeeding();
  }

  /// Plays a move. Returns why it isn't allowed, or null.
  Future<String?> play(Map<String, dynamic> mv) async {
    final e = engine;
    if (e == null || phase != SessionPhase.playing) return 'The game hasn\'t started.';
    if (e.sealedSeats.contains(mySeat)) {
      if (_myPending != null) return 'Already sent.';
      final why = e.check(mySeat, mv);
      if (why != null) return why;
      _myPending = mv;
      _mySalt = randomHex(16);
      _commits[mySeat] = commitHash(mv, _mySalt!);
      // Start sending before anything reacts to the change, so packets leave
      // in the order things happened.
      final sent = _send({'t': 'sc', 'gid': gid, 'r': _round, 'h': _commits[mySeat]});
      notifyListeners();
      await sent;
      await _maybeReveal();
      return null;
    }
    final why = e.check(mySeat, mv);
    if (why != null) return why;
    final sent = _send({'t': 'mv', 'gid': gid, 'n': log.length, 'mv': mv});
    _applyMove(mySeat, mv);
    await sent;
    return null;
  }

  /// Something that isn't a move, for the other phones' game screens.
  Future<void> sendExtra(Map<String, dynamic> data, {List<int>? toSeats}) async {
    if (phase != SessionPhase.playing) return;
    final to = toSeats?.where((s) => s >= 0 && s < seats.length).map((s) => seats[s]).toList();
    await _send({'t': 'x', 'gid': gid, 'd': data}, to: to);
  }

  Future<void> quit() async {
    if (!active) return;
    _finish(note: 'You left the game.', forfeited: true, winnersIfTwo: [for (var i = 0; i < seats.length; i++) if (i != mySeat) i]);
    await _send({'t': 'quit', 'gid': gid});
  }

  /// The chat ended under the game.
  void abandon() {
    if (!active) return;
    _finish(note: 'The chat ended, so the game did too.', forfeited: true);
  }

  // --- Packets from others -------------------------------------------------

  /// Handles a packet for this game from [from]. Anything malformed, out of
  /// turn or from someone not in the game is dropped.
  void handle(String from, Map<String, dynamic> p) {
    if (p['gid'] != gid || !seats.contains(from) || from == me) return;
    if (p['t'] == 'x') {
      // Drawing strokes and the like: extra ones are simply dropped.
      if (!_allow('x:$from', 150)) return;
    } else if (!_allow(from, 200)) {
      // Dropping a move would leave the phones out of step for good, so a
      // phone that floods the game ends it instead.
      _cheated(seats.indexOf(from));
      return;
    }
    _dispatch(from, p);
  }

  void _dispatch(String from, Map<String, dynamic> p) {
    lastActivity = DateTime.now();
    switch (p['t']) {
      case 'acc':
        // Everyone keeps every seed hash, so each phone can check each seed.
        if (phase != SessionPhase.waiting && phase != SessionPhase.invited) return;
        final c = p['c'];
        if (!isHash(c) || _seedCommits.containsKey(from)) return;
        _seedCommits[from] = c as String;
        accepted.add(from);
        notifyListeners();
        // Two-player games start as soon as the other person says yes.
        if (isHost && phase == SessionPhase.waiting && (kind.maxPlayers == 2 || accepted.length == seats.length)) startNow();
      case 'dec':
        if (isHost && phase == SessionPhase.waiting) {
          seats = [for (final s in seats) if (s != from) s];
          if (seats.length < kind.minPlayers) _finish(note: 'They said no to the game.');
          notifyListeners();
        }
      case 'go':
        if (from != seats.first || phase == SessionPhase.over || phase == SessionPhase.seeding || phase == SessionPhase.playing) return;
        final list = p['seats'];
        if (list is! List) return;
        final ids = list.whereType<String>().toList();
        if (ids.length != list.length || ids.isEmpty || ids.first != from || ids.toSet().length != ids.length) return;
        if (!ids.every(seats.contains) || ids.length < kind.minPlayers) return;
        if (!ids.contains(me)) {
          _finish(note: 'The game started without you.');
          return;
        }
        if (phase == SessionPhase.invited) {
          _finish(note: 'The game started without you.');
          return;
        }
        seats = ids;
        _beginSeeding();
      case 'seed':
        // A seed can arrive before the host's "go" reaches us.
        if (phase != SessionPhase.seeding && phase != SessionPhase.waiting) return;
        final s = p['s'];
        if (s is! String || s.length != 32 || _seeds.containsKey(from)) return;
        if (sha256.convert(utf8.encode(s)).toString() != _seedCommits[from]) {
          _cheated(seats.indexOf(from));
          return;
        }
        _seeds[from] = s;
        _maybeStart();
      case 'mv' || 'sc' || 'sr' when phase == SessionPhase.seeding || phase == SessionPhase.waiting:
        // A faster phone can start, and move, before our seeds line up.
        if (_early.length < maxBuffered) _early.add((from, p));
      case 'mv':
        _onMove(from, p);
      case 'sc':
        _onSealedCommit(from, p);
      case 'sr':
        _onSealedReveal(from, p);
      case 'x':
        final d = p['d'];
        if (phase == SessionPhase.playing && d is Map) onExtra?.call(seats.indexOf(from), d.cast<String, dynamic>());
      case 'quit':
        if (!active) return;
        final seat = seats.indexOf(from);
        if (seats.length == 2 || phase != SessionPhase.playing) {
          _finish(note: 'They left the game.', forfeited: true, winnersIfTwo: [for (var i = 0; i < seats.length; i++) if (i != seat) i]);
        } else {
          // In a group game someone leaving ends it for everyone; there's no
          // fair way to carry on without their moves.
          _finish(note: 'Someone left, so the game ended.', forfeited: true);
        }
    }
  }

  bool _allow(String from, int perTenSeconds) {
    final now = DateTime.now();
    final list = _recent.putIfAbsent(from, () => []);
    list.removeWhere((t) => now.difference(t).inSeconds >= 10);
    if (list.length >= perTenSeconds) return false;
    list.add(now);
    return true;
  }

  Future<void> _beginSeeding() async {
    if (phase == SessionPhase.seeding || phase == SessionPhase.playing) return;
    phase = SessionPhase.seeding;
    _seeds[me] = _mySeed;
    notifyListeners();
    await _send({'t': 'seed', 'gid': gid, 's': _mySeed});
    _maybeStart();
  }

  void _maybeStart() {
    if (phase != SessionPhase.seeding || !seats.every(_seeds.containsKey)) return;
    final combined = sha256.convert(utf8.encode([gid, for (final s in seats) _seeds[s]].join('|'))).bytes;
    engine = kind.create(seats.length, GameRng.fromSeed(combined));
    phase = SessionPhase.playing;
    lastActivity = DateTime.now();
    onStart?.call(this);
    notifyListeners();
    final early = List.of(_early);
    _early.clear();
    for (final (from, p) in early) {
      _dispatch(from, p);
    }
  }

  void _onMove(String from, Map<String, dynamic> p) {
    final n = p['n'];
    final mv = p['mv'];
    if (n is! int || mv is! Map) return;
    final seat = seats.indexOf(from);
    final move = mv.cast<String, dynamic>();
    if (phase != SessionPhase.playing) return;
    if (n < log.length) return; // already have it
    if (n > log.length) {
      if (n - log.length < maxBuffered && _buffer.length < maxBuffered) _buffer[n] = (seat, move);
      return;
    }
    _takePublic(seat, move);
    _drainBuffer();
    if (engine?.sealedSeats.isNotEmpty ?? false) _replayHeld();
  }

  void _drainBuffer() {
    while (active && _buffer.containsKey(log.length)) {
      final (seat, mv) = _buffer.remove(log.length)!;
      _takePublic(seat, mv);
    }
  }

  void _takePublic(int seat, Map<String, dynamic> mv) {
    final e = engine;
    if (e == null || !active) return;
    if (e.sealedSeats.isNotEmpty || e.check(seat, mv) != null) {
      _cheated(seat);
      return;
    }
    _applyMove(seat, mv);
  }

  void _applyMove(int seat, Map<String, dynamic> mv) {
    final e = engine!;
    e.apply(seat, mv);
    log.add(LoggedMove(seat, mv));
    lastActivity = DateTime.now();
    if (e.over) {
      phase = SessionPhase.over;
      onEnd?.call(this);
    }
    notifyListeners();
  }

  void _onSealedCommit(String from, Map<String, dynamic> p) {
    final e = engine;
    final seat = seats.indexOf(from);
    if (e == null || phase != SessionPhase.playing || !isHash(p['h'])) return;
    if (_laterRound(from, p) || _notYetSealed(from, p)) return;
    if (p['r'] != _round || !e.sealedSeats.contains(seat) || _commits.containsKey(seat)) return;
    _commits[seat] = p['h'] as String;
    notifyListeners();
    _maybeReveal();
  }

  Future<void> _maybeReveal() async {
    final e = engine;
    if (e == null || _myPending == null || !e.sealedSeats.every(_commits.containsKey)) return;
    if (_reveals.containsKey(mySeat)) return;
    _reveals[mySeat] = _myPending!;
    final sent = _send({'t': 'sr', 'gid': gid, 'r': _round, 'mv': _myPending, 'salt': _mySalt});
    _maybeResolveRound();
    await sent;
  }

  void _onSealedReveal(String from, Map<String, dynamic> p) {
    final e = engine;
    final seat = seats.indexOf(from);
    final mv = p['mv'];
    final salt = p['salt'];
    if (e == null || phase != SessionPhase.playing || mv is! Map || salt is! String) return;
    if (_laterRound(from, p) || _notYetSealed(from, p)) return;
    if (p['r'] != _round || !e.sealedSeats.contains(seat) || _reveals.containsKey(seat) || !_commits.containsKey(seat)) return;
    final move = mv.cast<String, dynamic>();
    if (commitHash(move, salt) != _commits[seat] || e.check(seat, move) != null) {
      _cheated(seat);
      return;
    }
    _reveals[seat] = move;
    _maybeResolveRound();
  }

  /// A phone that finished this round before us may already be on the next.
  bool _laterRound(String from, Map<String, dynamic> p) {
    final r = p['r'];
    if (r is int && r > _round) {
      if (r <= _round + 2 && _nextRound.length < maxBuffered) _nextRound.add((from, p));
      return true;
    }
    return false;
  }

  /// A sealed packet for this round that beat the move which starts the
  /// round: hold it until that move arrives.
  bool _notYetSealed(String from, Map<String, dynamic> p) {
    final e = engine!;
    if (p['r'] == _round && e.sealedSeats.isEmpty && !e.over) {
      if (_nextRound.length < maxBuffered) _nextRound.add((from, p));
      return true;
    }
    return false;
  }

  void _replayHeld() {
    if (_nextRound.isEmpty) return;
    final later = List.of(_nextRound);
    _nextRound.clear();
    for (final (from, p) in later) {
      _dispatch(from, p);
    }
  }

  void _maybeResolveRound() {
    final e = engine;
    if (e == null || !active) return;
    final need = e.sealedSeats.toList()..sort();
    if (need.isEmpty || !need.every(_reveals.containsKey)) return;
    final moves = {for (final s in need) s: _reveals[s]!};
    _commits.clear();
    _reveals.clear();
    _myPending = null;
    _mySalt = null;
    _round++;
    for (final s in need) {
      if (e.check(s, moves[s]!) != null) {
        _cheated(s);
        return;
      }
      _applyMove(s, moves[s]!);
      if (!active) return;
    }
    _drainBuffer();
    _replayHeld();
  }

  void _cheated(int seat) {
    if (!active) return;
    cheater = seat;
    _finish(
      note: seat == mySeat ? 'That move broke the rules, so the game stopped.' : "They sent a move the rules don't allow, so the game stopped.",
      forfeited: true,
    );
  }

  /// Ends the game early. [winnersIfTwo] are named winners of a forfeit.
  GameResult? forfeitResult;

  void _finish({required String note, bool forfeited = false, List<int>? winnersIfTwo}) {
    if (phase == SessionPhase.over) return;
    endNote = note;
    forfeit = forfeited;
    if (winnersIfTwo != null && phase == SessionPhase.playing && seats.length == 2) {
      forfeitResult = GameResult(winners: winnersIfTwo, summary: note);
    }
    final wasPlaying = engine != null;
    phase = SessionPhase.over;
    if (wasPlaying) onEnd?.call(this);
    notifyListeners();
  }

  /// The final result: the rules' result, or the forfeit.
  GameResult? get result => engine?.result ?? forfeitResult;

  /// A plain line for the chat about how it ended.
  String get endLine {
    final r = engine?.result;
    if (r != null && !forfeit) return r.summary;
    return endNote ?? '';
  }

  /// For coin games: the moves the server replays.
  List<Map<String, dynamic>> get movesForServer => [for (final m in log) m.toJson()];

  /// Redraw the game screen after a game's own extras changed something.
  void refresh() => notifyListeners();

  /// Use with care: only for tests that need a game in a set state.
  @visibleForTesting
  void debugStart(GameEngine e) {
    engine = e;
    phase = SessionPhase.playing;
    notifyListeners();
  }
}

/// A unique id for a new game.
String newGameId() => randomHex(12);
