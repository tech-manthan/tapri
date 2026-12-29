import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../core.dart';
import '../engines/dice.dart';
import '../engines/memory_fleet.dart';
import '../session.dart';
import '../../widgets/common.dart';
import 'frame.dart';

const _dieFaces = ['', '⚀', '⚁', '⚂', '⚃', '⚄', '⚅'];

Widget ludoView(GameSession session) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as Ludo?;
    final t = Theme.of(context).textTheme;
    if (e == null) return GameFrame(session: s, title: 'Ludo', child: const SizedBox.shrink());
    final mine = s.myTurn;
    final movable = mine && e.die != null ? e.movable(s.mySeat, e.die!) : const <int>[];
    return GameFrame(
      session: s,
      title: 'Ludo',
      scores: {for (var i = 0; i < e.seats; i++) i: e.tokens[i].where((p) => p == Ludo.home).length},
      child: Column(
        children: [
          AspectRatio(aspectRatio: 1, child: CustomPaint(painter: _LudoPainter(e, TapriColors.of(context)))),
          const SizedBox(height: 8),
          Text(e.lastEvent, style: t.bodyMedium),
          if (e.die != null) Text(_dieFaces[e.die!], style: const TextStyle(fontSize: 40)),
          const SizedBox(height: 4),
          if (mine && e.die == null)
            FilledButton(style: compactButton, key: const Key('ludo_roll'), onPressed: () => tryMove(context, s, {'a': 'roll'}), child: const Text('Roll')),
          if (movable.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final tk in movable)
                  FilledButton.tonal(
                    style: compactButton,
                    key: Key('ludo_t$tk'),
                    onPressed: () => tryMove(context, s, {'a': 'move', 't': tk}),
                    child: Text(e.tokens[s.mySeat][tk] == -1 ? 'Token ${tk + 1}: out' : 'Token ${tk + 1}'),
                  ),
              ],
            ),
        ],
      ),
    );
  },
);

/// Tapri's own round Ludo board: the shared track as a ring, each colour's
/// home column as a spoke into the middle and bases in the corners.
class _LudoPainter extends CustomPainter {
  final Ludo e;
  final TapriColors c;
  _LudoPainter(this.e, this.c);

  Offset _ring(Size size, double square, double radiusFactor) {
    final a = square / 52 * 2 * math.pi - math.pi / 2;
    final r = size.width * radiusFactor;
    return size.center(Offset.zero) + Offset(math.cos(a) * r, math.sin(a) * r);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final ring = Paint()..color = c.border;
    for (var k = 0; k < 52; k++) {
      final p = _ring(size, k.toDouble(), 0.42);
      canvas.drawCircle(p, size.width * 0.022, ring..color = Ludo.safe.contains(k) ? c.saffron.withValues(alpha: 0.5) : c.border);
    }
    for (var seat = 0; seat < e.seats; seat++) {
      final color = seatColor(seat);
      final start = e.startSquare(seat).toDouble();
      for (var h = 1; h <= 5; h++) {
        final p = _ring(size, start - 0.5, 0.42 - h * 0.065);
        canvas.drawCircle(p, size.width * 0.018, Paint()..color = color.withValues(alpha: 0.25));
      }
      for (var tk = 0; tk < 4; tk++) {
        final prog = e.tokens[seat][tk];
        Offset at;
        if (prog == -1) {
          final corner = [Offset(0.12, 0.12), Offset(0.88, 0.12), Offset(0.88, 0.88), Offset(0.12, 0.88)][e.color(seat)];
          at = Offset(size.width * (corner.dx + (tk % 2) * 0.05 - 0.025), size.height * (corner.dy + (tk ~/ 2) * 0.05 - 0.025));
        } else if (prog <= 50) {
          at = _ring(size, ((e.startSquare(seat) + prog) % 52).toDouble(), 0.42);
        } else if (prog < Ludo.home) {
          at = _ring(size, start - 0.5, 0.42 - (prog - 50) * 0.065);
        } else {
          at = size.center(Offset(math.cos(seat * 1.57) * 10, math.sin(seat * 1.57) * 10));
        }
        canvas.drawCircle(at + Offset(tk * 1.5, 0), size.width * 0.02, Paint()..color = color);
        canvas.drawCircle(
          at + Offset(tk * 1.5, 0),
          size.width * 0.02,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LudoPainter old) => true;
}

Widget snakesView(GameSession session) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as SnakesAndLadders?;
    final t = Theme.of(context).textTheme;
    if (e == null) return GameFrame(session: s, title: 'Snakes and ladders', child: const SizedBox.shrink());
    return GameFrame(
      session: s,
      title: 'Snakes and ladders',
      scores: {for (var i = 0; i < e.seats; i++) i: e.pos[i]},
      child: Column(
        children: [
          AspectRatio(aspectRatio: 1, child: CustomPaint(painter: _SnakesPainter(e, TapriColors.of(context)))),
          const SizedBox(height: 8),
          Text(e.lastEvent, style: t.bodyMedium),
          if (e.lastDie != null) Text(_dieFaces[e.lastDie!], style: const TextStyle(fontSize: 40)),
          if (s.myTurn)
            FilledButton(style: compactButton, key: const Key('snakes_roll'), onPressed: () => tryMove(context, s, {'a': 'roll'}), child: const Text('Roll')),
        ],
      ),
    );
  },
);

class _SnakesPainter extends CustomPainter {
  final SnakesAndLadders e;
  final TapriColors c;
  _SnakesPainter(this.e, this.c);

