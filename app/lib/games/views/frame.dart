import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../core.dart';
import '../../widgets/common.dart';
import '../session.dart';

/// Seat colours, used for pieces and score chips.
const seatColors = [
  Color(0xFF5B3DF5),
  Color(0xFFFF8A2A),
  Color(0xFF0E8A5A),
  Color(0xFFD2353B),
  Color(0xFF2A9DFF),
  Color(0xFF9B59B6),
  Color(0xFF16A085),
  Color(0xFFE67E22),
  Color(0xFF34495E),
  Color(0xFFC0392B),
];

Color seatColor(int seat) => seatColors[seat % seatColors.length];

/// Rebuilds when the session changes.
class SessionBuilder extends StatelessWidget {
  final GameSession session;
  final Widget Function(BuildContext context, GameSession s) builder;
  const SessionBuilder({super.key, required this.session, required this.builder});

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: session, builder: (c, _) => builder(c, session));
}

/// The line under a game's title: whose turn it is, or how it ended.
String statusLine(GameSession s) {
  switch (s.phase) {
    case SessionPhase.invited:
      return 'You were invited to play.';
    case SessionPhase.waiting:
      return s.isHost ? 'Waiting for them to say yes…' : 'Waiting for the game to start…';
    case SessionPhase.seeding:
      return 'Starting…';
    case SessionPhase.over:
      final r = s.result;
      if (s.endLine.isNotEmpty && (r == null || s.forfeit)) return s.endLine;
      if (r == null) return 'Game over.';
      if (r.draw) return "It's a draw. ${r.summary}";
      if (r.winners.isEmpty) return r.summary;
      final who = r.winners.map(s.nameOf).join(' and ');
      return '${who == 'You' ? 'You win!' : '$who won.'} ${r.summary}';
    case SessionPhase.playing:
      final e = s.engine!;
      if (s.needMySealed) return 'Your pick: the others will see it once everyone has chosen.';
      if (e.sealedSeats.isNotEmpty) return 'Waiting for ${e.sealedSeats.where((x) => x != s.mySeat).map(s.nameOf).join(', ')}…';
      if (s.myTurn) return 'Your turn.';
      final t = e.turn;
      return t == null ? '' : "${s.nameOf(t)}'s turn.";
  }
}

/// The shell every game screen sits in: title, status, scores, the board and
/// a button to leave.
class GameFrame extends StatelessWidget {
  final GameSession session;
  final String title;
  final Widget child;
  final Map<int, int>? scores;
  const GameFrame({super.key, required this.session, required this.title, required this.child, this.scores});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final s = session;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: t.titleLarge)),
            if (s.active)
              TextButton(key: const Key('game_quit'), onPressed: s.quit, child: const Text('Leave game'))
            else
              TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Close')),
          ],
        ),
        Text(
          statusLine(s),
          key: const Key('game_status'),
          style: t.bodyMedium?.copyWith(color: s.myTurn || s.needMySealed ? c.primary : c.text2),
        ),
        if (s.othersAway) Text('They seem to be away. You can leave the game.', style: t.bodySmall?.copyWith(color: c.danger)),
        if (scores != null && scores!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final e in scores!.entries)
                Chip(
                  avatar: CircleAvatar(backgroundColor: seatColor(e.key), radius: 6),
                  label: Text('${s.nameOf(e.key)}: ${e.value}'),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        child,
      ],
    );
  }
}

/// A square grid that fits the width it's given.
class GridBoard extends StatelessWidget {
  final int rows, cols;
  final Widget Function(int index) cell;
  final void Function(int index)? onTap;
  final Color? background;
  final double gap;
  const GridBoard({super.key, required this.rows, required this.cols, required this.cell, this.onTap, this.background, this.gap = 2});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    return AspectRatio(
      aspectRatio: cols / rows,
      child: Container(
        color: background ?? c.border,
        padding: EdgeInsets.all(gap),
        child: Column(
          children: [
            for (var r = 0; r < rows; r++)
              Expanded(
                child: Row(
                  children: [
                    for (var col = 0; col < cols; col++)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.all(gap / 2),
                          child: GestureDetector(
                            key: Key('cell_${r * cols + col}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: onTap == null ? null : () => onTap!(r * cols + col),
                            child: cell(r * cols + col),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A round piece in a seat's colour.
class Stone extends StatelessWidget {
  final int? seat;
  final bool highlight;
  final String? label;
  const Stone({super.key, this.seat, this.highlight = false, this.label});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    return Container(
      decoration: BoxDecoration(color: c.ground, borderRadius: BorderRadius.circular(4)),
      padding: const EdgeInsets.all(3),
      child: seat == null
          ? (highlight
                ? Center(
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: c.primary.withValues(alpha: 0.4), shape: BoxShape.circle),
                    ),
                  )
                : null)
          : Container(
              decoration: BoxDecoration(
                color: seatColor(seat!),
                shape: BoxShape.circle,
                border: highlight ? Border.all(color: c.ink, width: 2) : null,
              ),
              alignment: Alignment.center,
              child: label == null
                  ? null
                  : Text(
                      label!,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                    ),
            ),
    );
  }
}

/// Plays a move and shows why if it isn't allowed.
Future<void> tryMove(BuildContext context, GameSession s, Map<String, dynamic> mv) async {
  // Typed text in a game goes through the same filter as chat messages.
  String? refused;
  for (final v in mv.values) {
    for (final text in v is List ? v.whereType<String>() : [if (v is String) v]) {
      refused ??= s.refuseText(text);
    }
  }
  final why = refused ?? await s.play(mv);
  if (why != null && context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(why), behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2)));
  }
}

/// A big row of choice buttons for sealed rounds.
class ChoiceRow extends StatelessWidget {
  final List<(String label, Map<String, dynamic> move)> choices;
  final GameSession session;
  const ChoiceRow({super.key, required this.choices, required this.session});

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    alignment: WrapAlignment.center,
    children: [
      for (final (label, mv) in choices)
        FilledButton.tonal(
          style: compactButton,
          key: Key('choice_$label'),
          onPressed: session.needMySealed || session.myTurn ? () => tryMove(context, session, mv) : null,
          child: Text(label, style: const TextStyle(fontSize: 18)),
        ),
    ],
  );
}

/// A text box and a button, for games where you type.
class GameTextInput extends StatefulWidget {
  final String hint;
  final bool enabled;
  final int maxLength;
  final Future<void> Function(String text) onSend;
  const GameTextInput({super.key, required this.hint, required this.enabled, required this.onSend, this.maxLength = 120});

  @override
  State<GameTextInput> createState() => _GameTextInputState();
}

class _GameTextInputState extends State<GameTextInput> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final t = cleanGameText(_c.text, max: widget.maxLength);
    if (t.isEmpty) return;
    await widget.onSend(t);
    _c.clear();
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: TextField(
          key: const Key('game_text'),
          controller: _c,
          enabled: widget.enabled,
          maxLength: widget.maxLength,
          decoration: InputDecoration(hintText: widget.hint, counterText: ''),
          onSubmitted: (_) => _go(),
        ),
      ),
      const SizedBox(width: 8),
      IconButton.filled(key: const Key('game_send'), onPressed: widget.enabled ? _go : null, icon: const Icon(Icons.send)),
    ],
  );
}
