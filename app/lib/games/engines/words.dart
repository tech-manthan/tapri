import '../content.dart';
import '../core.dart';

/// Shared bits for games where seats take turns in a circle.
mixin Rotating on GameEngine {
  late final Set<int> out = {};
  int nextAlive(int from) {
    for (var i = 1; i <= seats; i++) {
      final s = (from + i) % seats;
      if (!out.contains(s)) return s;
    }
    return from;
  }
}

/// Guess the number from 1 to 100. Seats take turns: {"g": 1..100}; the
/// game says higher or lower.
class NumberGuess extends GameEngine {
  late final int secret = rng.nextInt(100) + 1;
  int lo = 1, hi = 100;
  int _turn = 0;
  final List<(int, int, String)> guesses = [];
  GameResult? _result;

  NumberGuess(super.seats, super.rng) {
    secret; // draw it now so every phone draws in the same order
  }

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    if (mvInt(mv, 'g', min: 1, max: 100) == null) return 'Guess a number from 1 to 100.';
    return null;
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    final g = mv['g'] as int;
    if (g == secret) {
      guesses.add((seat, g, 'right'));
      _result = GameResult(winners: [seat], summary: 'The number was $secret.');
      return;
    }
    final hint = g < secret ? 'higher' : 'lower';
    if (g < secret && g >= lo) lo = g + 1;
    if (g > secret && g <= hi) hi = g - 1;
    guesses.add((seat, g, hint));
    _turn = (seat + 1) % seats;
  }
}

/// Hangman for 2 to 10, guessing together. Seats take turns: {"a":
/// "letter", "l": "a"} or {"a": "word", "w": "..."}. A right letter scores
/// one point per time it appears and keeps the turn; the right word scores 5.
/// Seven wrong guesses and the word wins.
class Hangman extends GameEngine {
  static const maxWrong = 7;
  late final HangmanWord pick = hangmanWords[rng.nextInt(hangmanWords.length)];
  final Set<String> tried = {};
  int wrong = 0;
  late final Map<int, int> scores = {for (var s = 0; s < seats; s++) s: 0};
  int _turn = 0;
  GameResult? _result;

  Hangman(super.seats, super.rng) {
    pick;
  }

  String get word => pick.word;

  bool get solved => word.split('').where((c) => c != ' ').every(tried.contains);

  /// The word with unknown letters as underscores.
  String get masked => word.split('').map((c) => c == ' ' || tried.contains(c) ? c : '_').join(' ');

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  static final _letter = RegExp(r'^[a-z]$');

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    switch (mvAction(mv)) {
      case 'letter':
        final l = mvStr(mv, 'l', maxLen: 1);
        if (l == null || !_letter.hasMatch(l)) return 'Pick a letter.';
        if (tried.contains(l)) return 'That letter was tried.';
        return null;
      case 'word':
        final w = mvStr(mv, 'w', maxLen: 40);
        if (w == null || w.trim().isEmpty) return 'Type the word.';
        return null;
    }
    return 'Pick a letter or guess the word.';
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    if (mv['a'] == 'letter') {
      final l = mv['l'] as String;
      tried.add(l);
      final n = word.split('').where((c) => c == l).length;
      if (n > 0) {
        scores[seat] = scores[seat]! + n;
        if (solved) _end();
        return;
      }
      wrong++;
    } else {
      if (normalizeGuess(mv['w'] as String) == normalizeGuess(word)) {
        scores[seat] = scores[seat]! + 5;
        tried.addAll(word.split(''));
        _end();
        return;
      }
      wrong++;
    }
    if (wrong >= maxWrong) {
      tried.addAll(word.split(''));
      _result = GameResult(scores: Map.of(scores), summary: 'Out of guesses. The word was "$word".');
      return;
    }
    _turn = (seat + 1) % seats;
  }

  void _end() => _result = byScore(scores, (w, d) => 'The word was "$word".');
}

/// A turn game where each player adds an entry starting with the last
/// letter of the one before, and passing knocks you out.
abstract class ChainGame extends GameEngine with Rotating {
  int _turn = 0;
  late String need = goodStartLetters[rng.nextInt(goodStartLetters.length)];
  final List<(int, String)> said = [];
  late final Map<int, int> scores = {for (var s = 0; s < seats; s++) s: 0};
  GameResult? _result;
  final int maxEntries;

