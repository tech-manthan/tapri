import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../content.dart';
import '../core.dart';
import '../engines/words.dart';
import '../session.dart';
import '../../widgets/common.dart';
import 'frame.dart';

Widget numberGuessView(GameSession session) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as NumberGuess?;
    final t = Theme.of(context).textTheme;
    if (e == null) return GameFrame(session: s, title: 'Guess the number', child: const SizedBox.shrink());
    return GameFrame(
      session: s,
      title: 'Guess the number',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('It\'s between ${e.lo} and ${e.hi}.', style: t.titleMedium, textAlign: TextAlign.center),
          for (final (seat, g, hint) in e.guesses.reversed.take(5)) Text('${s.nameOf(seat)}: $g → $hint', style: t.bodyMedium),
          if (!e.over)
            GameTextInput(
              hint: 'Your guess',
              maxLength: 3,
              enabled: s.myTurn,
              onSend: (v) async {
                final n = int.tryParse(v);
                if (n != null) await tryMove(context, s, {'g': n});
              },
            ),
        ],
      ),
    );
  },
);

Widget hangmanView(GameSession session) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as Hangman?;
    final t = Theme.of(context).textTheme;
    if (e == null) return GameFrame(session: s, title: 'Hangman', child: const SizedBox.shrink());
    return GameFrame(
      session: s,
      title: 'Hangman',
      scores: e.scores,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${e.pick.category} · ${Hangman.maxWrong - e.wrong} wrong guesses left', style: t.bodyMedium, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(e.masked, key: const Key('hangman_word'), style: t.headlineSmall?.copyWith(letterSpacing: 2), textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            alignment: WrapAlignment.center,
            children: [
              for (final l in 'abcdefghijklmnopqrstuvwxyz'.split(''))
                SizedBox(
                  width: 36,
                  height: 36,
                  child: OutlinedButton(
                    key: Key('letter_$l'),
                    style: OutlinedButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(36, 36)),
                    onPressed: s.myTurn && !e.tried.contains(l) ? () => tryMove(context, s, {'a': 'letter', 'l': l}) : null,
                    child: Text(l.toUpperCase()),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          GameTextInput(hint: 'Guess the whole word', maxLength: 40, enabled: s.myTurn, onSend: (w) => tryMove(context, s, {'a': 'word', 'w': w})),
        ],
      ),
    );
  },
);

/// Atlas and Antakshari share a screen: the chain so far and your entry.
Widget chainView(GameSession session, String title, String hint) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as ChainGame?;
    final t = Theme.of(context).textTheme;
    final c = TapriColors.of(context);
    if (e == null) return GameFrame(session: s, title: title, child: const SizedBox.shrink());
    return GameFrame(
      session: s,
      title: title,
      scores: e.scores,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!e.over) Text('Next one starts with  ${e.need.toUpperCase()}', style: t.titleMedium, textAlign: TextAlign.center),
          if (e.out.isNotEmpty) Text('Out: ${e.out.map(s.nameOf).join(', ')}', style: t.bodySmall?.copyWith(color: c.danger)),
          for (final (seat, w) in e.said.reversed.take(6)) Text('${s.nameOf(seat)}: ${s.displayText(w)}', style: t.bodyMedium),
          if (!e.over) ...[
            GameTextInput(hint: hint, enabled: s.myTurn, onSend: (w) => tryMove(context, s, {'a': 'say', 'w': w})),
            TextButton(onPressed: s.myTurn ? () => tryMove(context, s, {'a': 'pass'}) : null, child: const Text("Pass (you're out)")),
          ],
        ],
      ),
    );
  },
);

