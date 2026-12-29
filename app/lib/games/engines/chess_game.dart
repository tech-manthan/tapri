import 'package:chess/chess.dart' as ch;

import '../core.dart';

/// Chess. Seat 0 plays white. Move: {"u": "e2e4"} in UCI form, with a fifth
/// letter for a promotion ("e7e8q"). Checkmate wins; stalemate, too little
/// material, threefold repetition or 50 moves with no capture or pawn move
/// is a draw.
class ChessGame extends GameEngine {
  final ch.Chess board = ch.Chess();
  GameResult? _result;

  ChessGame(super.seats, super.rng);

  static final _uci = RegExp(r'^[a-h][1-8][a-h][1-8][qrbn]?$');

  @override
  int? get turn => _result == null ? (board.turn == ch.Color.WHITE ? 0 : 1) : null;

  @override
  GameResult? get result => _result;

  Map<String, String>? _parse(Map<String, dynamic> mv) {
    final u = mvStr(mv, 'u', maxLen: 5);
    if (u == null || !_uci.hasMatch(u)) return null;
    return {'from': u.substring(0, 2), 'to': u.substring(2, 4), if (u.length == 5) 'promotion': u[4]};
  }

  bool _legal(Map<String, String> m) => board.generate_moves().any((x) =>
      x.fromAlgebraic == m['from'] &&
      x.toAlgebraic == m['to'] &&
      (x.promotion?.name ?? '') == (m['promotion'] ?? ''));

  /// Legal destination squares from [from], for the board to highlight.
  List<String> targets(String from) =>
      {for (final x in board.generate_moves()) if (x.fromAlgebraic == from) x.toAlgebraic}.toList();

  /// Whether moving [from] to [to] needs a promotion letter.
  bool isPromotion(String from, String to) =>
      board.generate_moves().any((x) => x.fromAlgebraic == from && x.toAlgebraic == to && x.promotion != null);

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != turn) return "It's not your turn.";
    final m = _parse(mv);
    if (m == null || !_legal(m)) return "That move isn't allowed.";
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    board.move(_parse(mv)!);
    if (board.in_checkmate) {
      _result = GameResult(winners: [seat], summary: 'Checkmate.');
    } else if (board.in_stalemate) {
      _result = const GameResult(draw: true, summary: 'Stalemate: a draw.');
    } else if (board.in_draw) {
      _result = const GameResult(draw: true, summary: "It's a draw.");
    }
  }
}