  ChainGame(super.seats, super.rng, {this.maxEntries = 60}) {
    need;
  }

  @override
  int? get turn => _result == null ? _turn : null;

  @override
  GameResult? get result => _result;

  /// Why [entry] doesn't count, or null.
  String? entryProblem(String entry);

  /// The letter the next entry must start with.
  String lastLetter(String entry) {
    final letters = entry.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    return letters.isEmpty ? need : letters[letters.length - 1];
  }

  String firstLetter(String entry) {
    final letters = entry.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    return letters.isEmpty ? '' : letters[0];
  }

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != _turn) return "It's not your turn.";
    if (mvAction(mv) == 'pass') return null;
    final w = mvStr(mv, 'w', maxLen: 120);
    if (mvAction(mv) != 'say' || w == null) return 'Say something or pass.';
    if (firstLetter(w) != need) return 'It has to start with "${need.toUpperCase()}".';
    return entryProblem(w);
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    if (mv['a'] == 'pass') {
      out.add(seat);
    } else {
      final w = mv['w'] as String;
      said.add((seat, w));
      scores[seat] = scores[seat]! + 1;
      need = lastLetter(w);
    }
    final alive = seats - out.length;
    if (alive <= 1 || said.length >= maxEntries) {
      if (alive == 1) {
        final winner = Iterable.generate(seats).firstWhere((s) => !out.contains(s));
        _result = GameResult(winners: [winner], scores: Map.of(scores), summary: 'Last one standing.');
      } else {
        _result = byScore(scores, (w, d) => d ? 'Even: a draw.' : 'Most entries wins.');
      }
      return;
    }
    _turn = nextAlive(seat);
  }
}

/// Atlas: name a place starting with the last letter of the one before.
class Atlas extends ChainGame {
  static final _places = {for (final p in atlasPlaces) _key(p)};
  static String _key(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');

  Atlas(super.seats, super.rng);

  static bool known(String place) => _places.contains(_key(place));

  @override
  String? entryProblem(String entry) {
    final k = _key(entry);
    if (!_places.contains(k)) return "That isn't on Tapri's list of places.";
    if (said.any((s) => _key(s.$2) == k)) return 'Someone already said that.';
    return null;
  }
}

/// Antakshari: sing (type) a line of a song that starts with the last
/// letter of the line before. Lines are 8 to 120 characters.
class Antakshari extends ChainGame {
  Antakshari(super.seats, super.rng) : super(maxEntries: 30);

  @override
  String? entryProblem(String entry) {
    final t = cleanGameText(entry);
    if (t.length < 8) return 'Type a bit more of the line.';
    if (said.any((s) => normalizeGuess(s.$2) == normalizeGuess(t))) return 'That line was already sung.';
    return null;
  }
}

/// Twenty questions. One seat (picked by the seed) thinks of something and
/// commits to it: {"a": "secret", "h": hash}. The others take turns to ask
/// {"a": "ask", "q": "..."} or guess {"a": "guess", "g": "..."}; the thinker
/// answers {"a": "ans", "r": "yes"|"no"|"maybe"} or judges {"a": "judge",
/// "ok": true|false}. At the end the thinker reveals {"a": "reveal", "s":
/// text, "salt": ...} and every phone checks it.
class TwentyQuestions extends GameEngine {
  static const limit = 20;
  late final int thinker = rng.nextInt(seats);
  String? commit;
  String phase = 'secret';
  int used = 0;
  int _asker = 0;
  final List<(int, String, String, String?)> log = [];
  int? winnerSeat;
  String? secret;
  GameResult? _result;

  TwentyQuestions(super.seats, super.rng) {
    thinker;
    _asker = (thinker + 1) % seats;
  }

