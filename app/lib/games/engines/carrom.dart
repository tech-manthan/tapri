import 'dart:math' as math;

import '../core.dart';

/// One disc on the carrom board.
class Disc {
  /// 'w' (seat 0), 'b' (seat 1), 'q' (queen) or 's' (striker).
  final String kind;
  double x, y, vx = 0, vy = 0;
  final double r, mass;
  bool pocketed = false;
  Disc(this.kind, this.x, this.y, this.r, this.mass);
  Disc copy() => Disc(kind, x, y, r, mass)
    ..vx = vx
    ..vy = vy
    ..pocketed = pocketed;
}

/// The carrom physics. Plain +, -, *, / and sqrt on doubles only, stepped at
/// a fixed rate, so every phone that runs a shot ends with exactly the same
/// board. That is what lets both phones agree on a shot without a server.
class CarromPhysics {
  static const size = 1000.0;
  static const coinR = 22.0;
  static const strikerR = 30.0;
  static const pocketR = 62.0;
  static const friction = 0.985;
  static const wallBounce = 0.85;
  static const maxSteps = 1500;
  static const stopSpeed = 0.05;
  static const pockets = [(0.0, 0.0), (size, 0.0), (0.0, size), (size, size)];

  /// Advances every moving disc one step. Returns whether anything moves.
  static bool step(List<Disc> discs) {
    for (final d in discs) {
      if (d.pocketed) continue;
      d.x += d.vx;
      d.y += d.vy;
      d.vx *= friction;
      d.vy *= friction;
      if (d.x - d.r < 0) {
        d.x = d.r;
        d.vx = -d.vx * wallBounce;
      } else if (d.x + d.r > size) {
        d.x = size - d.r;
        d.vx = -d.vx * wallBounce;
      }
      if (d.y - d.r < 0) {
        d.y = d.r;
        d.vy = -d.vy * wallBounce;
      } else if (d.y + d.r > size) {
        d.y = size - d.r;
        d.vy = -d.vy * wallBounce;
      }
      for (final (px, py) in pockets) {
        final dx = d.x - px, dy = d.y - py;
        if (dx * dx + dy * dy < pocketR * pocketR) {
          d.pocketed = true;
          d.vx = 0;
          d.vy = 0;
        }
      }
    }
    for (var i = 0; i < discs.length; i++) {
      final a = discs[i];
      if (a.pocketed) continue;
      for (var j = i + 1; j < discs.length; j++) {
        final b = discs[j];
        if (b.pocketed) continue;
        final dx = b.x - a.x, dy = b.y - a.y;
        final dist2 = dx * dx + dy * dy;
        final minD = a.r + b.r;
        if (dist2 >= minD * minD || dist2 == 0) continue;
        final dist = math.sqrt(dist2);
        final nx = dx / dist, ny = dy / dist;
        // Push them apart, then swap the speed along the line between them.
        final overlap = (minD - dist) / 2;
        a.x -= nx * overlap;
        a.y -= ny * overlap;
        b.x += nx * overlap;
        b.y += ny * overlap;
        final rel = (a.vx - b.vx) * nx + (a.vy - b.vy) * ny;
        if (rel <= 0) continue;
        final k = 2 * rel / (a.mass + b.mass);
        a.vx -= k * b.mass * nx;
        a.vy -= k * b.mass * ny;
        b.vx += k * a.mass * nx;
        b.vy += k * a.mass * ny;
      }
    }
    var moving = false;
    for (final d in discs) {
      if (d.pocketed) continue;
      if (d.vx * d.vx + d.vy * d.vy < stopSpeed * stopSpeed) {
        d.vx = 0;
        d.vy = 0;
      } else {
        moving = true;
      }
    }
    return moving;
  }

  /// Runs a shot to the end. [frames] collects positions for the screen.
  static void run(List<Disc> discs, {void Function(List<Disc>)? frame}) {
    for (var i = 0; i < maxSteps; i++) {
      final moving = step(discs);
      frame?.call(discs);
      if (!moving) return;
    }
    for (final d in discs) {
      d.vx = 0;
      d.vy = 0;
    }
  }
}

