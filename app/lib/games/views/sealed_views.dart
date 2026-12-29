import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../engines/sealed.dart';
import '../engines/words.dart';
import '../session.dart';
import 'frame.dart';

const _rpsEmoji = {'r': '✊', 'p': '✋', 's': '✌️'};

Widget rpsView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as RockPaperScissors?;
        final t = Theme.of(context).textTheme;
        if (e == null) return GameFrame(session: s, title: 'Rock paper scissors', child: const SizedBox.shrink());
        final last = e.history.isEmpty ? null : e.history.last;
        return GameFrame(
          session: s,
          title: 'Rock paper scissors',
          scores: {0: e.wins[0], 1: e.wins[1]},
          child: Column(children: [
            if (last != null)
              Text('${s.nameOf(0)} ${_rpsEmoji[last.$1]}  vs  ${_rpsEmoji[last.$2]} ${s.nameOf(1)}', style: t.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            ChoiceRow(session: s, choices: [
              ('✊ Rock', {'h': 'r'}),
              ('✋ Paper', {'h': 'p'}),
              ('✌️ Scissors', {'h': 's'}),
            ]),
          ]),
        );
      },
    );

Widget handCricketView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as HandCricket?;
        final t = Theme.of(context).textTheme;
        if (e == null) return GameFrame(session: s, title: 'Hand cricket', child: const SizedBox.shrink());
        final batting = e.batter == s.mySeat;
        return GameFrame(
          session: s,
          title: 'Hand cricket',
          scores: {0: e.runs[0], 1: e.runs[1]},
          child: Column(children: [
            if (!e.over)
              Text(
                '${batting ? 'You are batting' : 'You are bowling'} · ball ${e.ball + 1} of ${HandCricket.balls}${e.innings == 1 ? ' · target ${e.target}' : ''}',
                style: t.bodyLarge,
                textAlign: TextAlign.center,
              ),
            if (e.lastBalls.isNotEmpty)
              Text('Last ball: bat ${e.lastBalls.last.$1}, bowl ${e.lastBalls.last.$2}', style: t.bodyMedium, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            ChoiceRow(session: s, choices: [for (var n = 1; n <= 6; n++) ('$n', {'n': n})]),
          ]),
        );
      },
    );

Widget quizView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as Quiz?;
        final t = Theme.of(context).textTheme;
        if (e == null) return GameFrame(session: s, title: 'Quick quiz', child: const SizedBox.shrink());
        final q = e.question;
        final lastQ = e.round > 0 ? e.questions[e.round - 1] : null;
        return GameFrame(
          session: s,
          title: 'Quick quiz',
          scores: e.scores,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (lastQ != null)
              Text('Last answer: ${lastQ.options[lastQ.answer]}', style: t.bodyMedium?.copyWith(color: TapriColors.of(context).online)),
            if (!e.over) ...[
              Text('Question ${e.round + 1} of ${e.rounds}', style: t.labelLarge),
              const SizedBox(height: 4),
              Text(q.q, style: t.titleMedium),
              const SizedBox(height: 8),
              for (var i = 0; i < 4; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: OutlinedButton(
                    key: Key('quiz_$i'),
                    onPressed: s.needMySealed ? () => tryMove(context, s, {'o': i}) : null,
                    child: Text(q.options[i]),
                  ),
                ),
              Text('You have 20 seconds.', style: t.bodySmall),
            ],
          ]),
        );
      },
    );

Widget emojiMovieView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as EmojiMovie?;
        final t = Theme.of(context).textTheme;
        if (e == null) return GameFrame(session: s, title: 'Emoji movie', child: const SizedBox.shrink());
        final last = e.history.isEmpty ? null : e.history.last;
        final lastClue = e.round > 0 ? e.clues[e.round - 1] : null;
        return GameFrame(
          session: s,
          title: 'Emoji movie',
          scores: e.scores,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (last != null && lastClue != null) ...[
              Text('It was ${lastClue.answers.first}.', style: t.bodyMedium),
              for (final entry in last.entries)
                Text('${s.nameOf(entry.key)}: ${s.displayText(entry.value['g'] as String)} ${EmojiMovie.right(lastClue, entry.value['g'] as String) ? '✅' : '❌'}',
                    style: t.bodySmall),
              const Divider(),
            ],
            if (!e.over) ...[
              Text('Movie ${e.round + 1} of ${e.rounds}', style: t.labelLarge),
              Center(child: Text(e.clue.clue, style: const TextStyle(fontSize: 48))),
              GameTextInput(hint: 'Which movie?', maxLength: 40, enabled: s.needMySealed, onSend: (g) => tryMove(context, s, {'g': g})),
            ],
          ]),
        );
      },
    );

Widget wouldYouRatherView(GameSession session) => SessionBuilder(
      session: session,
      builder: (context, s) {
        final e = s.engine as WouldYouRather?;
        final t = Theme.of(context).textTheme;
        if (e == null) return GameFrame(session: s, title: 'Would you rather', child: const SizedBox.shrink());
        final last = e.history.isEmpty ? null : e.history.last;
        final lastP = e.round > 0 ? e.prompts[e.round - 1] : null;
        return GameFrame(
          session: s,
          title: 'Would you rather',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (last != null && lastP != null)
              Text(
                [for (final en in last.entries) '${s.nameOf(en.key)}: ${en.value['o'] == 0 ? lastP.$1 : lastP.$2}'].join('\n'),
                style: t.bodyMedium,
              ),
            if (!e.over) ...[
              const SizedBox(height: 8),
              Text('Would you rather…', style: t.titleMedium),
              const SizedBox(height: 8),
              for (final (i, label) in [(0, e.prompt.$1), (1, e.prompt.$2)])
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: FilledButton.tonal(
                    key: Key('wyr_$i'),
                    onPressed: s.needMySealed ? () => tryMove(context, s, {'o': i}) : null,
                    child: Text(label),
                  ),
                ),
            ],
          ]),
        );
      },
    );