  @override
  int? get turn => switch (phase) {
        'secret' || 'answer' || 'reveal' => thinker,
        'ask' => _asker,
        _ => null,
      };

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != turn) return "It's not your turn.";
    final a = mvAction(mv);
    switch (phase) {
      case 'secret':
        return a == 'secret' && isHash(mv['h']) ? null : 'Think of something first.';
      case 'ask':
        if (a == 'ask' && (mvStr(mv, 'q', maxLen: 120)?.trim().isNotEmpty ?? false)) return null;
        if (a == 'guess' && (mvStr(mv, 'g', maxLen: 40)?.trim().isNotEmpty ?? false)) return null;
        return 'Ask a yes or no question, or guess.';
      case 'answer':
        final last = log.last;
        if (last.$2 == 'ask') return a == 'ans' && const ['yes', 'no', 'maybe'].contains(mv['r']) ? null : 'Answer yes, no or maybe.';
        return a == 'judge' && mv['ok'] is bool ? null : 'Say if the guess is right.';
      case 'reveal':
        return a == 'reveal' && mvStr(mv, 's', maxLen: 40) != null && mvStr(mv, 'salt', maxLen: 64) != null ? null : 'Show what you were thinking of.';
    }
    return 'Not now.';
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    switch (phase) {
      case 'secret':
        commit = mv['h'] as String;
        phase = 'ask';
      case 'ask':
        final isGuess = mv['a'] == 'guess';
        log.add((seat, isGuess ? 'guess' : 'ask', (isGuess ? mv['g'] : mv['q']) as String, null));
        used++;
        phase = 'answer';
      case 'answer':
        final last = log.removeLast();
        if (last.$2 == 'ask') {
          log.add((last.$1, last.$2, last.$3, mv['r'] as String));
        } else {
          final ok = mv['ok'] == true;
          log.add((last.$1, last.$2, last.$3, ok ? 'right' : 'wrong'));
          if (ok) {
            winnerSeat = last.$1;
            phase = 'reveal';
            return;
          }
        }
        if (used >= limit) {
          winnerSeat = thinker;
          phase = 'reveal';
          return;
        }
        var next = (_asker + 1) % seats;
        if (next == thinker) next = (next + 1) % seats;
        _asker = next;
        phase = 'ask';
      case 'reveal':
        final s = mv['s'] as String;
        secret = s;
        final honest = commitHash(s, mv['salt'] as String) == commit &&
            !log.any((e) => e.$2 == 'guess' && e.$4 == 'wrong' && normalizeGuess(e.$3) == normalizeGuess(s));
        phase = 'done';
        if (!honest) {
          _result = GameResult(brokeRules: thinker, summary: "The thinker's answer didn't match what they committed to.");
          return;
        }
        _result = GameResult(
          winners: [winnerSeat!],
          summary: winnerSeat == thinker ? 'Nobody guessed "$s".' : 'Guessed it: "$s".',
        );
    }
  }
}

/// Two truths and a lie. Each seat tells once: {"a": "tell", "s": [three
/// statements], "h": hash of the lie's number}. The others vote at once
/// ({"v": 0..2}, sealed). Then the teller reveals {"a": "reveal", "lie":
/// 0..2, "salt": ...}. A right vote scores 1; the teller scores 1 for each
/// person fooled.
class TwoTruths extends GameEngine {
  int teller = 0;
  String phase = 'tell';
  List<String> statements = const [];
  String? commit;
  final Map<int, int> votes = {};
  late final Map<int, int> scores = {for (var s = 0; s < seats; s++) s: 0};
  int? lastLie;
  GameResult? _result;

  TwoTruths(super.seats, super.rng);

  @override
  int? get turn => phase == 'tell' || phase == 'reveal' ? teller : null;

