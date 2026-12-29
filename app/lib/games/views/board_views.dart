import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../engines/board.dart';
import '../engines/checkers.dart';
import '../engines/chess_game.dart';
import '../session.dart';
import 'frame.dart';

Widget ticTacToeView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as TicTacToe?;
        return GameFrame(
          session: s,
          title: 'Tic-tac-toe',
          child: e == null
              ? const SizedBox.shrink()
              : GridBoard(
                  rows: 3,
                  cols: 3,
                  onTap: (i) => tryMove(context, s, {'c': i}),
                  cell: (i) => Container(
                    color: TapriColors.of(context).ground,
                    alignment: Alignment.center,
                    child: Text(e.cells[i] == null ? '' : (e.cells[i] == 0 ? 'X' : 'O'),
                        style: TextStyle(fontSize: 40, fontWeight: FontWeight.w800, color: e.cells[i] == null ? null : seatColor(e.cells[i]!))),
                  ),
                ),
        );
      },
    );

Widget kInRowView(GameSession session, String title) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as KInRow?;
        return GameFrame(
          session: s,
          title: title,
          child: e == null
              ? const SizedBox.shrink()
              : GridBoard(
                  rows: e.rows,
                  cols: e.cols,
                  gap: e.cols > 8 ? 1 : 2,
                  onTap: (i) => tryMove(context, s, {'c': e.gravity ? i % e.cols : i}),
                  cell: (i) => Stone(seat: e.cells[i], highlight: i == e.lastCell),
                ),
        );
      },
    );

/// Dots and boxes: the 4 by 4 boxes drawn on a 9 by 9 grid of dots, lines
/// and boxes.
Widget dotsBoxesView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as DotsAndBoxes?;
        final c = TapriColors.of(context);
        if (e == null) return GameFrame(session: s, title: 'Dots and boxes', child: const SizedBox.shrink());
        return GameFrame(
          session: s,
          title: 'Dots and boxes',
          scores: e.scores,
          child: AspectRatio(
            aspectRatio: 1,
            child: Column(children: [
              for (var gr = 0; gr < 9; gr++)
                Expanded(
                  flex: gr.isEven ? 1 : 4,
                  child: Row(children: [
                    for (var gc = 0; gc < 9; gc++)
                      Expanded(
                        flex: gc.isEven ? 1 : 4,
                        child: _dotsCell(context, s, e, gr, gc, c),
                      ),
                  ]),
                ),
            ]),
          ),
        );
      },
    );

Widget _dotsCell(BuildContext context, GameSession s, DotsAndBoxes e, int gr, int gc, TapriColors c) {
  if (gr.isEven && gc.isEven) return Container(decoration: BoxDecoration(color: c.ink, shape: BoxShape.circle));
  if (gr.isOdd && gc.isOdd) {
    final owner = e.boxes[(gr ~/ 2) * DotsAndBoxes.size + gc ~/ 2];
    return Container(color: owner == null ? Colors.transparent : seatColor(owner).withValues(alpha: 0.3));
  }
  final line = gr.isEven ? DotsAndBoxes.h(gr ~/ 2, gc ~/ 2) : DotsAndBoxes.v(gr ~/ 2, gc ~/ 2);
  final drawn = e.lines[line];
  return GestureDetector(
    key: Key('line_$line'),
    behavior: HitTestBehavior.opaque,
    onTap: drawn ? null : () => tryMove(context, s, {'l': line}),
    child: Center(
      child: Container(
        width: gr.isEven ? double.infinity : 4,
        height: gr.isEven ? 4 : double.infinity,
        color: drawn ? c.ink : c.border,
      ),
    ),
  );
}