/// Twenty questions: the thinker keeps the secret on their own phone.
Widget twentyQView(GameSession session) => SessionBuilder(
  session: session,
  builder: (context, s) {
    final e = s.engine as TwentyQuestions?;
    final t = Theme.of(context).textTheme;
    if (e == null) return GameFrame(session: s, title: '20 questions', child: const SizedBox.shrink());
    final thinking = e.thinker == s.mySeat;
    final last = e.log.isEmpty ? null : e.log.last;
    return GameFrame(
      session: s,
      title: '20 questions',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(thinking ? 'You are thinking of something.' : '${s.nameOf(e.thinker)} is thinking of something.', style: t.bodyMedium),
          Text('${TwentyQuestions.limit - e.used} questions left', style: t.bodySmall),
          for (final (seat, kind, text, answer) in e.log.reversed.take(6))
            Text(
              '${s.nameOf(seat)} ${kind == 'guess' ? 'guessed' : 'asked'}: ${s.displayText(text)}${answer == null ? '' : '  →  $answer'}',
              style: t.bodyMedium,
            ),
          if (e.phase == 'secret' && thinking)
            GameTextInput(
              hint: 'Something everyone knows (a thing, an animal, a place)',
              maxLength: 40,
              enabled: s.myTurn,
              onSend: (secret) {
                final salt = randomHex();
                s.private['secret'] = secret;
                s.private['salt'] = salt;
                return tryMove(context, s, {'a': 'secret', 'h': commitHash(secret, salt)});
              },
            ),
          if (e.phase == 'ask' && s.myTurn) ...[
            GameTextInput(hint: 'Ask a yes or no question', enabled: true, onSend: (q) => tryMove(context, s, {'a': 'ask', 'q': q})),
            GameTextInput(hint: 'Or guess the answer', maxLength: 40, enabled: true, onSend: (g) => tryMove(context, s, {'a': 'guess', 'g': g})),
          ],
          if (e.phase == 'answer' && thinking && last != null)
            last.$2 == 'ask'
                ? ChoiceRow(
                    session: s,
                    choices: [
                      ('Yes', {'a': 'ans', 'r': 'yes'}),
                      ('No', {'a': 'ans', 'r': 'no'}),
                      ('Maybe', {'a': 'ans', 'r': 'maybe'}),
                    ],
                  )
                : ChoiceRow(
                    session: s,
                    choices: [
                      ('Right!', {'a': 'judge', 'ok': true}),
                      ('Wrong', {'a': 'judge', 'ok': false}),
                    ],
                  ),
          if (thinking && s.private['secret'] != null) Text('Your secret: ${s.private['secret']}', style: t.bodySmall),
        ],
      ),
    );
  },
);

void twentyQAutoplay(GameSession s) {
  final e = s.engine;
  if (e is! TwentyQuestions || !s.active) return;
  if (e.phase == 'reveal' && e.thinker == s.mySeat && s.private['revealed'] != true && s.private['secret'] != null) {
    s.private['revealed'] = true;
    s.play({'a': 'reveal', 's': s.private['secret'], 'salt': s.private['salt']});
  }
}

/// Two truths and a lie.
class TwoTruthsView extends StatefulWidget {
  final GameSession session;
  const TwoTruthsView(this.session, {super.key});
  @override
  State<TwoTruthsView> createState() => _TwoTruthsViewState();
}

class _TwoTruthsViewState extends State<TwoTruthsView> {
  final _c = [TextEditingController(), TextEditingController(), TextEditingController()];
  int _lie = 2;

  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SessionBuilder(
    session: widget.session,
    builder: (context, s) {
      final e = s.engine as TwoTruths?;
      final t = Theme.of(context).textTheme;
      if (e == null) return GameFrame(session: s, title: 'Two truths and a lie', child: const SizedBox.shrink());
      final telling = e.teller == s.mySeat;
      return GameFrame(
        session: s,
        title: 'Two truths and a lie',
        scores: e.scores,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (e.lastLie != null && e.phase == 'tell' && e.teller > 0) Text('The lie was number ${e.lastLie! + 1}.', style: t.bodyMedium),
            if (e.phase == 'tell' && telling) ...[
              Text('Write two true things about yourself and one lie. Nothing that says who you are or where to find you.', style: t.bodyMedium),
              for (var i = 0; i < 3; i++)
                Row(
                  children: [
                    ChoiceChip(key: Key('tt_lie_$i'), label: const Text('Lie'), selected: _lie == i, onSelected: (_) => setState(() => _lie = i)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        key: Key('tt_$i'),
                        controller: _c[i],
                        maxLength: 120,
                        decoration: InputDecoration(hintText: 'Statement ${i + 1}', counterText: ''),
                      ),
                    ),
                  ],
                ),
              Text('Mark which one is the lie.', style: t.bodySmall),
              FilledButton(
                style: compactButton,
                key: const Key('tt_tell'),
                onPressed: () {
                  final texts = [for (final c in _c) cleanGameText(c.text)];
                  final salt = randomHex();
                  s.private['lie'] = _lie;
                  s.private['salt'] = salt;
                  tryMove(context, s, {'a': 'tell', 's': texts, 'h': commitHash(_lie, salt)});
                },
                child: const Text('Share'),
              ),
            ] else if (e.phase == 'tell')
              Text('${s.nameOf(e.teller)} is writing…', style: t.bodyMedium),
            if (e.phase == 'vote' || e.phase == 'reveal') ...[
              Text(telling ? 'They are guessing your lie.' : 'Which one is the lie?', style: t.titleMedium),
              for (var i = 0; i < e.statements.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: OutlinedButton(
                    style: compactButton,
                    key: Key('tt_vote_$i'),
                    onPressed: s.needMySealed ? () => tryMove(context, s, {'v': i}) : null,
                    child: Text('${i + 1}. ${s.displayText(e.statements[i])}'),
                  ),
                ),
            ],
          ],
        ),
      );
    },
  );
}