  @override
  Set<int> get sealedSeats =>
      phase == 'vote' ? {for (var s = 0; s < seats; s++) if (s != teller && !votes.containsKey(s)) s} : const {};

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    switch (phase) {
      case 'tell':
        if (seat != teller) return "It's not your turn.";
        final s = mv['s'];
        if (mvAction(mv) != 'tell' || !isHash(mv['h']) || s is! List || s.length != 3) return 'Write two truths and a lie.';
        if (!s.every((x) => x is String && x.trim().length >= 3 && x.length <= 120)) return 'Each one needs a few words.';
        return null;
      case 'vote':
        if (!sealedSeats.contains(seat)) return 'Not your vote.';
        return mvInt(mv, 'v', min: 0, max: 2) == null ? 'Pick the lie.' : null;
      case 'reveal':
        if (seat != teller) return "It's not your turn.";
        return mvAction(mv) == 'reveal' && mvInt(mv, 'lie', min: 0, max: 2) != null && mvStr(mv, 'salt', maxLen: 64) != null
            ? null
            : 'Show which was the lie.';
    }
    return 'Not now.';
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    switch (phase) {
      case 'tell':
        statements = [for (final x in mv['s'] as List) cleanGameText(x as String)];
        commit = mv['h'] as String;
        votes.clear();
        phase = 'vote';
      case 'vote':
        votes[seat] = mv['v'] as int;
        if (sealedSeats.isEmpty) phase = 'reveal';
      case 'reveal':
        final lie = mv['lie'] as int;
        if (commitHash(lie, mv['salt'] as String) != commit) {
          _result = GameResult(brokeRules: teller, summary: "The teller's lie didn't match what they committed to.");
          return;
        }
        lastLie = lie;
        for (final e in votes.entries) {
          if (e.value == lie) {
            scores[e.key] = scores[e.key]! + 1;
          } else {
            scores[teller] = scores[teller]! + 1;
          }
        }
        teller++;
        if (teller >= seats) {
          _result = byScore(scores, (w, d) => d ? 'Even: a draw.' : 'Best liar and lie-spotter wins.');
          return;
        }
        phase = 'tell';
    }
  }
}

/// A game of sealed rounds over a fixed set of prompts.
abstract class RoundsGame extends GameEngine {
  final int rounds;
  int round = 0;
  final Map<int, Map<String, dynamic>> current = {};

  /// Everyone's answers per finished round, for the screen.
  final List<Map<int, Map<String, dynamic>>> history = [];
  late final Map<int, int> scores = {for (var s = 0; s < seats; s++) s: 0};
  GameResult? _result;

  RoundsGame(super.seats, super.rng, this.rounds);

  @override
  int? get turn => null;

  @override
  Set<int> get sealedSeats => _result != null ? const {} : {for (var s = 0; s < seats; s++) if (!current.containsKey(s)) s};

  @override
  GameResult? get result => _result;

  String? answerProblem(Map<String, dynamic> mv);
  void score(Map<int, Map<String, dynamic>> answers);
  GameResult finalResult();

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (!sealedSeats.contains(seat)) return 'You already answered.';
    return answerProblem(mv);
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    current[seat] = mv;
    if (current.length < seats) return;
    final answers = Map.of(current);
    current.clear();
    history.add(answers);
    score(answers);
    round++;
    if (round >= rounds) _result = finalResult();
  }
}

/// Quick quiz: 7 questions about India and the world. {"o": 0..3}, or -1
/// when time ran out.
class Quiz extends RoundsGame {
  late final List<QuizQuestion> questions = rng.sample(quizQuestions, rounds);
  Quiz(int seats, GameRng rng) : super(seats, rng, 7) {
    questions;
  }

  QuizQuestion get question => questions[round.clamp(0, rounds - 1)];

  @override
  String? answerProblem(Map<String, dynamic> mv) => mvInt(mv, 'o', min: -1, max: 3) == null ? 'Pick an answer.' : null;

  @override
  void score(Map<int, Map<String, dynamic>> answers) {
    for (final e in answers.entries) {
      if (e.value['o'] == questions[round].answer) scores[e.key] = scores[e.key]! + 1;
    }
  }

  @override
  GameResult finalResult() => byScore(scores, (w, d) => d ? 'Tied on correct answers.' : 'Most correct answers wins.');
}

/// Emoji movie guess: 5 clues. {"g": "your guess"} (sealed).
class EmojiMovie extends RoundsGame {
  late final List<EmojiClue> clues = rng.sample(emojiMovies, rounds);
  EmojiMovie(int seats, GameRng rng) : super(seats, rng, 5) {
    clues;
  }

  EmojiClue get clue => clues[round.clamp(0, rounds - 1)];

  static bool right(EmojiClue c, String guess) {
    final g = normalizeGuess(guess);
    return g.isNotEmpty && c.answers.any((a) => normalizeGuess(a) == g);
  }

