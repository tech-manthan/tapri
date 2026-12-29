import '../core.dart';

/// Tic-tac-toe. Move: {"c": 0..8}. Seat 0 plays X and starts.
class TicTacToe extends GameEngine {
  final List<int?> cells = List.filled(9, null);
  int _turn = 0;
  GameResult? _result;

  TicTacToe(super.seats, super.rng);

  static const lines = [
    [0, 1, 2], [3, 4, 5], [6, 7, 8], //
    [0, 3, 6], [1, 4, 7], [2, 5, 8], //
    [0, 4, 8], [2, 4, 6],
  ];

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final c = mvInt(mv, 'c', min: 0, max: 8);
    if (c == null) return 'Pick a square.';
    if (cells[c] != null) return 'That square is taken.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    cells[mv['c'] as int] = seat;
    for (final l in lines) {
      if (cells[l[0]] == seat && cells[l[1]] == seat && cells[l[2]] == seat) {
        _result = GameResult(winners: [seat], summary: '${seat == 0 ? 'X' : 'O'} got three in a row.');
        return;
      }
    }
    if (!cells.contains(null)) {
      _result = const GameResult(draw: true, summary: "It's a draw.");
      return;
    }
    _turn = 1 - seat;
  }
}

/// Get k in a row on a grid. Four in a row drops pieces down a column;
/// five in a row places them anywhere.
class KInRow extends GameEngine {
  final int cols, rows, k;
  final bool gravity;
  late final List<int?> cells = List.filled(cols * rows, null);
  int _turn = 0;
  GameResult? _result;
  int? lastCell;

  KInRow(super.seats, super.rng, {required this.cols, required this.rows, required this.k, required this.gravity});

  factory KInRow.fourInRow(int seats, GameRng rng) => KInRow(seats, rng, cols: 7, rows: 6, k: 4, gravity: true);
  factory KInRow.fiveInRow(int seats, GameRng rng) => KInRow(seats, rng, cols: 13, rows: 13, k: 5, gravity: false);

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  /// Where a piece dropped into [col] lands, or null when the column is full.
  int? landing(int col) {
    for (var r = rows - 1; r >= 0; r--) {
      if (cells[r * cols + col] == null) return r * cols + col;
    }
    return null;
  }

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final c = mvInt(mv, 'c', min: 0, max: (gravity ? cols : cols * rows) - 1);
    if (c == null) return 'Pick a spot.';
    if (gravity ? landing(c) == null : cells[c] != null) return gravity ? 'That column is full.' : 'That spot is taken.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    final c = mv['c'] as int;
    final cell = gravity ? landing(c)! : c;
    cells[cell] = seat;
    lastCell = cell;
    if (_wins(cell, seat)) {
      _result = GameResult(winners: [seat], summary: '${k == 4 ? 'Four' : 'Five'} in a row.');
      return;
    }
    if (!cells.contains(null)) {
      _result = const GameResult(draw: true, summary: "The board is full: it's a draw.");
      return;
    }
    _turn = 1 - seat;
  }

  bool _wins(int cell, int seat) {
    final r0 = cell ~/ cols, c0 = cell % cols;
    for (final (dr, dc) in const [(0, 1), (1, 0), (1, 1), (1, -1)]) {
      var n = 1;
      for (final s in const [1, -1]) {
        var r = r0 + dr * s, c = c0 + dc * s;
        while (r >= 0 && r < rows && c >= 0 && c < cols && cells[r * cols + c] == seat) {
          n++;
          r += dr * s;
          c += dc * s;
        }
      }
      if (n >= k) return true;
    }
    return false;
  }
}

/// Dots and boxes on a 4 by 4 grid of boxes. Move: {"l": 0..39}. Lines
/// 0..19 are horizontal (row r of 5, column c of 4: r*4+c); 20..39 vertical
/// (row r of 4, column c of 5: 20+r*5+c). Closing a box earns a point and
/// another turn.
class DotsAndBoxes extends GameEngine {
  static const size = 4;
  static const lineCount = 40;
  final List<bool> lines = List.filled(lineCount, false);
  final List<int?> boxes = List.filled(size * size, null);
  final Map<int, int> scores = {0: 0, 1: 0};
  int _turn = 0;
  GameResult? _result;

  DotsAndBoxes(super.seats, super.rng);

  static int h(int r, int c) => r * size + c;
  static int v(int r, int c) => 20 + r * (size + 1) + c;

