import '../core.dart';

/// Memory match for 2 to 4: 8 pairs face down. Move: {"a": "flip", "c":
/// 0..15}, two per turn. A pair scores and earns another turn.
class MemoryMatch extends GameEngine {
  static const faces = ['🐯', '🦚', '🐘', '🪔', '🥭', '🏏', '🪁', '☕', '🌶️', '🛺', '🎺', '🌻'];
  late final List<String> cards;
  final List<int?> owner = List.filled(16, null);
  late final Map<int, int> scores = {for (var s = 0; s < seats; s++) s: 0};
  int? firstFlip;

  /// The last two cards turned, shown briefly when they didn't match.
  (int, int)? lastPair;
  int _turn = 0;
  GameResult? _result;

  MemoryMatch(super.seats, super.rng) {
    final pick = rng.sample(faces, 8);
    cards = [...pick, ...pick];
    rng.shuffle(cards);
  }

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  bool faceUp(int c) => owner[c] != null || c == firstFlip;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final c = mvInt(mv, 'c', min: 0, max: 15);
    if (mvAction(mv) != 'flip' || c == null) return 'Pick a card.';
    if (faceUp(c)) return 'That card is already up.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    final c = mv['c'] as int;
    final first = firstFlip;
    if (first == null) {
      firstFlip = c;
      lastPair = null;
      return;
    }
    firstFlip = null;
    lastPair = (first, c);
    if (cards[first] == cards[c]) {
      owner[first] = seat;
      owner[c] = seat;
      scores[seat] = scores[seat]! + 1;
      if (!owner.contains(null)) {
        _result = byScore(scores, (w, d) => d ? 'Pairs are even: a draw.' : 'Most pairs wins.');
      }
    } else {
      _turn = (seat + 1) % seats;
    }
  }
}

/// Hidden fleet, a sea battle on 8 by 8. Each phone places its own ships and
/// sends only a hash of them ({"a": "ready", "h": ...}, sealed). Then players
/// take turns: {"a": "shot", "c": 0..63}, which the other side answers with
/// {"a": "ans", "r": "miss"|"hit"|"sunk"}. When someone has found every ship
/// cell (or shot every square), both reveal their fleets ({"a": "reveal",
/// "ships": [[cells]...], "salt": ...}, sealed) and every phone checks that
/// each answer was honest.
class HiddenFleet extends GameEngine {
  static const lengths = [4, 3, 3, 2];
  static const shipCells = 12;

  final List<String?> commits = [null, null];
  final List<Map<int, String>> shotsAt = [{}, {}];
  final List<List<List<int>>?> revealed = [null, null];
  int _turn = 0;
  int? pendingShot;
  String phase = 'setup';
  GameResult? _result;

  HiddenFleet(super.seats, super.rng);

  int hits(int shooter) => shotsAt[1 - shooter].values.where((r) => r != 'miss').length;

  @override
  int? get turn => phase == 'play' ? _turn : null;

  @override
  Set<int> get sealedSeats {
    if (phase == 'setup') return {for (final s in const [0, 1]) if (commits[s] == null) s};
    if (phase == 'reveal') return {for (final s in const [0, 1]) if (revealed[s] == null) s};
    return const {};
  }

  @override
  GameResult? get result => _result;

  /// Ships are straight, in bounds, the right sizes and don't overlap.
  static bool validFleet(Object? ships) {
    if (ships is! List || ships.length != lengths.length) return false;
    final used = <int>{};
    for (var i = 0; i < ships.length; i++) {
      final s = ships[i];
      if (s is! List || s.length != lengths[i]) return false;
      final cells = <int>[];
      for (final c in s) {
        if (c is! int || c < 0 || c > 63 || !used.add(c)) return false;
        cells.add(c);
      }
      cells.sort();
      final row = cells.every((c) => c ~/ 8 == cells.first ~/ 8) && cells.last - cells.first == cells.length - 1;
      final col = cells.every((c) => c % 8 == cells.first % 8) && cells.last - cells.first == (cells.length - 1) * 8;
      if (!row && !col) return false;
    }
    return true;
  }