  @override
  String? answerProblem(Map<String, dynamic> mv) => mvStr(mv, 'g', maxLen: 40) == null ? 'Type a guess.' : null;

  @override
  void score(Map<int, Map<String, dynamic>> answers) {
    for (final e in answers.entries) {
      if (right(clues[round], e.value['g'] as String)) scores[e.key] = scores[e.key]! + 1;
    }
  }

  @override
  GameResult finalResult() => byScore(scores, (w, d) => d ? 'Tied on movies guessed.' : 'Most movies guessed wins.');
}

/// Would you rather: 6 pairs, everyone picks at once: {"o": 0|1}. Nobody
/// wins; the end says how often you picked the same.
class WouldYouRather extends RoundsGame {
  late final List<(String, String)> prompts = rng.sample(wouldYouRather, rounds);
  WouldYouRather(int seats, GameRng rng) : super(seats, rng, 6) {
    prompts;
  }

  (String, String) get prompt => prompts[round.clamp(0, rounds - 1)];
  int sameCount = 0;

  @override
  String? answerProblem(Map<String, dynamic> mv) => mvInt(mv, 'o', min: 0, max: 1) == null ? 'Pick one.' : null;

  @override
  void score(Map<int, Map<String, dynamic>> answers) {
    final picks = answers.values.map((m) => m['o']).toSet();
    if (picks.length == 1) sameCount++;
  }

  @override
  GameResult finalResult() => GameResult(summary: 'Everyone picked the same $sameCount of $rounds times.');
}

/// Draw and guess. Each seat draws once (up to 6 rounds). The drawer picks a
/// word and commits to it ({"a": "pick", "h": ...}), draws (strokes go as
/// extras, not moves), tells everyone who guessed it ({"a": "got", "s":
/// seat}) and ends the round by revealing the word ({"a": "done", "w":
/// word, "salt": ...}). A right guess scores 2 and gives the drawer 1.
class DrawGuess extends GameEngine {
  static const maxRounds = 6;
  int round = 0;
  String phase = 'pick';
  String? commit;
  final Set<int> gotIt = {};
  late final Map<int, int> scores = {for (var s = 0; s < seats; s++) s: 0};
  String? lastWord;
  GameResult? _result;

  DrawGuess(super.seats, super.rng);

  int get rounds => seats < maxRounds ? seats : maxRounds;
  int get drawer => round % seats;

  @override
  int? get turn => _result == null ? drawer : null;

  @override
  GameResult? get result => _result;

  @override
  String? check(int seat, Map<String, dynamic> mv) {
    if (_result != null) return 'The game is over.';
    if (seat != drawer) return "It's not your turn to draw.";
    final a = mvAction(mv);
    if (phase == 'pick') return a == 'pick' && isHash(mv['h']) ? null : 'Pick a word.';
    if (a == 'got') {
      final s = mvInt(mv, 's', min: 0, max: seats - 1);
      if (s == null || s == drawer || gotIt.contains(s)) return 'Not a new guesser.';
      return null;
    }
    if (a == 'done') {
      final w = mvStr(mv, 'w', maxLen: 30);
      if (w == null || !drawingWords.contains(w) || mvStr(mv, 'salt', maxLen: 64) == null) return 'Finish the round.';
      return null;
    }
    return 'Draw, or end the round.';
  }

  @override
  void apply(int seat, Map<String, dynamic> mv) {
    switch (mv['a']) {
      case 'pick':
        commit = mv['h'] as String;
        gotIt.clear();
        phase = 'draw';
      case 'got':
        final s = mv['s'] as int;
        gotIt.add(s);
        scores[s] = scores[s]! + 2;
        scores[drawer] = scores[drawer]! + 1;
      case 'done':
        final w = mv['w'] as String;
        if (commitHash(w, mv['salt'] as String) != commit) {
          _result = GameResult(brokeRules: drawer, summary: "The drawer's word didn't match what they committed to.");
          return;
        }
        lastWord = w;
        round++;
        phase = 'pick';
        if (round >= rounds) _result = byScore(scores, (w, d) => d ? 'Tied on points.' : 'Most points wins.');
    }
  }
}