  bool _closed(int r, int c) => lines[h(r, c)] && lines[h(r + 1, c)] && lines[v(r, c)] && lines[v(r, c + 1)];

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final l = mvInt(mv, 'l', min: 0, max: lineCount - 1);
    if (l == null) return 'Pick a line.';
    if (lines[l]) return 'That line is drawn.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    lines[mv['l'] as int] = true;
    var gained = 0;
    for (var r = 0; r < size; r++) {
      for (var c = 0; c < size; c++) {
        if (boxes[r * size + c] == null && _closed(r, c)) {
          boxes[r * size + c] = seat;
          gained++;
        }
      }
    }
    scores[seat] = scores[seat]! + gained;
    if (!lines.contains(false)) {
      _result = byScore(scores, (w, d) => d ? 'Boxes are even: a draw.' : 'Most boxes wins.');
      return;
    }
    if (gained == 0) _turn = 1 - seat;
  }
}

/// Reversi on 8 by 8. Move: {"c": 0..63} or {"a": "pass"} when there is no
/// legal move. Seat 0 (dark) starts.
class Reversi extends GameEngine {
  final List<int?> cells = List.filled(64, null);
  int _turn = 0;
  GameResult? _result;

  Reversi(super.seats, super.rng) {
    cells[27] = 1;
    cells[36] = 1;
    cells[28] = 0;
    cells[35] = 0;
  }

  static const _dirs = [(-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)];

  List<int> flips(int cell, int seat) {
    if (cells[cell] != null) return const [];
    final out = <int>[];
    final r0 = cell ~/ 8, c0 = cell % 8;
    for (final (dr, dc) in _dirs) {
      final run = <int>[];
      var r = r0 + dr, c = c0 + dc;
      while (r >= 0 && r < 8 && c >= 0 && c < 8 && cells[r * 8 + c] == 1 - seat) {
        run.add(r * 8 + c);
        r += dr;
        c += dc;
      }
      if (run.isNotEmpty && r >= 0 && r < 8 && c >= 0 && c < 8 && cells[r * 8 + c] == seat) out.addAll(run);
    }
    return out;
  }

  bool hasMove(int seat) => Iterable.generate(64).any((c) => flips(c, seat).isNotEmpty);

  int count(int seat) => cells.where((c) => c == seat).length;

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    if (mv['a'] == 'pass') return hasMove(seat) ? 'You have a move, so you can\'t pass.' : null;
    final c = mvInt(mv, 'c', min: 0, max: 63);
    if (c == null) return 'Pick a square.';
    if (flips(c, seat).isEmpty) return 'That move flips nothing.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    if (mv['a'] != 'pass') {
      final c = mv['c'] as int;
      for (final f in flips(c, seat)) {
        cells[f] = seat;
      }
      cells[c] = seat;
    }
    if (!hasMove(0) && !hasMove(1)) {
      _result = byScore({0: count(0), 1: count(1)}, (w, d) => d ? 'Same number of discs: a draw.' : 'Most discs wins.');
      return;
    }
    _turn = 1 - seat;
  }
}

/// Pallanguzhi, the South Indian pit and shell game, in a simple form.
/// 14 pits with 5 shells each; seat 0 owns pits 0..6 and seat 1 pits 7..13.
/// Move: {"p": 0..6}, one of your own pits. Shells are sown one per pit going
/// round. When the last one lands, if the next pit has shells you pick them
/// up and keep sowing; if it's empty you capture the pit after it and your
/// turn ends. The game ends when the player to move has no shells; each side
/// then keeps what is left on its own pits.
class Pallanguzhi extends GameEngine {
  static const start = 5;
  static const maxSteps = 2000;
  final List<int> pits = List.filled(14, start);
  final List<int> stores = [0, 0];
  int _turn = 0;
  GameResult? _result;

  Pallanguzhi(super.seats, super.rng);

  int _sideTotal(int seat) => pits.sublist(seat * 7, seat * 7 + 7).fold(0, (a, b) => a + b);

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final p = mvInt(mv, 'p', min: 0, max: 6);
    if (p == null) return 'Pick one of your pits.';
    if (pits[seat * 7 + p] == 0) return 'That pit is empty.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    var pos = seat * 7 + (mv['p'] as int);
    var hand = pits[pos];
    pits[pos] = 0;
    var steps = 0;
    while (steps < maxSteps) {
      while (hand > 0) {
        pos = (pos + 1) % 14;
        pits[pos]++;
        hand--;
        steps++;
      }
      final next = (pos + 1) % 14;
      if (pits[next] > 0) {
        hand = pits[next];
        pits[next] = 0;
        pos = next;
        continue;
      }
      final take = (next + 1) % 14;
      stores[seat] += pits[take];
      pits[take] = 0;
      break;
    }
    final other = 1 - seat;
    if (_sideTotal(other) == 0) {
      stores[0] += _sideTotal(0);
      stores[1] += _sideTotal(1);
      for (var i = 0; i < 14; i++) {
        pits[i] = 0;
      }
      _result = byScore({0: stores[0], 1: stores[1]}, (w, d) => d ? 'Shells are even: a draw.' : 'Most shells wins.');
      return;
    }
    _turn = other;
  }
}