  /// A random legal fleet, from the phone's own randomness (not the shared
  /// seed, which the other side knows).
  static List<List<int>> randomFleet(GameRng r) {
    while (true) {
      final used = <int>{};
      final out = <List<int>>[];
      var ok = true;
      for (final len in lengths) {
        var placed = false;
        for (var tries = 0; tries < 100 && !placed; tries++) {
          final across = r.nextInt(2) == 0;
          final row = r.nextInt(across ? 8 : 9 - len), col = r.nextInt(across ? 9 - len : 8);
          final cells = [for (var i = 0; i < len; i++) across ? row * 8 + col + i : (row + i) * 8 + col];
          if (cells.any(used.contains)) continue;
          used.addAll(cells);
          out.add(cells);
          placed = true;
        }
        if (!placed) ok = false;
      }
      if (ok) return out;
    }
  }

  /// The honest answer to a shot at [cell], given the fleet and earlier shots.
  static String answerFor(List<List<int>> ships, Map<int, String> earlier, int cell) {
    for (final s in ships) {
      if (s.contains(cell)) {
        final rest = s.where((c) => c != cell);
        return rest.every(earlier.containsKey) ? 'sunk' : 'hit';
      }
    }
    return 'miss';
  }

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    final a = mvAction(mv);
    if (phase == 'setup') {
      if (a != 'ready' || !isHash(mv['h']) || commits[seat] != null) return 'Place your ships first.';
      return null;
    }
    if (phase == 'reveal') {
      if (a != 'reveal' || revealed[seat] != null || mvStr(mv, 'salt', maxLen: 64) == null) return 'Show your fleet.';
      if (!validFleet(mv['ships'])) return 'That fleet isn\'t valid.';
      return null;
    }
    if (seat != _turn) return "It's not your turn.";
    if (pendingShot == null) {
      final c = mvInt(mv, 'c', min: 0, max: 63);
      if (a != 'shot' || c == null) return 'Pick a square.';
      if (shotsAt[1 - seat].containsKey(c)) return 'You already fired there.';
      return null;
    }
    final r = mvStr(mv, 'r', maxLen: 4);
    if (a != 'ans' || !const ['miss', 'hit', 'sunk'].contains(r)) return 'Answer the shot.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    switch (phase) {
      case 'setup':
        commits[seat] = mv['h'] as String;
        if (commits.every((c) => c != null)) phase = 'play';
      case 'play':
        if (pendingShot == null) {
          pendingShot = mv['c'] as int;
          _turn = 1 - seat;
        } else {
          shotsAt[seat][pendingShot!] = mv['r'] as String;
          pendingShot = null;
          // The answering side shoots next.
          final shooter = 1 - seat;
          if (hits(shooter) >= shipCells || shotsAt[seat].length >= 64) {
            phase = 'reveal';
          }
          _turn = seat;
        }
      case 'reveal':
        final ships = [for (final s in mv['ships'] as List) (s as List).cast<int>()];
        final honest = commitHash(mv['ships'], mv['salt'] as String) == commits[seat] && _answersMatch(seat, ships);
        if (!honest) {
          _result = GameResult(winners: [1 - seat], brokeRules: seat, summary: "Someone's answers didn't match their fleet.");
          return;
        }
        revealed[seat] = ships;
        if (revealed.every((r) => r != null)) {
          final h0 = hits(0), h1 = hits(1);
          _result = h0 == h1
              ? const GameResult(draw: true, summary: 'Even: a draw.')
              : GameResult(winners: [h0 > h1 ? 0 : 1], scores: {0: h0, 1: h1}, summary: 'Found the whole fleet.');
        }
    }
  }

  bool _answersMatch(int seat, List<List<int>> ships) {
    final replay = <int, String>{};
    for (final e in shotsAt[seat].entries) {
      if (answerFor(ships, replay, e.key) != e.value) return false;
      replay[e.key] = e.value;
    }
    return true;
  }
}
