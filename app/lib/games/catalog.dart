import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/flags.dart';
import 'core.dart';
import 'engines/board.dart';
import 'engines/carrom.dart';
import 'engines/checkers.dart';
import 'engines/chess_game.dart';
import 'engines/dice.dart';
import 'engines/memory_fleet.dart';
import 'engines/sealed.dart';
import 'engines/words.dart';
import 'session.dart';
import 'views/board_views.dart';
import 'views/carrom_view.dart';
import 'views/dice_views.dart';
import 'views/sealed_views.dart';
import 'views/word_views.dart';

/// One game in Tapri's library.
class GameSpec implements GameKind {
  @override
  final String key;
  @override
  final String name;
  final String emoji;
  final String blurb;
  @override
  final int minPlayers;
  @override
  final int maxPlayers;
  @override
  final bool rated;
  final GameEngine Function(int seats, GameRng rng) _make;
  final Widget Function(GameSession s) view;

  /// Moves this phone makes by itself (honest answers, reveals, timers).
  final void Function(GameSession s)? autoplay;
  final void Function(GameSession s, int seat, Map<String, dynamic> data)? extra;

  const GameSpec({
    required this.key,
    required this.name,
    required this.emoji,
    required this.blurb,
    required GameEngine Function(int, GameRng) create,
    required this.view,
    this.minPlayers = 2,
    this.maxPlayers = 2,
    this.rated = false,
    this.autoplay,
    this.extra,
  }) : _make = create;

  @override
  GameEngine create(int seats, GameRng rng) => _make(seats, rng);

  /// The flag that switches this game on: `game_<key>`.
  String get flag => 'game_$key';
}

/// The umbrella flag for icebreakers and games.
const gamesFlag = 'icebreakers';

/// Answers the quiz with "no answer" if time runs out.
void _quizTimer(GameSession s) {
  final e = s.engine;
  if (e is! Quiz || !s.needMySealed) return;
  final key = 'quiz_${e.round}';
  if (s.private['timer'] == key) return;
  s.private['timer'] = key;
  Timer(const Duration(seconds: 20), () {
    final now = s.engine;
    if (now is Quiz && now.round.toString() == key.substring(5) && s.needMySealed) s.play({'o': -1});
  });
}

