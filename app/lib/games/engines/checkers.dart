import '../core.dart';

/// A checkers piece: whose it is and whether it's a king.
class Piece {
  final int seat;
  final bool king;
  const Piece(this.seat, {this.king = false});
}

/// Checkers (English draughts) on 8 by 8. Squares are row * 8 + col with
/// row 0 at the top; pieces sit on squares where row + col is odd. Seat 0
/// starts at the bottom and moves up. Move: {"p": [from, to, to, ...]} where
/// each step after the first is a landing square. Taking is compulsory and a
/// piece that takes must keep taking while it can, unless it has just become
/// a king. 50 moves in a row with no capture is a draw.
class Checkers extends GameEngine {
  static const drawAfter = 50;
  final List<Piece?> board = List.filled(64, null);
  int _turn = 0;
  int quietPlies = 0;
  GameResult? _result;

  Checkers(super.seats, super.rng) {
    for (var r = 0; r < 8; r++) {
      for (var c = 0; c < 8; c++) {
        if ((r + c).isOdd) {
          if (r < 3) board[r * 8 + c] = const Piece(1);
          if (r > 4) board[r * 8 + c] = const Piece(0);
        }
      }
    }
  }

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  List<(int, int)> _dirs(Piece p) {
    if (p.king) return const [(-1, -1), (-1, 1), (1, -1), (1, 1)];
    return p.seat == 0 ? const [(-1, -1), (-1, 1)] : const [(1, -1), (1, 1)];
  }

  static bool _on(int r, int c) => r >= 0 && r < 8 && c >= 0 && c < 8;

  bool _crowns(Piece p, int sq) => !p.king && (p.seat == 0 ? sq ~/ 8 == 0 : sq ~/ 8 == 7);

  /// Every legal move for [seat] as a path of squares.
  List<List<int>> legalMoves(int seat) {
    final jumps = <List<int>>[];
    for (var sq = 0; sq < 64; sq++) {
      final p = board[sq];
      if (p == null || p.seat != seat) continue;
      _jumpsFrom(sq, p, [sq], <int>{}, jumps);
    }
    if (jumps.isNotEmpty) return jumps;
    final steps = <List<int>>[];
    for (var sq = 0; sq < 64; sq++) {
      final p = board[sq];
      if (p == null || p.seat != seat) continue;
      for (final (dr, dc) in _dirs(p)) {
        final r = sq ~/ 8 + dr, c = sq % 8 + dc;
        if (_on(r, c) && board[r * 8 + c] == null) steps.add([sq, r * 8 + c]);
      }
    }
    return steps;
  }

  void _jumpsFrom(int from, Piece p, List<int> path, Set<int> taken, List<List<int>> out) {
    var extended = false;
    final at = path.last;
    for (final (dr, dc) in _dirs(p)) {
      final mr = at ~/ 8 + dr, mc = at % 8 + dc;
      final lr = at ~/ 8 + 2 * dr, lc = at % 8 + 2 * dc;
      if (!_on(lr, lc)) continue;
      final mid = mr * 8 + mc, land = lr * 8 + lc;
      final victim = board[mid];
      if (victim == null || victim.seat == p.seat || taken.contains(mid)) continue;
      // The moving piece has left its start square, so it may land there.
      if (board[land] != null && land != from) continue;
      extended = true;
      final next = [...path, land];
      if (_crowns(p, land)) {
        out.add(next);
      } else {
        _jumpsFrom(from, p, next, {...taken, mid}, out);
      }
    }
    if (!extended && path.length > 1) out.add(path);
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<int>? _path(Map<String, dynamic> mv) {
    final p = mv['p'];
    if (p is! List || p.length < 2 || p.length > 12) return null;
    final out = <int>[];
    for (final x in p) {
      if (x is! int || x < 0 || x > 63) return null;
      out.add(x);
    }
    return out;
  }

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final path = _path(mv);
    if (path == null) return 'Pick a piece and where it goes.';
    final legal = legalMoves(seat);
    if (!legal.any((m) => _same(m, path))) {
      final mustTake = legal.isNotEmpty && (legal.first[1] - legal.first[0]).abs() > 9;
      return mustTake ? 'You have to take a piece.' : "That move isn't allowed.";
    }
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    final path = _path(mv)!;
    var p = board[path.first]!;
    board[path.first] = null;
    var captured = false;
    for (var i = 1; i < path.length; i++) {
      final a = path[i - 1], b = path[i];
      if ((a ~/ 8 - b ~/ 8).abs() == 2) {
        board[(a + b) ~/ 2] = null;
        captured = true;
      }
    }
    if (_crowns(p, path.last)) p = Piece(p.seat, king: true);
    board[path.last] = p;
    quietPlies = captured ? 0 : quietPlies + 1;
    final other = 1 - seat;
    if (legalMoves(other).isEmpty) {
      _result = GameResult(winners: [seat], summary: 'No moves left for the other side.');
      return;
    }
    if (quietPlies >= drawAfter) {
      _result = const GameResult(draw: true, summary: '50 moves with no capture: a draw.');
      return;
    }
    _turn = other;
  }
}
