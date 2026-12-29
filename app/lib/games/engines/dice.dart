import '../core.dart';

/// Ludo for 2 to 4. A token's progress is -1 in base, 0..50 round the board
/// from its own start square, 51..55 up its home column, 56 home. Moves:
/// {"a": "roll"}, then {"a": "move", "t": 0..3}. A 6 lets a token out, and
/// rolling a 6, taking a token or getting one home earns another roll. Three
/// 6s in a row lose the turn. The dice come from the game's shared seed, so
/// no phone can pick its own rolls.
class Ludo extends GameEngine {
  static const home = 56;
  static const safe = {0, 8, 13, 21, 26, 34, 39, 47};
  late final List<List<int>> tokens = List.generate(seats, (_) => [-1, -1, -1, -1]);
  int _turn = 0;
  int? die;
  int sixes = 0;
  GameResult? _result;

  /// What happened on the last move, for the screen.
  String lastEvent = '';

  Ludo(super.seats, super.rng);

  /// Seats sit opposite each other in a two-player game.
  int color(int seat) => seats == 2 ? seat * 2 : seat;
  int startSquare(int seat) => color(seat) * 13;

  /// Where a token is on the shared 52-square track, or null off it.
  int? square(int seat, int progress) => progress >= 0 && progress <= 50 ? (startSquare(seat) + progress) % 52 : null;

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  bool canMove(int seat, int t, int d) {
    final p = tokens[seat][t];
    if (p == home) return false;
    if (p == -1) return d == 6;
    return p + d <= home;
  }

  List<int> movable(int seat, int d) => [for (var t = 0; t < 4; t++) if (canMove(seat, t, d)) t];

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    switch (mvAction(mv)) {
      case 'roll':
        return die == null ? null : 'Move a token first.';
      case 'move':
        final t = mvInt(mv, 't', min: 0, max: 3);
        if (die == null) return 'Roll first.';
        if (t == null || !canMove(seat, t, die!)) return "That token can't move.";
        return null;
    }
    return 'Roll or move.';
  }

  void _next(int seat) {
    die = null;
    sixes = 0;
    _turn = (seat + 1) % seats;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    if (mv['a'] == 'roll') {
      final d = rng.nextInt(6) + 1;
      die = d;
      if (d == 6) sixes++;
      if (sixes >= 3) {
        lastEvent = 'Three 6s in a row: turn lost.';
        _next(seat);
        return;
      }
      if (movable(seat, d).isEmpty) {
        lastEvent = 'Rolled $d: no move.';
        _next(seat);
      } else {
        lastEvent = 'Rolled $d.';
      }
      return;
    }
    final t = mv['t'] as int;
    final d = die!;
    final from = tokens[seat][t];
    final to = from == -1 ? 0 : from + d;
    tokens[seat][t] = to;
    var again = d == 6;
    final sq = square(seat, to);
    if (sq != null && !safe.contains(sq)) {
      for (var o = 0; o < seats; o++) {
        if (o == seat) continue;
        for (var i = 0; i < 4; i++) {
          if (square(o, tokens[o][i]) == sq) {
            tokens[o][i] = -1;
            again = true;
            lastEvent = 'Sent a token back to base!';
          }
        }
      }
    }
    if (to == home) {
      again = true;
      lastEvent = 'A token got home.';
      if (tokens[seat].every((p) => p == home)) {
        _result = GameResult(winners: [seat], summary: 'All four tokens home.');
        return;
      }
    }
    die = null;
    if (!again) _next(seat);
  }
}

/// Snakes and ladders for 2 to 4, on Tapri's own board. Move: {"a": "roll"}.
/// Overshooting 100 means staying put; a 6 rolls again.
class SnakesAndLadders extends GameEngine {
  static const jumps = {
    // ladders
    4: 25, 13: 46, 33: 49, 42: 63, 50: 69, 62: 81, 74: 92,
    // snakes
    27: 5, 40: 3, 43: 18, 54: 31, 66: 45, 76: 58, 89: 53, 99: 41,
  };
  late final List<int> pos = List.filled(seats, 0);
  int _turn = 0;
  int? lastDie;
  String lastEvent = '';
  GameResult? _result;

  SnakesAndLadders(super.seats, super.rng);

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    return mvAction(mv) == 'roll' ? null : 'Roll the dice.';
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    final d = rng.nextInt(6) + 1;
    lastDie = d;
    var p = pos[seat] + d;
    if (p > 100) {
      lastEvent = 'Rolled $d: too far, so you stay.';
      p = pos[seat];
    } else {
      final j = jumps[p];
      lastEvent = j == null ? 'Rolled $d.' : (j > p ? 'Rolled $d and climbed a ladder!' : 'Rolled $d and slid down a snake.');
      p = j ?? p;
    }
    pos[seat] = p;
    if (p == 100) {
      _result = GameResult(winners: [seat], summary: 'Reached 100 first.');
      return;
    }
    if (d != 6) _turn = (seat + 1) % seats;
  }
}