final List<GameSpec> gameCatalog = [
  GameSpec(key: 'tictactoe', name: 'Tic-tac-toe', emoji: '❌', blurb: 'Three in a row.', rated: true, create: TicTacToe.new, view: ticTacToeView),
  GameSpec(key: 'four_in_row', name: 'Four in a row', emoji: '🔴', blurb: 'Drop discs, line up four.', rated: true, create: KInRow.fourInRow, view: (s) => kInRowView(s, 'Four in a row')),
  GameSpec(key: 'five_in_row', name: 'Five in a row', emoji: '⚫', blurb: 'Line up five on a big board.', rated: true, create: KInRow.fiveInRow, view: (s) => kInRowView(s, 'Five in a row')),
  GameSpec(key: 'dots_boxes', name: 'Dots and boxes', emoji: '🔳', blurb: 'Close the most boxes.', rated: true, create: DotsAndBoxes.new, view: dotsBoxesView),
  GameSpec(key: 'reversi', name: 'Reversi', emoji: '⚪', blurb: 'Flip their discs to yours.', rated: true, create: Reversi.new, view: reversiView),
  GameSpec(key: 'checkers', name: 'Checkers', emoji: '🟤', blurb: 'Jump and take their pieces.', rated: true, create: Checkers.new, view: CheckersView.new),
  GameSpec(key: 'chess', name: 'Chess', emoji: '♟️', blurb: 'The classic.', rated: true, create: ChessGame.new, view: ChessView.new),
  GameSpec(key: 'pallanguzhi', name: 'Pallanguzhi', emoji: '🐚', blurb: 'The South Indian shell game.', rated: true, create: Pallanguzhi.new, view: pallanguzhiView),
  GameSpec(key: 'rps', name: 'Rock paper scissors', emoji: '✊', blurb: 'First to three.', rated: true, create: RockPaperScissors.new, view: rpsView),
  GameSpec(key: 'hand_cricket', name: 'Hand cricket', emoji: '🏏', blurb: 'Bat, bowl, chase.', rated: true, create: HandCricket.new, view: handCricketView),
  GameSpec(key: 'ludo', name: 'Ludo', emoji: '🎲', blurb: 'Race your four tokens home.', maxPlayers: 4, create: Ludo.new, view: ludoView),
  GameSpec(key: 'snakes_ladders', name: 'Snakes and ladders', emoji: '🐍', blurb: 'Climb up, slide down.', maxPlayers: 4, create: SnakesAndLadders.new, view: snakesView),
  GameSpec(key: 'carrom', name: 'Carrom flick', emoji: '🎯', blurb: 'Flick the striker, pocket your coins.', create: CarromFlick.new, view: CarromView.new),
  GameSpec(key: 'memory', name: 'Memory match', emoji: '🃏', blurb: 'Find the pairs.', maxPlayers: 4, create: MemoryMatch.new, view: memoryView),
  GameSpec(key: 'fleet', name: 'Hidden fleet', emoji: '🚢', blurb: 'Find their ships first.', create: HiddenFleet.new, view: FleetView.new, autoplay: fleetAutoplay),
  GameSpec(key: 'number_guess', name: 'Guess the number', emoji: '🔢', blurb: 'Higher or lower?', maxPlayers: 10, create: NumberGuess.new, view: numberGuessView),
  GameSpec(key: 'hangman', name: 'Hangman', emoji: '🔤', blurb: 'Guess the word letter by letter.', maxPlayers: 10, create: Hangman.new, view: hangmanView),
  GameSpec(key: 'atlas', name: 'Atlas', emoji: '🌍', blurb: 'Places, last letter to first.', maxPlayers: 10, create: Atlas.new, view: (s) => chainView(s, 'Atlas', 'A place starting with that letter')),
  GameSpec(key: 'antakshari', name: 'Antakshari', emoji: '🎵', blurb: 'Songs, last letter to first.', maxPlayers: 10, create: Antakshari.new, view: (s) => chainView(s, 'Antakshari', 'A song line starting with that letter')),
  GameSpec(key: 'twenty_q', name: '20 questions', emoji: '❓', blurb: 'Yes or no, twenty tries.', maxPlayers: 10, create: TwentyQuestions.new, view: twentyQView, autoplay: twentyQAutoplay),
  GameSpec(key: 'emoji_movie', name: 'Emoji movie', emoji: '🎬', blurb: 'Name the movie from emojis.', maxPlayers: 10, create: EmojiMovie.new, view: emojiMovieView),
  GameSpec(key: 'draw_guess', name: 'Draw and guess', emoji: '🎨', blurb: 'Draw it, they guess it.', maxPlayers: 10, create: DrawGuess.new, view: DrawGuessView.new, autoplay: drawGuessAutoplay, extra: drawGuessExtra),
  GameSpec(key: 'quiz', name: 'Quick quiz', emoji: '🧠', blurb: 'India and the world.', maxPlayers: 10, create: Quiz.new, view: quizView, autoplay: _quizTimer),
  GameSpec(key: 'would_you_rather', name: 'Would you rather', emoji: '🤔', blurb: 'See how alike you are.', maxPlayers: 10, create: WouldYouRather.new, view: wouldYouRatherView),
  GameSpec(key: 'two_truths', name: 'Two truths and a lie', emoji: '🤥', blurb: 'Spot the lie.', maxPlayers: 10, create: TwoTruths.new, view: TwoTruthsView.new, autoplay: twoTruthsAutoplay),
];

GameSpec? gameByKey(String key) {
  for (final g in gameCatalog) {
    if (g.key == key) return g;
  }
  return null;
}

/// Games this person can start with [people] players (themselves included).
List<GameSpec> availableGames(FeatureFlags flags, {required int people}) {
  if (!flags.usable(gamesFlag)) return const [];
  return [
    for (final g in gameCatalog)
      if (flags.usable(g.flag) && people >= g.minPlayers && people <= g.maxPlayers) g
  ];
}