  /// Centre of square [n] (1..100), rows alternating direction from the bottom.
  Offset _at(Size size, int n) {
    final cell = size.width / 10;
    final i = n - 1;
    final row = i ~/ 10;
    final col = row.isEven ? i % 10 : 9 - i % 10;
    return Offset(col * cell + cell / 2, size.height - row * cell - cell / 2);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.width / 10;
    for (var n = 1; n <= 100; n++) {
      final p = _at(size, n);
      final rect = Rect.fromCenter(center: p, width: cell, height: cell);
      canvas.drawRect(rect, Paint()..color = (n.isEven ? c.surface : c.ground));
      final tp = TextPainter(
        text: TextSpan(
          text: '$n',
          style: TextStyle(color: c.text2, fontSize: cell * 0.25),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, rect.topLeft + const Offset(2, 1));
    }
    for (final j in SnakesAndLadders.jumps.entries) {
      final up = j.value > j.key;
      canvas.drawLine(
        _at(size, j.key),
        _at(size, j.value),
        Paint()
          ..color = up ? const Color(0xFF8B5A2B) : const Color(0xFF0E8A5A)
          ..strokeWidth = up ? 4 : 6
          ..strokeCap = StrokeCap.round,
      );
    }
    for (var seat = 0; seat < e.seats; seat++) {
      final p = e.pos[seat] == 0 ? Offset(cell * (0.3 + seat * 0.3), size.height + 8) : _at(size, e.pos[seat]);
      canvas.drawCircle(p + Offset(seat * 4.0 - 6, 0), cell * 0.2, Paint()..color = seatColor(seat));
    }
  }

  @override
  bool shouldRepaint(covariant _SnakesPainter old) => true;
}

Widget memoryView(GameSession session) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as MemoryMatch?;
    final c = TapriColors.of(context);
    if (e == null) return GameFrame(session: s, title: 'Memory match', child: const SizedBox.shrink());
    final lp = e.lastPair;
    final showing = lp == null ? <int>{} : {lp.$1, lp.$2};
    return GameFrame(
      session: s,
      title: 'Memory match',
      scores: e.scores,
      child: GridBoard(
        rows: 4,
        cols: 4,
        background: Colors.transparent,
        gap: 6,
        onTap: (i) => tryMove(context, s, {'a': 'flip', 'c': i}),
        cell: (i) {
          final up = e.faceUp(i) || showing.contains(i);
          return Container(
            decoration: BoxDecoration(
              color: up ? c.surface : c.primary,
              borderRadius: BorderRadius.circular(10),
              border: e.owner[i] != null ? Border.all(color: seatColor(e.owner[i]!), width: 3) : null,
            ),
            alignment: Alignment.center,
            child: up ? FittedBox(child: Text(e.cards[i], style: const TextStyle(fontSize: 32))) : null,
          );
        },
      ),
    );
  },
);

/// Hidden fleet: our own phone keeps the fleet; only its hash goes out.
class FleetView extends StatefulWidget {
  final GameSession session;
  const FleetView(this.session, {super.key});
  @override
  State<FleetView> createState() => _FleetViewState();
}

