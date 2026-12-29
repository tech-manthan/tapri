import '../core.dart';

/// Rock paper scissors, first to three. Both pick at once: {"h": "r"|"p"|"s"}.
class RockPaperScissors extends GameEngine {
  static const target = 3;
  static const maxRounds = 15;
  final List<int> wins = [0, 0];
  final Map<int, String> _picks = {};
  final List<(String, String)> history = [];
  GameResult? _result;

  RockPaperScissors(super.seats, super.rng);

  @override
  int? get turn => null;

  @override
  Set<int> get sealedSeats => _result != null ? const {} : {for (final s in const [0, 1]) if (!_picks.containsKey(s)) s};

  @override
  GameResult? get result => _result;

  static int beats(String a, String b) {
    if (a == b) return 0;
    return (a == 'r' && b == 's') || (a == 'p' && b == 'r') || (a == 's' && b == 'p') ? 1 : -1;
  }

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (!sealedSeats.contains(seat)) return 'You already picked.';
    final h = mvStr(mv, 'h', maxLen: 1);
    if (h == null || h.isEmpty || !'rps'.contains(h)) return 'Pick rock, paper or scissors.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    _picks[seat] = mv['h'] as String;
    if (_picks.length < 2) return;
    final a = _picks[0]!, b = _picks[1]!;
    _picks.clear();
    history.add((a, b));
    final r = beats(a, b);
    if (r == 1) wins[0]++;
    if (r == -1) wins[1]++;
    if (wins[0] >= target || wins[1] >= target || history.length >= maxRounds) {
      _result = byScore({0: wins[0], 1: wins[1]}, (w, d) => d ? 'Even after $maxRounds rounds: a draw.' : 'First to $target wins.');
    }
  }
}

/// Hand cricket. Each ball, batter and bowler both show 1 to 6 at once:
/// {"n": 1..6}. Same number and the batter is out; otherwise the batter
/// scores their number. Seat 0 bats first for up to 12 balls, then seat 1
/// chases.
class HandCricket extends GameEngine {
  static const balls = 12;
  final List<int> runs = [0, 0];
  int innings = 0;
  int ball = 0;
  final Map<int, int> _shown = {};
  final List<(int, int)> lastBalls = [];
  GameResult? _result;

  HandCricket(super.seats, super.rng);

  int get batter => innings;
  int get bowler => 1 - innings;
  int get target => runs[0] + 1;

  @override
  int? get turn => null;

  @override
  Set<int> get sealedSeats => _result != null ? const {} : {for (final s in const [0, 1]) if (!_shown.containsKey(s)) s};

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (!sealedSeats.contains(seat)) return 'You already picked.';
    if (mvInt(mv, 'n', min: 1, max: 6) == null) return 'Pick a number from 1 to 6.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    _shown[seat] = mv['n'] as int;
    if (_shown.length < 2) return;
    final bat = _shown[batter]!, bowl = _shown[bowler]!;
    _shown.clear();
    lastBalls.add((bat, bowl));
    ball++;
    final out = bat == bowl;
    if (!out) runs[batter] += bat;
    final chased = innings == 1 && runs[1] >= target;
    if (out || ball >= balls || chased) {
      if (innings == 0) {
        innings = 1;
        ball = 0;
        lastBalls.clear();
      } else {
        _finish();
      }
    }
  }

  void _finish() {
    if (runs[1] > runs[0]) {
      _result = const GameResult(winners: [1], summary: 'Chased it down.');
    } else if (runs[1] == runs[0]) {
      _result = const GameResult(draw: true, summary: 'Scores level: a tie.');
    } else {
      _result = const GameResult(winners: [0], summary: 'Defended the total.');
    }
    _result = GameResult(winners: _result!.winners, draw: _result!.draw, scores: {0: runs[0], 1: runs[1]}, summary: _result!.summary);
  }
}
