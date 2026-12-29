// Writes shared/game_vectors.json: random finished games of every coin game,
// played by these Dart rules. The server's tests replay each one with its
// own Rust rules and must reach the same result, so the two can't drift.
//
//   dart run tool/game_vectors.dart
import 'dart:convert';
import 'dart:io';

import 'package:tapri/games/core.dart';
import 'package:tapri/games/engines/board.dart';
import 'package:tapri/games/engines/checkers.dart';
import 'package:tapri/games/engines/chess_game.dart';
import 'package:tapri/games/engines/sealed.dart';

/// Every legal move right now for [seat].
List<Map<String, dynamic>> legal(GameEngine e, int seat) {
  switch (e) {
    case TicTacToe():
      return [for (var c = 0; c < 9; c++) if (e.cells[c] == null) {'c': c}];
    case KInRow():
      return e.gravity
          ? [for (var c = 0; c < e.cols; c++) if (e.landing(c) != null) {'c': c}]
          : [for (var c = 0; c < e.cols * e.rows; c++) if (e.cells[c] == null) {'c': c}];
    case DotsAndBoxes():
      return [for (var l = 0; l < DotsAndBoxes.lineCount; l++) if (!e.lines[l]) {'l': l}];
    case Reversi():
      final m = [for (var c = 0; c < 64; c++) if (e.flips(c, seat).isNotEmpty) {'c': c}];
      return m.isEmpty ? [{'a': 'pass'}] : m;
    case Pallanguzhi():
      return [for (var p = 0; p < 7; p++) if (e.pits[seat * 7 + p] > 0) {'p': p}];
    case Checkers():
      return [for (final p in e.legalMoves(seat)) {'p': p}];
    case ChessGame():
      return [
        for (final m in e.board.generate_moves()) {'u': '${m.fromAlgebraic}${m.toAlgebraic}${m.promotion?.name ?? ''}'}
      ];
    case RockPaperScissors():
      return [for (final h in ['r', 'p', 's']) {'h': h}];
    case HandCricket():
      return [for (var n = 1; n <= 6; n++) {'n': n}];
  }
  return const [];
}

final makers = <String, GameEngine Function()>{
  'tictactoe': () => TicTacToe(2, GameRng.fromString('v')),
  'four_in_row': () => KInRow.fourInRow(2, GameRng.fromString('v')),
  'five_in_row': () => KInRow.fiveInRow(2, GameRng.fromString('v')),
  'dots_boxes': () => DotsAndBoxes(2, GameRng.fromString('v')),
  'reversi': () => Reversi(2, GameRng.fromString('v')),
  'checkers': () => Checkers(2, GameRng.fromString('v')),
  'chess': () => ChessGame(2, GameRng.fromString('v')),
  'pallanguzhi': () => Pallanguzhi(2, GameRng.fromString('v')),
  'rps': () => RockPaperScissors(2, GameRng.fromString('v')),
  'hand_cricket': () => HandCricket(2, GameRng.fromString('v')),
};

/// Plays one random game. Returns null if it ran too long to be useful.
Map<String, dynamic>? playout(String key, GameRng pick, {int maxMoves = 600}) {
  final e = makers[key]!();
  final moves = <Map<String, dynamic>>[];
  while (!e.over && moves.length < maxMoves) {
    final sealed = e.sealedSeats.toList()..sort();
    final seats = sealed.isNotEmpty ? sealed : [e.turn!];
    // Sealed rounds are applied in seat order, as the phones do.
    for (final seat in seats) {
      final options = legal(e, seat);
      final mv = options[pick.nextInt(options.length)];
      if (e.check(seat, mv) != null) throw StateError('$key: generated an illegal move $mv');
      e.apply(seat, mv);
      moves.add({'seat': seat, 'mv': mv});
    }
  }
  if (!e.over) return null;
  final r = e.result!;
  return {'game': key, 'moves': moves, 'winners': r.winners, 'draw': r.draw};
}

void main() {
  final pick = GameRng.fromString('tapri game vectors v1');
  final out = <Map<String, dynamic>>[];
  for (final key in makers.keys) {
    final perGame = key == 'chess' || key == 'five_in_row' ? 12 : 25;
    var made = 0;
    while (made < perGame) {
      final g = playout(key, pick);
      if (g != null) {
        out.add(g);
        made++;
      }
    }
  }
  File('../shared/game_vectors.json').writeAsStringSync('${const JsonEncoder.withIndent(null).convert(out)}\n');
  stdout.writeln('Wrote ${out.length} games.');
}