/// Places a fleet for this phone and remembers it in the session's private
/// store, so the automatic answers below use it.
List<List<int>> ensureFleet(GameSession s) {
  final f = s.private['fleet'];
  if (f is List<List<int>>) return f;
  final fleet = HiddenFleet.randomFleet(GameRng.fromString(randomHex()));
  s.private['fleet'] = fleet;
  s.private['salt'] = randomHex();
  return fleet;
}

/// Answers shots at us and reveals the fleet at the end, honestly and
/// without the person having to do anything.
void fleetAutoplay(GameSession s) {
  final e = s.engine;
  if (e is! HiddenFleet || !s.active) return;
  final me = s.mySeat;
  if (e.phase == 'play' && e.turn == me && e.pendingShot != null && s.private['answering'] != e.pendingShot) {
    s.private['answering'] = e.pendingShot;
    final r = HiddenFleet.answerFor(ensureFleet(s), e.shotsAt[me], e.pendingShot!);
    s.play({'a': 'ans', 'r': r});
  }
  if (e.phase == 'reveal' && s.needMySealed && s.private['revealed'] != true) {
    s.private['revealed'] = true;
    s.play({'a': 'reveal', 'ships': ensureFleet(s), 'salt': s.private['salt']});
  }
}

class _FleetViewState extends State<FleetView> {
  @override
  Widget build(BuildContext context) => SessionBuilder(
    session: widget.session,
    builder: (context, s) {
      final e = s.engine as HiddenFleet?;
      final c = TapriColors.of(context);
      final t = Theme.of(context).textTheme;
      if (e == null) return GameFrame(session: s, title: 'Hidden fleet', child: const SizedBox.shrink());
      final me = s.mySeat;
      final fleet = ensureFleet(s);
      final ownCells = fleet.expand((x) => x).toSet();
      Widget mark(String? r, {bool ship = false}) => Container(
        decoration: BoxDecoration(
          color: ship ? c.text2.withValues(alpha: 0.5) : const Color(0xFF2A9DFF).withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(3),
        ),
        alignment: Alignment.center,
        child: r == null
            ? null
            : Text(
                r == 'miss' ? '•' : (r == 'sunk' ? '✖' : '✸'),
                style: TextStyle(color: r == 'miss' ? c.text2 : c.danger, fontWeight: FontWeight.w900),
              ),
      );
      return GameFrame(
        session: s,
        title: 'Hidden fleet',
        scores: {0: e.hits(0), 1: e.hits(1)},
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (e.phase == 'setup') ...[
              Text('Your ships (only you can see them):', style: t.bodyMedium),
              GridBoard(
                rows: 8,
                cols: 8,
                background: Colors.transparent,
                cell: (i) => mark(null, ship: ownCells.contains(i)),
              ),
              Row(
                children: [
                  TextButton(
                    onPressed: s.needMySealed
                        ? () => setState(() {
                            s.private.remove('fleet');
                            ensureFleet(s);
                          })
                        : null,
                    child: const Text('Shuffle ships'),
                  ),
                  const Spacer(),
                  FilledButton(
                    style: compactButton,
                    key: const Key('fleet_ready'),
                    onPressed: s.needMySealed ? () => tryMove(context, s, {'a': 'ready', 'h': commitHash(fleet, s.private['salt'] as String)}) : null,
                    child: const Text('Ready'),
                  ),
                ],
              ),
            ] else ...[
              Text('Their waters: tap to fire', style: t.bodyMedium),
              GridBoard(
                rows: 8,
                cols: 8,
                background: Colors.transparent,
                onTap: e.phase == 'play' && s.myTurn && e.pendingShot == null ? (i) => tryMove(context, s, {'a': 'shot', 'c': i}) : null,
                cell: (i) => mark(e.shotsAt[1 - me][i]),
              ),
              const SizedBox(height: 8),
              Text('Your fleet', style: t.bodyMedium),
              SizedBox(
                height: 140,
                child: GridBoard(
                  rows: 8,
                  cols: 8,
                  background: Colors.transparent,
                  gap: 1,
                  cell: (i) => mark(e.shotsAt[me][i], ship: ownCells.contains(i)),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}