Widget reversiView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as Reversi?;
        if (e == null) return GameFrame(session: s, title: 'Reversi', child: const SizedBox.shrink());
        final mine = s.myTurn;
        final canMove = mine && e.hasMove(s.mySeat);
        return GameFrame(
          session: s,
          title: 'Reversi',
          scores: {0: e.count(0), 1: e.count(1)},
          child: Column(children: [
            GridBoard(
              rows: 8,
              cols: 8,
              background: const Color(0xFF0E6B45),
              onTap: (i) => tryMove(context, s, {'c': i}),
              cell: (i) => Container(
                color: const Color(0xFF13834F),
                padding: const EdgeInsets.all(3),
                child: e.cells[i] == null
                    ? (mine && e.flips(i, s.mySeat).isNotEmpty ? const Center(child: Icon(Icons.circle, size: 8, color: Colors.white54)) : null)
                    : Container(decoration: BoxDecoration(color: e.cells[i] == 0 ? Colors.black : Colors.white, shape: BoxShape.circle)),
              ),
            ),
            if (mine && !canMove)
              TextButton(key: const Key('reversi_pass'), onPressed: () => tryMove(context, s, {'a': 'pass'}), child: const Text('No move: pass')),
          ]),
        );
      },
    );

Widget pallanguzhiView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as Pallanguzhi?;
        if (e == null) return GameFrame(session: s, title: 'Pallanguzhi', child: const SizedBox.shrink());
        final me = s.mySeat;
        // Our pits along the bottom, left to right; theirs along the top,
        // right to left, so sowing goes round anticlockwise.
        final top = [for (var i = 6; i >= 0; i--) (1 - me) * 7 + i];
        final bottom = [for (var i = 0; i < 7; i++) me * 7 + i];
        Widget pit(int index, bool mine) => Expanded(
              child: AspectRatio(
                aspectRatio: 1,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: InkWell(
                    key: Key('pit_$index'),
                    onTap: mine ? () => tryMove(context, s, {'p': index % 7}) : null,
                    customBorder: const CircleBorder(),
                    child: Container(
                      decoration: BoxDecoration(color: const Color(0xFF8B5A2B), shape: BoxShape.circle, border: Border.all(color: const Color(0xFF5C3A1A), width: 2)),
                      alignment: Alignment.center,
                      child: Text('${e.pits[index]}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 18)),
                    ),
                  ),
                ),
              ),
            );
        return GameFrame(
          session: s,
          title: 'Pallanguzhi',
          scores: {0: e.stores[0], 1: e.stores[1]},
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: const Color(0xFFC08A55), borderRadius: BorderRadius.circular(16)),
            child: Column(children: [
              Row(children: [for (final i in top) pit(i, false)]),
              Row(children: [for (final i in bottom) pit(i, true)]),
            ]),
          ),
        );
      },
    );

/// Checkers: tap a piece, then each square it lands on, then "Move".
class CheckersView extends StatefulWidget {
  final GameSession session;
  const CheckersView(this.session, {super.key});
  @override
  State<CheckersView> createState() => _CheckersViewState();
}

class _CheckersViewState extends State<CheckersView> {
  final List<int> _path = [];

  @override
  Widget build(BuildContext context) => SessionBuilder(
        session: widget.session,
        builder: (context, s) {
          final e = s.engine as Checkers?;
          if (e == null) return GameFrame(session: s, title: 'Checkers', child: const SizedBox.shrink());
          final flip = s.mySeat == 1;
          final legal = s.myTurn ? e.legalMoves(s.mySeat) : const <List<int>>[];
          final starts = legal.map((m) => m.first).toSet();
          final nexts = {
            for (final m in legal)
              if (_path.isNotEmpty && m.length > _path.length && _prefix(m, _path)) m[_path.length]
          };
          final complete = legal.any((m) => m.length == _path.length && _prefix(m, _path));
          return GameFrame(
            session: s,
            title: 'Checkers',
            child: Column(children: [
              GridBoard(
                rows: 8,
                cols: 8,
                gap: 0,
                onTap: (i) {
                  final sq = flip ? 63 - i : i;
                  setState(() {
                    if (starts.contains(sq)) {
                      _path
                        ..clear()
                        ..add(sq);
                    } else if (nexts.contains(sq)) {
                      _path.add(sq);
                    }
                  });
                  if (legal.any((m) => m.length == _path.length && _prefix(m, _path)) && !legal.any((m) => m.length > _path.length && _prefix(m, _path))) {
                    final p = List.of(_path);
                    _path.clear();
                    tryMove(context, s, {'p': p});
                  }
                },
                cell: (i) {
                  final sq = flip ? 63 - i : i;
                  final dark = (sq ~/ 8 + sq % 8).isOdd;
                  final p = e.board[sq];
                  final selected = _path.contains(sq);
                  return Container(
                    color: selected ? const Color(0xFFE8C547) : (nexts.contains(sq) ? const Color(0xFF7FA650) : (dark ? const Color(0xFF6B4226) : const Color(0xFFEED9B6))),
                    padding: const EdgeInsets.all(4),
                    child: p == null ? null : Stone(seat: p.seat, label: p.king ? '♛' : null, highlight: starts.contains(sq)),
                  );
                },
              ),
              if (complete && legal.any((m) => m.length > _path.length && _prefix(m, _path)))
                TextButton(onPressed: () {
                  final p = List.of(_path);
                  setState(_path.clear);
                  tryMove(context, s, {'p': p});
                }, child: const Text('Stop here')),
            ]),
          );
        },
      );

