import 'dart:math' as math;

import 'package:flame/game.dart';
import 'package:material_ui/material_ui.dart';

import '../engines/carrom.dart';
import '../session.dart';
import '../../widgets/common.dart';
import 'frame.dart';

/// Draws the carrom board with Flame and plays each shot back with the same
/// physics the rules used, two steps a frame.
class CarromBoardGame extends FlameGame {
  final CarromFlick engine;
  List<Disc> _shown;
  List<Disc>? _anim;
  int _played = 0;
  double aimX = 500;
  int seatView;

  CarromBoardGame(this.engine, this.seatView) : _shown = [for (final c in engine.coins) c.copy()];

  @override
  Color backgroundColor() => const Color(0x00000000);

  /// Start playing back any shot we haven't shown yet.
  void sync() {
    if (engine.shots == _played) return;
    _played = engine.shots;
    final before = engine.beforeLastShot;
    final shot = engine.lastShot;
    if (before == null || shot == null) {
      _shown = [for (final c in engine.coins) c.copy()];
      return;
    }
    _anim = engine.shotDiscs(shot['seat'] as int, shot, from: before);
  }

  @override
  void update(double dt) {
    super.update(dt);
    final a = _anim;
    if (a == null) return;
    var moving = true;
    for (var i = 0; i < 2 && moving; i++) {
      moving = CarromPhysics.step(a);
    }
    _shown = a;
    if (!moving) {
      _anim = null;
      // Settle on the rules' own result, which is the same board.
      _shown = [for (final c in engine.coins) c.copy()];
    }
  }

  Offset _p(double x, double y, double scale) {
    // Each player sees their own baseline at the bottom.
    final fx = seatView == 1 ? CarromPhysics.size - x : x;
    final fy = seatView == 1 ? CarromPhysics.size - y : y;
    return Offset(fx * scale, fy * scale);
  }

  @override
  void render(Canvas canvas) {
    super.render(canvas);
    final scale = size.x / CarromPhysics.size;
    canvas.drawRect(Rect.fromLTWH(0, 0, size.x, size.y), Paint()..color = const Color(0xFFE9C893));
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.x, size.y),
      Paint()
        ..color = const Color(0xFF6B3E1E)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8,
    );
    for (final (px, py) in CarromPhysics.pockets) {
      canvas.drawCircle(_p(px, py, scale), CarromPhysics.pocketR * scale * 0.8, Paint()..color = const Color(0xFF2B1A0E));
    }
    canvas.drawCircle(
      _p(500, 500, scale),
      110 * scale,
      Paint()
        ..color = const Color(0xFF8B5A2B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (final y in const [150.0, 850.0]) {
      canvas.drawLine(
        _p(200, y, scale),
        _p(800, y, scale),
        Paint()
          ..color = const Color(0xFF8B5A2B)
          ..strokeWidth = 2,
      );
    }
    for (final d in _shown) {
      if (d.pocketed) continue;
      final color = switch (d.kind) {
        'w' => const Color(0xFFF7F2E7),
        'b' => const Color(0xFF2B2B2B),
        'q' => const Color(0xFFD2353B),
        _ => const Color(0xFF5B3DF5),
      };
      canvas.drawCircle(_p(d.x, d.y, scale), d.r * scale, Paint()..color = color);
      canvas.drawCircle(
        _p(d.x, d.y, scale),
        d.r * scale,
        Paint()
          ..color = const Color(0x66000000)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
    if (_anim == null) {
      canvas.drawCircle(_p(aimX, CarromFlick.baseline(seatView), scale), CarromPhysics.strikerR * scale, Paint()..color = const Color(0x885B3DF5));
    }
  }
}

class CarromView extends StatefulWidget {
  final GameSession session;
  const CarromView(this.session, {super.key});
  @override
  State<CarromView> createState() => _CarromViewState();
}

class _CarromViewState extends State<CarromView> {
  CarromBoardGame? _game;
  double _x = 500, _angle = 0, _power = 50;

  @override
  Widget build(BuildContext context) => SessionBuilder(
    session: widget.session,
    builder: (context, s) {
      final e = s.engine as CarromFlick?;
      final t = Theme.of(context).textTheme;
      if (e == null) return GameFrame(session: s, title: 'Carrom flick', child: const SizedBox.shrink());
      final game = _game ??= CarromBoardGame(e, s.mySeat);
      game.aimX = s.mySeat == 0 ? _x : 1000 - _x;
      game.sync();
      return GameFrame(
        session: s,
        title: 'Carrom flick',
        scores: {0: e.scores[0], 1: e.scores[1]},
        child: Column(
          children: [
            Text(s.mySeat == 0 ? 'You play the white coins.' : 'You play the black coins.', style: t.bodySmall),
            AspectRatio(aspectRatio: 1, child: GameWidget(game: game)),
            Text(e.lastEvent, style: t.bodyMedium),
            if (s.myTurn) ...[
              Row(
                children: [
                  const Text('Place'),
                  Expanded(
                    child: Slider(min: 200, max: 800, value: _x, onChanged: (v) => setState(() => _x = v)),
                  ),
                ],
              ),
              Row(
                children: [
                  const Text('Aim'),
                  Expanded(
                    child: Slider(min: -75, max: 75, value: _angle, onChanged: (v) => setState(() => _angle = v)),
                  ),
                ],
              ),
              Row(
                children: [
                  const Text('Power'),
                  Expanded(
                    child: Slider(min: 5, max: 100, value: _power, onChanged: (v) => setState(() => _power = v)),
                  ),
                ],
              ),
              FilledButton(
                style: compactButton,
                key: const Key('carrom_shoot'),
                onPressed: () {
                  final rad = _angle * math.pi / 180;
                  // Straight ahead is "up" for whoever is shooting.
                  final forward = s.mySeat == 0 ? -1 : 1;
                  final side = s.mySeat == 0 ? 1 : -1;
                  final realX = s.mySeat == 0 ? _x.round() : 1000 - _x.round();
                  tryMove(context, s, {
                    'x': realX.clamp(200, 800),
                    'dx': (math.sin(rad) * 1000 * side).round(),
                    'dy': (math.cos(rad) * 1000 * forward).round(),
                    'p': _power.round(),
                  });
                },
                child: const Text('Flick'),
              ),
            ],
          ],
        ),
      );
    },
  );
}