void twoTruthsAutoplay(GameSession s) {
  final e = s.engine;
  if (e is! TwoTruths || !s.active) return;
  final key = 'revealed_${e.teller}';
  if (e.phase == 'reveal' && e.teller == s.mySeat && s.private[key] != true && s.private['lie'] != null) {
    s.private[key] = true;
    s.play({'a': 'reveal', 'lie': s.private['lie'], 'salt': s.private['salt']});
  }
}

// --- Draw and guess -------------------------------------------------------

/// Strokes for the current round: lists of points, 0..1000 on each side.
List<List<int>> _strokes(GameSession s) => (s.private['strokes'] ??= <List<int>>[]) as List<List<int>>;

/// What the guessers have said this round.
List<(int, String, bool)> _guesses(GameSession s) => (s.private['guesses'] ??= <(int, String, bool)>[]) as List<(int, String, bool)>;

const drawSeconds = 75;

/// Extras: {"k": "s", "p": [x, y, x, y, ...]} for a stroke (from the drawer),
/// {"k": "c"} to clear, {"k": "g", "t": "..."} for a guess (to the drawer
/// only), {"k": "w", "s": seat, "t": "..."} for a wrong guess the drawer
/// passes on to everyone.
void drawGuessExtra(GameSession s, int seat, Map<String, dynamic> d) {
  final e = s.engine;
  if (e is! DrawGuess || e.phase != 'draw') return;
  switch (d['k']) {
    case 's' when seat == e.drawer:
      final p = d['p'];
      if (p is! List || p.length > 400 || p.length.isOdd) return;
      final pts = <int>[];
      for (final v in p) {
        if (v is! int || v < 0 || v > 1000) return;
        pts.add(v);
      }
      final list = _strokes(s);
      if (list.length < 300) list.add(pts);
    case 'c' when seat == e.drawer:
      _strokes(s).clear();
    case 'g' when e.drawer == s.mySeat && seat != s.mySeat:
      final g = d['t'];
      if (g is! String || g.length > 40 || e.gotIt.contains(seat)) return;
      final word = s.private['word'] as String?;
      if (word != null && normalizeGuess(g) == normalizeGuess(word)) {
        s.play({'a': 'got', 's': seat});
      } else {
        _guesses(s).add((seat, g, false));
        s.sendExtra({'k': 'w', 's': seat, 't': cleanGameText(g, max: 40)});
      }
    case 'w' when seat == e.drawer:
      final who = d['s'], g = d['t'];
      if (who is int && who >= 0 && who < e.seats && g is String && g.length <= 40) _guesses(s).add((who, g, false));
    default:
      return;
  }
  s.refresh();
}

void drawGuessAutoplay(GameSession s) {
  final e = s.engine;
  if (e is! DrawGuess || !s.active) return;
  final roundKey = 'round_${e.round}';
  if (s.private['round'] != roundKey) {
    s.private['round'] = roundKey;
    _strokes(s).clear();
    _guesses(s).clear();
    (s.private['timer'] as Timer?)?.cancel();
    s.private.remove('word');
    s.private.remove('choices');
  }
  if (e.drawer != s.mySeat) return;
  if (e.phase == 'draw' && s.private['timer'] == null) {
    s.private['timer'] = Timer(const Duration(seconds: drawSeconds), () => endDrawRound(s));
  }
  if (e.phase == 'draw' && e.gotIt.length >= e.seats - 1) endDrawRound(s);
}

/// The drawer ends the round by revealing the word.
void endDrawRound(GameSession s) {
  final e = s.engine;
  final word = s.private['word'] as String?;
  if (e is! DrawGuess || e.phase != 'draw' || e.drawer != s.mySeat || word == null || s.private['ending'] == e.round) return;
  s.private['ending'] = e.round;
  (s.private['timer'] as Timer?)?.cancel();
  s.private['timer'] = null;
  s.play({'a': 'done', 'w': word, 'salt': s.private['salt']});
}

class DrawGuessView extends StatefulWidget {
  final GameSession session;
  const DrawGuessView(this.session, {super.key});
  @override
  State<DrawGuessView> createState() => _DrawGuessViewState();
}

class _DrawGuessViewState extends State<DrawGuessView> {
  List<int> _current = [];