/// Carrom flick for two: three white coins (seat 0), three black (seat 1)
/// and the queen. Move: {"x": 200..800, "dx": -1000..1000, "dy": -1000..1000,
/// "p": 1..100}, where the striker sits on your baseline at x and is flicked
/// in the direction (dx, dy) with power p. Your own coin scores 1, the queen
/// 3 for whoever pockets it, and pocketing the striker costs a point. Pocket
/// your own coin or the queen to shoot again. Ends when the coins are gone or
/// after 30 shots.
class CarromFlick extends GameEngine {
  static const maxShots = 30;
  final List<Disc> coins = [];
  final List<int> scores = [0, 0];
  int _turn = 0;
  int shots = 0;

  /// The last shot, so the screen can play it back.
  Map<String, dynamic>? lastShot;
  List<Disc>? beforeLastShot;
  String lastEvent = '';
  GameResult? _result;

  CarromFlick(super.seats, super.rng) {
    coins.add(Disc('q', 500, 500, CarromPhysics.coinR, 1));
    const ring = [(544.0, 500.0), (522.0, 538.105), (478.0, 538.105), (456.0, 500.0), (478.0, 461.895), (522.0, 461.895)];
    for (var i = 0; i < ring.length; i++) {
      coins.add(Disc(i.isEven ? 'w' : 'b', ring[i].$1, ring[i].$2, CarromPhysics.coinR, 1));
    }
  }

  static double baseline(int seat) => seat == 0 ? 850 : 150;

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    final x = mvInt(mv, 'x', min: 200, max: 800);
    final dx = mvInt(mv, 'dx', min: -1000, max: 1000);
    final dy = mvInt(mv, 'dy', min: -1000, max: 1000);
    final p = mvInt(mv, 'p', min: 1, max: 100);
    if (x == null || dx == null || dy == null || p == null || (dx == 0 && dy == 0)) return 'Aim and flick.';
    final y = baseline(seat);
    for (final c in coins) {
      if (c.pocketed) continue;
      final ddx = c.x - x, ddy = c.y - y;
      final m = c.r + CarromPhysics.strikerR;
      if (ddx * ddx + ddy * ddy < m * m) return 'The striker would sit on a coin. Move it along.';
    }
    return null;
  }

  /// Builds the discs for a shot, so the screen can animate the same thing.
  List<Disc> shotDiscs(int seat, Map<String, dynamic> mv, {List<Disc>? from}) {
    final discs = [for (final c in from ?? coins) c.copy()];
    final dx = (mv['dx'] as int).toDouble(), dy = (mv['dy'] as int).toDouble();
    final len = math.sqrt(dx * dx + dy * dy);
    final speed = (mv['p'] as int) * 0.3;
    discs.add(Disc('s', (mv['x'] as int).toDouble(), baseline(seat), CarromPhysics.strikerR, 1.5)
      ..vx = dx / len * speed
      ..vy = dy / len * speed);
    return discs;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    beforeLastShot = [for (final c in coins) c.copy()];
    lastShot = {...mv, 'seat': seat};
    final discs = shotDiscs(seat, mv);
    CarromPhysics.run(discs);
    final striker = discs.removeLast();
    var again = false;
    final events = <String>[];
    final mine = seat == 0 ? 'w' : 'b';
    for (var i = 0; i < coins.length; i++) {
      final was = coins[i].pocketed;
      coins[i]
        ..x = discs[i].x
        ..y = discs[i].y
        ..pocketed = discs[i].pocketed;
      if (!was && discs[i].pocketed) {
        switch (discs[i].kind) {
          case 'q':
            scores[seat] += 3;
            again = true;
            events.add('the queen');
          case final k when k == mine:
            scores[seat] += 1;
            again = true;
            events.add('a coin');
          default:
            scores[1 - seat] += 1;
            events.add("one of theirs");
        }
      }
    }
    if (striker.pocketed) {
      scores[seat] = math.max(0, scores[seat] - 1);
      again = false;
      events.add('the striker (foul)');
    }
    lastEvent = events.isEmpty ? 'Nothing went in.' : 'Pocketed ${events.join(', ')}.';
    shots++;
    if (coins.every((c) => c.pocketed) || shots >= maxShots) {
      _result = byScore({0: scores[0], 1: scores[1]}, (w, d) => d ? 'Level on points: a draw.' : 'Most points wins.');
      return;
    }
    if (!again) _turn = 1 - seat;
  }
}