  static bool _prefix(List<int> m, List<int> p) {
    for (var i = 0; i < p.length; i++) {
      if (m[i] != p[i]) return false;
    }
    return true;
  }
}

/// Chess: tap a piece, then where it goes.
class ChessView extends StatefulWidget {
  final GameSession session;
  const ChessView(this.session, {super.key});
  @override
  State<ChessView> createState() => _ChessViewState();
}

class _ChessViewState extends State<ChessView> {
  String? _from;
  static const _glyphs = {
    'wk': '♔', 'wq': '♕', 'wr': '♖', 'wb': '♗', 'wn': '♘', 'wp': '♙', //
    'bk': '♚', 'bq': '♛', 'br': '♜', 'bb': '♝', 'bn': '♞', 'bp': '♟',
  };

  String _sq(int i, bool flip) {
    final idx = flip ? 63 - i : i;
    return '${'abcdefgh'[idx % 8]}${8 - idx ~/ 8}';
  }

  Future<void> _promote(BuildContext context, GameSession s, String from, String to) async {
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Wrap(children: [
          for (final (l, n) in const [('q', 'Queen'), ('r', 'Rook'), ('b', 'Bishop'), ('n', 'Knight')])
            ListTile(title: Text(n), onTap: () => Navigator.pop(c, l)),
        ]),
      ),
    );
    if (pick != null && context.mounted) await tryMove(context, s, {'u': '$from$to$pick'});
  }

  @override
  Widget build(BuildContext context) => SessionBuilder(
        session: widget.session,
        builder: (context, s) {
          final e = s.engine as ChessGame?;
          if (e == null) return GameFrame(session: s, title: 'Chess', child: const SizedBox.shrink());
          final flip = s.mySeat == 1;
          final targets = _from == null ? const <String>[] : e.targets(_from!);
          return GameFrame(
            session: s,
            title: 'Chess',
            child: GridBoard(
              rows: 8,
              cols: 8,
              gap: 0,
              onTap: (i) {
                final sq = _sq(i, flip);
                if (_from != null && targets.contains(sq)) {
                  final from = _from!;
                  setState(() => _from = null);
                  if (e.isPromotion(from, sq)) {
                    _promote(context, s, from, sq);
                  } else {
                    tryMove(context, s, {'u': '$from$sq'});
                  }
                  return;
                }
                final piece = e.board.get(sq);
                final mine = piece != null && (piece.color == e.board.turn) && s.myTurn;
                setState(() => _from = mine ? sq : null);
              },
              cell: (i) {
                final sq = _sq(i, flip);
                final idx = flip ? 63 - i : i;
                final light = (idx ~/ 8 + idx % 8).isEven;
                final piece = e.board.get(sq);
                final glyph = piece == null ? null : _glyphs['${piece.color.toString().contains('WHITE') ? 'w' : 'b'}${piece.type.name}'];
                return Container(
                  color: sq == _from ? const Color(0xFFE8C547) : (light ? const Color(0xFFEED9B6) : const Color(0xFFB58863)),
                  alignment: Alignment.center,
                  child: Stack(alignment: Alignment.center, children: [
                    if (targets.contains(sq)) Container(width: 10, height: 10, decoration: const BoxDecoration(color: Color(0x88000000), shape: BoxShape.circle)),
                    if (glyph != null) FittedBox(child: Text(glyph, style: const TextStyle(fontSize: 34, color: Colors.black))),
                  ]),
                );
              },
            ),
          );
        },
      );
}