  List<String> _choices(GameSession s) {
    final c = s.private['choices'];
    if (c is List<String>) return c;
    final pick = GameRng.fromString(randomHex()).sample(drawingWords, 3);
    s.private['choices'] = pick;
    return pick;
  }

  void _addPoint(Offset p, Size size) {
    final x = (p.dx / size.width * 1000).round().clamp(0, 1000);
    final y = (p.dy / size.height * 1000).round().clamp(0, 1000);
    setState(() => _current = [..._current, x, y]);
    if (_current.length >= 40) _flush();
  }

  void _flush() {
    final s = widget.session;
    if (_current.length < 4) return;
    final pts = _current;
    _strokes(s).add(pts);
    s.sendExtra({'k': 's', 'p': pts});
    // Keep the line joined to the next part of the same stroke.
    _current = pts.sublist(pts.length - 2);
  }

  @override
  Widget build(BuildContext context) => SessionBuilder(
    session: widget.session,
    builder: (context, s) {
      final e = s.engine as DrawGuess?;
      final t = Theme.of(context).textTheme;
      final c = TapriColors.of(context);
      if (e == null) return GameFrame(session: s, title: 'Draw and guess', child: const SizedBox.shrink());
      final drawing = e.drawer == s.mySeat;
      return GameFrame(
        session: s,
        title: 'Draw and guess',
        scores: e.scores,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (e.lastWord != null && e.phase == 'pick') Text('Last word: ${e.lastWord}', style: t.bodyMedium),
            if (e.phase == 'pick' && drawing) ...[
              Text('Pick a word to draw:', style: t.titleMedium),
              Wrap(
                spacing: 8,
                children: [
                  for (final w in _choices(s))
                    FilledButton.tonal(
                      style: compactButton,
                      key: Key('draw_word_$w'),
                      onPressed: () {
                        final salt = randomHex();
                        s.private['word'] = w;
                        s.private['salt'] = salt;
                        tryMove(context, s, {'a': 'pick', 'h': commitHash(w, salt)});
                      },
                      child: Text(w),
                    ),
                ],
              ),
            ] else if (e.phase == 'pick')
              Text('${s.nameOf(e.drawer)} is picking a word…', style: t.bodyMedium),
            if (e.phase == 'draw') ...[
              Text(drawing ? 'Draw: ${s.private['word']}' : '${s.nameOf(e.drawer)} is drawing. Guess it!', style: t.titleMedium),
              AspectRatio(
                aspectRatio: 1,
                child: LayoutBuilder(
                  builder: (context, box) => GestureDetector(
                    onPanStart: drawing ? (d) => setState(() => _current = []) : null,
                    onPanUpdate: drawing ? (d) => _addPoint(d.localPosition, box.biggest) : null,
                    onPanEnd: drawing
                        ? (_) {
                            _flush();
                            setState(() => _current = []);
                          }
                        : null,
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(color: c.border),
                      ),
                      child: CustomPaint(painter: _StrokePainter([..._strokes(s), if (_current.length >= 4) _current])),
                    ),
                  ),
                ),
              ),
              for (final (seat, g, _) in _guesses(s).reversed.take(4)) Text('${s.nameOf(seat)}: ${s.displayText(g)}', style: t.bodySmall),
              if (e.gotIt.isNotEmpty) Text('Got it: ${e.gotIt.map(s.nameOf).join(', ')}', style: t.bodyMedium?.copyWith(color: c.online)),
              if (drawing)
                Row(
                  children: [
                    TextButton(
                      onPressed: () {
                        _strokes(s).clear();
                        s.sendExtra({'k': 'c'});
                        setState(() {});
                      },
                      child: const Text('Clear'),
                    ),
                    const Spacer(),
                    TextButton(onPressed: () => endDrawRound(s), child: const Text('End round')),
                  ],
                )
              else if (!e.gotIt.contains(s.mySeat))
                GameTextInput(
                  hint: 'Your guess',
                  maxLength: 40,
                  enabled: true,
                  onSend: (g) async {
                    _guesses(s).add((s.mySeat, g, false));
                    await s.sendExtra({'k': 'g', 't': g}, toSeats: [e.drawer]);
                    setState(() {});
                  },
                ),
            ],
          ],
        ),
      );
    },
  );
}

class _StrokePainter extends CustomPainter {
  final List<List<int>> strokes;
  _StrokePainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    for (final s in strokes) {
      final pts = [for (var i = 0; i + 1 < s.length; i += 2) Offset(s[i] / 1000 * size.width, s[i + 1] / 1000 * size.height)];
      canvas.drawPoints(ui.PointMode.polygon, pts, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _StrokePainter old) => true;
}
