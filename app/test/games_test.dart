import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/core/flags.dart';
import 'package:tapri/games/catalog.dart';
import 'package:tapri/games/core.dart';
import 'package:tapri/games/engines/board.dart';
import 'package:tapri/games/engines/carrom.dart';
import 'package:tapri/games/engines/checkers.dart';
import 'package:tapri/games/engines/chess_game.dart';
import 'package:tapri/games/engines/dice.dart';
import 'package:tapri/games/engines/memory_fleet.dart';
import 'package:tapri/games/engines/sealed.dart';
import 'package:tapri/games/engines/words.dart';
import 'package:tapri/games/hub.dart';
import 'package:tapri/games/session.dart';

GameRng rng([String s = 'seed']) => GameRng.fromString(s);

/// Phones on a pretend data channel. Packets arrive later, in order per
/// sender, and only to the people they were sent to.
class Net {
  final Map<String, void Function(String from, Map<String, dynamic> p)> phones = {};
  final List<(String, Map<String, dynamic>)> sent = [];

  /// Drop or rewrite packets on their way, to play a cheating phone.
  Map<String, dynamic>? Function(String from, Map<String, dynamic> p)? tamper;

  GameSend sender(String me) => (p, {to}) async {
        final copy = Map<String, dynamic>.from(p);
        sent.add((me, copy));
        final out = tamper == null ? copy : tamper!(me, copy);
        if (out == null) return;
        for (final e in phones.entries) {
          if (e.key == me || (to != null && !to.contains(e.key))) continue;
          scheduleMicrotask(() => e.value(me, Map<String, dynamic>.from(out)));
        }
      };
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Two sessions of [key] connected over a [Net], started and playing.
Future<(GameSession, GameSession, Net)> twoPlayer(String key) async {
  final net = Net();
  final spec = gameByKey(key)!;
  late GameSession b;
  final a = GameSession.host(gid: newGameId(), kind: spec, me: 'a', others: ['b'], send: net.sender('a'));
  net.phones['a'] = a.handle;
  net.phones['b'] = (from, p) {
    if (p['t'] == 'inv') {
      b = GameSession.fromInvite(from: from, p: p, kind: spec, me: 'b', send: net.sender('b'))!;
      b.accept();
    } else {
      b.handle(from, p);
    }
  };
  // The invite went before b was listening; send it again.
  await net.sender('a')(net.sent.first.$2);
  await settle();
  return (a, b, net);
}

FeatureFlags allGames() => FeatureFlags({
      gamesFlag: const FlagView(on: true),
      for (final g in gameCatalog) g.flag: const FlagView(on: true),
    });

void main() {
  group('random numbers', () {
    test('the same seed gives the same numbers on every phone', () {
      final a = rng('x'), b = rng('x');
      expect([for (var i = 0; i < 20; i++) a.nextInt(1000)], [for (var i = 0; i < 20; i++) b.nextInt(1000)]);
      expect(rng('x').next32(), isNot(rng('y').next32()));
    });

    test('dice are fair enough', () {
      final r = rng('dice');
      final counts = List.filled(6, 0);
      for (var i = 0; i < 60000; i++) {
        counts[r.nextInt(6)]++;
      }
      for (final c in counts) {
        expect(c, inInclusiveRange(9400, 10600));
      }
    });

    test('commit hashes depend on the salt and the order of keys does not', () {
      expect(commitHash({'a': 1, 'b': 2}, 's'), commitHash({'b': 2, 'a': 1}, 's'));
      expect(commitHash('r', 's1'), isNot(commitHash('r', 's2')));
      expect(isHash(commitHash('x', 'y')), isTrue);
    });
  });

  group('board games', () {
    test('tic-tac-toe win, wrong turn and taken squares', () {
      final g = TicTacToe(2, rng());
      expect(g.check(1, {'c': 0}), isNotNull);
      for (final (s, c) in [(0, 0), (1, 3), (0, 1), (1, 4)]) {
        g.apply(s, {'c': c});
      }
      expect(g.check(0, {'c': 3}), 'That square is taken.');
      expect(g.check(0, {'c': 9}), isNotNull);
      expect(g.check(0, {'c': '2'}), isNotNull);
      g.apply(0, {'c': 2});
      expect(g.result!.winners, [0]);
    });

    test('four in a row drops to the bottom and finds diagonals', () {
      final g = KInRow.fourInRow(2, rng());
      for (final (s, c) in [(0, 0), (1, 1), (0, 1), (1, 2), (0, 2), (1, 3), (0, 2), (1, 3), (0, 3), (1, 6)]) {
        g.apply(s, {'c': c});
      }
      expect(g.result, isNull);
      g.apply(0, {'c': 3});
      expect(g.result!.winners, [0]);
    });

    test('a full column is refused', () {
      final g = KInRow.fourInRow(2, rng());
      for (var i = 0; i < 6; i++) {
        g.apply(i % 2, {'c': 0});
      }
      expect(g.check(0, {'c': 0}), 'That column is full.');
    });

    test('dots and boxes gives another turn for a box', () {
      final g = DotsAndBoxes(2, rng());
      g.apply(0, {'l': DotsAndBoxes.h(0, 0)});
      g.apply(1, {'l': DotsAndBoxes.h(1, 0)});
      g.apply(0, {'l': DotsAndBoxes.v(0, 0)});
      expect(g.turn, 1);
      g.apply(1, {'l': DotsAndBoxes.v(0, 1)});
      expect(g.scores[1], 1);
      expect(g.turn, 1);
    });

    test('reversi flips and only passes when stuck', () {
      final g = Reversi(2, rng());
      expect(g.check(0, {'a': 'pass'}), isNotNull);
      expect(g.check(0, {'c': 0}), isNotNull);
      g.apply(0, {'c': 19});
      expect(g.cells[27], 0);
      expect(g.count(0), 4);
    });

    test('pallanguzhi sows, relays and captures', () {
      final g = Pallanguzhi(2, rng());
      g.apply(0, {'p': 0});
      final total = g.pits.fold(0, (a, b) => a + b) + g.stores[0] + g.stores[1];
      expect(total, 70);
      expect(g.turn, 1);
      expect(g.check(1, {'p': 7}), isNotNull);
    });

    test('checkers forces a capture and kings a piece', () {
      final g = Checkers(2, rng());
      // Clear the board and set up a capture.
      for (var i = 0; i < 64; i++) {
        g.board[i] = null;
      }
      g.board[5 * 8 + 2] = const Piece(0);
      g.board[4 * 8 + 3] = const Piece(1);
      g.board[0 * 8 + 7] = const Piece(1);
      expect(g.legalMoves(0), [
        [42, 28]
      ]);
      expect(g.check(0, {
        'p': [42, 33]
      }), 'You have to take a piece.');
      g.apply(0, {
        'p': [42, 28]
      });
      expect(g.board[35], isNull);
      expect(g.board[28]!.seat, 0);
    });

    test('checkers multi-jump must be taken in full', () {
      final g = Checkers(2, rng());
      for (var i = 0; i < 64; i++) {
        g.board[i] = null;
      }
      g.board[7 * 8 + 0] = const Piece(0); // 56
      g.board[6 * 8 + 1] = const Piece(1); // 49
      g.board[4 * 8 + 3] = const Piece(1); // 35
      g.board[0 * 8 + 1] = const Piece(1);
      expect(g.legalMoves(0), [
        [56, 42, 28]
      ]);
    });

    test("chess plays fool's mate", () {
      final g = ChessGame(2, rng());
      for (final (s, u) in [(0, 'f2f3'), (1, 'e7e5'), (0, 'g2g4')]) {
        expect(g.check(s, {'u': u}), isNull, reason: u);
        g.apply(s, {'u': u});
      }
      expect(g.check(1, {'u': 'd8h4x'}), isNotNull);
      expect(g.check(0, {'u': 'd2d4'}), isNotNull);
      g.apply(1, {'u': 'd8h4'});
      expect(g.result!.winners, [1]);
    });

    test('chess needs the promotion letter', () {
      final g = ChessGame(2, rng());
      g.board.load('8/P7/8/8/8/8/8/k6K w - - 0 1');
      expect(g.check(0, {'u': 'a7a8'}), isNotNull);
      expect(g.check(0, {'u': 'a7a8q'}), isNull);
    });
  });

  group('sealed games', () {
    test('rock paper scissors is first to three', () {
      final g = RockPaperScissors(2, rng());
      for (var i = 0; i < 3; i++) {
        g.apply(0, {'h': 'r'});
        expect(g.check(0, {'h': 'p'}), isNotNull);
        g.apply(1, {'h': 's'});
      }
      expect(g.result!.winners, [0]);
      expect(g.check(0, {'h': ''}), isNotNull);
    });

    test('hand cricket chase', () {
      final g = HandCricket(2, rng());
      // Seat 0 scores 6, then is out.
      g.apply(0, {'n': 6});
      g.apply(1, {'n': 1});
      g.apply(0, {'n': 2});
      g.apply(1, {'n': 2});
      expect(g.innings, 1);
      expect(g.target, 7);
      g.apply(0, {'n': 1});
      g.apply(1, {'n': 4});
      g.apply(0, {'n': 1});
      g.apply(1, {'n': 3});
      expect(g.result!.winners, [1]);
    });
  });

  group('dice and cards', () {
    test('ludo needs a six to leave base and captures', () {
      final g = Ludo(2, rng());
      expect(g.check(0, {'a': 'move', 't': 0}), 'Roll first.');
      expect(g.canMove(0, 0, 3), isFalse);
      expect(g.canMove(0, 0, 6), isTrue);
      // Seat 1 plays the opposite colour, starting on square 26.
      expect(g.startSquare(1), 26);
      g.tokens[0][0] = 10;
      g.tokens[1][0] = (12 - 26 + 52) % 52; // on square 12
      g.die = 2;
      g.apply(0, {'a': 'move', 't': 0});
      expect(g.tokens[1][0], -1);
      expect(g.turn, 0, reason: 'a capture earns another roll');
      // Safe squares protect.
      g.tokens[1][1] = (21 - 26 + 52) % 52;
      g.tokens[0][1] = 19;
      g.die = 2;
      g.apply(0, {'a': 'move', 't': 1});
      expect(g.tokens[1][1], isNot(-1));
    });

    test('snakes and ladders follows the board and the dice are shared', () {
      final a = SnakesAndLadders(2, rng('s')), b = SnakesAndLadders(2, rng('s'));
      for (var i = 0; i < 30 && a.result == null; i++) {
        final t = a.turn!;
        a.apply(t, {'a': 'roll'});
        b.apply(t, {'a': 'roll'});
      }
      expect(a.pos, b.pos);
    });

    test('memory match keeps the turn on a pair', () {
      final g = MemoryMatch(2, rng());
      final first = g.cards[0];
      final pair = g.cards.indexOf(first, 1);
      g.apply(0, {'a': 'flip', 'c': 0});
      expect(g.check(0, {'a': 'flip', 'c': 0}), isNotNull);
      g.apply(0, {'a': 'flip', 'c': pair});
      expect(g.scores[0], 1);
      expect(g.turn, 0);
    });

    test('hidden fleet catches a phone that lied about a hit', () {
      final g = HiddenFleet(2, rng());
      final fleet0 = HiddenFleet.randomFleet(rng('f0'));
      final fleet1 = HiddenFleet.randomFleet(rng('f1'));
      expect(HiddenFleet.validFleet(fleet0), isTrue);
      g.apply(0, {'a': 'ready', 'h': commitHash(fleet0, 's0')});
      g.apply(1, {'a': 'ready', 'h': commitHash(fleet1, 's1')});
      // Seat 0 fires every square of seat 1's fleet; seat 1 says miss each time.
      final targets = fleet1.expand((x) => x).toList();
      var lied = false;
      for (var i = 0; g.phase == 'play' && i < 200; i++) {
        if (g.turn == 0) {
          final c = targets.isNotEmpty ? targets.removeLast() : List.generate(64, (i) => i).firstWhere((c) => !g.shotsAt[1].containsKey(c));
          g.apply(0, {'a': 'shot', 'c': c});
          g.apply(1, {'a': 'ans', 'r': 'miss'});
          lied = true;
        } else {
          final c = List.generate(64, (i) => i).firstWhere((c) => !g.shotsAt[0].containsKey(c));
          g.apply(1, {'a': 'shot', 'c': c});
          g.apply(0, {'a': 'ans', 'r': HiddenFleet.answerFor(fleet0, g.shotsAt[0], c)});
        }
      }
      expect(lied, isTrue);
      expect(g.phase, 'reveal');
      g.apply(1, {'a': 'reveal', 'ships': fleet1, 'salt': 's1'});
      expect(g.result!.brokeRules, 1);
    });

    test('a fleet with overlapping or bent ships is invalid', () {
      expect(HiddenFleet.validFleet([
        [0, 1, 2, 3],
        [3, 4, 5],
        [16, 17, 18],
        [30, 31]
      ]), isFalse);
      expect(HiddenFleet.validFleet([
        [0, 1, 2, 9],
        [24, 25, 26],
        [16, 17, 18],
        [30, 31]
      ]), isFalse);
    });
  });

  group('word and party games', () {
    test('atlas checks the letter, the list and repeats', () {
      final g = Atlas(2, rng());
      g.need = 'i';
      expect(g.check(0, {'a': 'say', 'w': 'Japan'}), isNotNull);
      expect(g.check(0, {'a': 'say', 'w': 'Imaginaryland'}), isNotNull);
      g.apply(0, {'a': 'say', 'w': 'India'});
      expect(g.need, 'a');
      expect(g.check(1, {'a': 'say', 'w': 'India'}), isNotNull);
      g.apply(1, {'a': 'say', 'w': 'Agra'});
      g.apply(0, {'a': 'pass'});
      expect(g.result!.winners, [1]);
    });

    test('hangman letter, word and running out', () {
      final g = Hangman(2, rng());
      final word = g.word;
      final missing = 'zqxjv'.split('').where((l) => !word.contains(l)).first;
      g.apply(0, {'a': 'letter', 'l': missing});
      expect(g.wrong, 1);
      expect(g.turn, 1);
      g.apply(1, {'a': 'word', 'w': word.toUpperCase()});
      expect(g.result, isNotNull);
      expect(g.scores[1], 5);
    });

    test('twenty questions catches a thinker who changed their answer', () {
      final g = TwentyQuestions(2, rng());
      final t = g.thinker, asker = 1 - t;
      g.apply(t, {'a': 'secret', 'h': commitHash('elephant', 'salt')});
      g.apply(asker, {'a': 'guess', 'g': 'Elephant'});
      g.apply(t, {'a': 'judge', 'ok': false});
      for (var i = 1; i < TwentyQuestions.limit; i++) {
        g.apply(asker, {'a': 'ask', 'q': 'Is it big?'});
        g.apply(t, {'a': 'ans', 'r': 'yes'});
      }
      expect(g.phase, 'reveal');
      g.apply(t, {'a': 'reveal', 's': 'elephant', 'salt': 'salt'});
      expect(g.result!.brokeRules, t);
    });

    test('two truths and a lie scores votes', () {
      final g = TwoTruths(2, rng());
      g.apply(0, {
        'a': 'tell',
        's': ['I like chai', 'I have been to Goa', 'I can fly'],
        'h': commitHash(2, 'x')
      });
      g.apply(1, {'v': 2});
      g.apply(0, {'a': 'reveal', 'lie': 2, 'salt': 'x'});
      expect(g.scores[1], 1);
      expect(g.teller, 1);
    });

    test('quiz, emoji and would you rather run their rounds', () {
      final q = Quiz(2, rng());
      for (var r = 0; r < 7; r++) {
        q.apply(0, {'o': q.question.answer});
        q.apply(1, {'o': -1});
      }
      expect(q.result!.winners, [0]);
      final e = EmojiMovie(2, rng());
      expect(EmojiMovie.right(e.clue, e.clue.answers.first.toUpperCase()), isTrue);
      final w = WouldYouRather(3, rng());
      for (var r = 0; r < 6; r++) {
        for (var s = 0; s < 3; s++) {
          w.apply(s, {'o': 0});
        }
      }
      expect(w.sameCount, 6);
    });

    test('draw and guess checks the drawer\'s word', () {
      final g = DrawGuess(2, rng());
      g.apply(0, {'a': 'pick', 'h': commitHash('tree', 'z')});
      g.apply(0, {'a': 'got', 's': 1});
      expect(g.check(0, {'a': 'got', 's': 1}), isNotNull);
      expect(g.check(0, {'a': 'done', 'w': 'notaword', 'salt': 'z'}), isNotNull);
      g.apply(0, {'a': 'done', 'w': 'house', 'salt': 'z'});
      expect(g.result!.brokeRules, 0);
    });
  });

  group('carrom', () {
    test('the same shot gives exactly the same board', () {
      List<double> run() {
        final g = CarromFlick(2, rng());
        g.apply(0, {'x': 500, 'dx': 0, 'dy': -1000, 'p': 80});
        return [for (final c in g.coins) ...[c.x, c.y]];
      }

      expect(run(), run());
    });

    test('a striker on top of a coin is refused, and the board stays on the table', () {
      final g = CarromFlick(2, rng());
      g.coins[1]
        ..x = 500
        ..y = 850;
      expect(g.check(0, {'x': 500, 'dx': 0, 'dy': -1000, 'p': 50}), isNotNull);
      final h = CarromFlick(2, rng());
      h.apply(0, {'x': 300, 'dx': 200, 'dy': -1000, 'p': 100});
      for (final c in h.coins.where((c) => !c.pocketed)) {
        expect(c.x, inInclusiveRange(0, 1000));
        expect(c.y, inInclusiveRange(0, 1000));
      }
    });
  });

  group('the game protocol', () {
    test('two phones play tic-tac-toe to the end', () async {
      final (a, b, _) = await twoPlayer('tictactoe');
      expect(a.phase, SessionPhase.playing);
      expect(b.phase, SessionPhase.playing);
      for (final (who, c) in [(a, 0), (b, 3), (a, 1), (b, 4), (a, 2)]) {
        expect(await who.play({'c': c}), isNull);
        await settle();
      }
      expect(a.result!.winners, [0]);
      expect(b.result!.winners, [0]);
      expect(a.movesForServer, b.movesForServer);
    });

    test('both phones get the same dice', () async {
      final (a, b, _) = await twoPlayer('snakes_ladders');
      for (var i = 0; i < 10 && a.active; i++) {
        final who = a.myTurn ? a : b;
        await who.play({'a': 'roll'});
        await settle();
      }
      expect((a.engine as SnakesAndLadders).pos, (b.engine as SnakesAndLadders).pos);
    });

    test('a move out of turn from the other phone stops the game', () async {
      final (a, b, net) = await twoPlayer('tictactoe');
      // b sends a move as if it were their turn.
      net.phones['a']!('b', {'t': 'mv', 'gid': a.gid, 'n': 0, 'mv': {'c': 4}});
      await settle();
      expect(a.phase, SessionPhase.over);
      expect(a.cheater, 1);
      expect(a.forfeit, isTrue);
    });

    test('a seed that does not match its hash is caught', () async {
      final net = Net();
      final spec = gameByKey('snakes_ladders')!;
      final a = GameSession.host(gid: newGameId(), kind: spec, me: 'a', others: ['b'], send: net.sender('a'));
      net.phones['a'] = a.handle;
      a.handle('b', {'t': 'acc', 'gid': a.gid, 'c': commitHash('x', 'y')});
      await settle();
      a.handle('b', {'t': 'seed', 'gid': a.gid, 's': 'f' * 32});
      expect(a.phase, SessionPhase.over);
      expect(a.cheater, 1);
    });

    test('sealed rounds: nobody sees a pick before everyone has picked', () async {
      final (a, b, net) = await twoPlayer('rps');
      await a.play({'h': 'r'});
      await settle();
      final aPackets = net.sent.where((e) => e.$1 == 'a' && e.$2['t'] == 'sr');
      expect(aPackets, isEmpty, reason: 'a reveals only after b commits');
      await b.play({'h': 's'});
      await settle();
      expect((a.engine as RockPaperScissors).wins, [1, 0]);
      expect((b.engine as RockPaperScissors).wins, [1, 0]);
    });

    test('a sealed pick changed after the commit is caught', () async {
      final (a, b, net) = await twoPlayer('rps');
      net.tamper = (from, p) {
        if (from == 'b' && p['t'] == 'sr') p['mv'] = {'h': 'p'};
        return p;
      };
      await b.play({'h': 's'});
      await a.play({'h': 'r'});
      await settle();
      expect(a.phase, SessionPhase.over);
      expect(a.cheater, 1);
    });

    test('hidden fleet plays itself honestly between two phones', () async {
      final (a, b, _) = await twoPlayer('fleet');
      final hubSpec = gameByKey('fleet')!;
      a.addListener(() => hubSpec.autoplay!(a));
      b.addListener(() => hubSpec.autoplay!(b));
      final ha = commitHash(ensureFleetFor(a), a.private['salt'] as String);
      final hb = commitHash(ensureFleetFor(b), b.private['salt'] as String);
      await a.play({'a': 'ready', 'h': ha});
      await b.play({'a': 'ready', 'h': hb});
      await settle();
      final cells = List.generate(64, (i) => i);
      for (var i = 0; i < 4000 && a.active; i++) {
        final ea = a.engine as HiddenFleet;
        if (ea.phase != 'play') {
          await settle();
          continue;
        }
        final shooter = a.myTurn && ea.pendingShot == null ? a : (b.myTurn && (b.engine as HiddenFleet).pendingShot == null ? b : null);
        if (shooter == null) {
          await settle();
          continue;
        }
        final e = shooter.engine as HiddenFleet;
        final target = cells.firstWhere((c) => !e.shotsAt[1 - shooter.mySeat].containsKey(c));
        await shooter.play({'a': 'shot', 'c': target});
        await settle();
      }
      final ea = a.engine as HiddenFleet;
      expect(a.result, isNotNull, reason: 'phase ${ea.phase} hits ${ea.hits(0)}/${ea.hits(1)} shots ${ea.shotsAt[0].length}/${ea.shotsAt[1].length} sealed ${ea.sealedSeats} turn ${ea.turn} end ${a.endNote} b ${b.endNote} ${b.phase}');
      expect(a.result!.brokeRules, isNull);
      expect(a.result!.winners, b.result!.winners);
    });

    test('three phones: the host starts with whoever said yes', () async {
      final net = Net();
      final spec = gameByKey('quiz')!;
      final sessions = <String, GameSession>{};
      final host = GameSession.host(gid: newGameId(), kind: spec, me: 'a', others: ['b', 'c', 'd'], send: net.sender('a'));
      sessions['a'] = host;
      for (final id in ['a', 'b', 'c', 'd']) {
        net.phones[id] = (from, p) {
          if (p['t'] == 'inv') {
            final s = GameSession.fromInvite(from: from, p: p, kind: spec, me: id, send: net.sender(id))!;
            sessions[id] = s;
            if (id != 'd') s.accept();
          } else {
            sessions[id]?.handle(from, p);
          }
        };
      }
      await net.sender('a')(net.sent.first.$2);
      await settle();
      expect(host.accepted, {'a', 'b', 'c'});
      await host.startNow();
      await settle();
      for (final id in ['a', 'b', 'c']) {
        expect(sessions[id]!.phase, SessionPhase.playing, reason: id);
        expect(sessions[id]!.seats, ['a', 'b', 'c']);
      }
      expect(sessions['d']!.phase, SessionPhase.over);
      // Everyone answers the first question.
      for (final id in ['a', 'b', 'c']) {
        await sessions[id]!.play({'o': 0});
      }
      await settle();
      for (final id in ['a', 'b', 'c']) {
        expect((sessions[id]!.engine as Quiz).round, 1, reason: id);
      }
    });

    test('a flood of packets from one phone ends the game', () async {
      final (a, _, _) = await twoPlayer('tictactoe');
      for (var i = 0; i < 300; i++) {
        a.handle('b', {'t': 'mv', 'gid': a.gid, 'n': 99 + i, 'mv': {'c': 1}});
      }
      expect(a.active, isFalse);
      expect(a.cheater, 1);
    });

    test('invitations are malformed-proof', () {
      final spec = gameByKey('chess')!;
      GameSession? inv(Map<String, dynamic> p) => GameSession.fromInvite(from: 'b', p: p, kind: spec, me: 'a', send: (p, {to}) async {});
      final good = {'t': 'inv', 'gid': 'abcdef0123456789', 'key': 'chess', 'seats': ['b', 'a'], 'c': commitHash('s', 't')};
      expect(inv(good), isNotNull);
      expect(inv({...good, 'seats': ['a', 'b']}), isNull, reason: 'the host must be the sender');
      expect(inv({...good, 'seats': ['b', 'c']}), isNull, reason: 'we must be invited');
      expect(inv({...good, 'seats': ['b', 'a', 'c']}), isNull, reason: 'chess is for two');
      expect(inv({...good, 'gid': 'not hex'}), isNull);
      expect(inv({...good, 'c': 'short'}), isNull);
    });
  });

  group('the games hub', () {
    test("an invite to a game that's off is turned down", () async {
      final sent = <Map<String, dynamic>>[];
      final hub = GameHub(me: 'a', people: ['b'], send: (p, {to}) async => sent.add(p), flags: FeatureFlags({gamesFlag: const FlagView(on: true)}));
      hub.handle('b', {'t': 'inv', 'gid': 'abcdef0123456789', 'key': 'chess', 'seats': ['b', 'a'], 'c': commitHash('s', 't')});
      expect(sent.single['t'], 'dec');
      expect(hub.current, isNull);
    });

    test('packets from someone not in the chat are ignored', () {
      final hub = GameHub(me: 'a', people: ['b'], send: (p, {to}) async {}, flags: allGames());
      hub.handle('mallory', {'t': 'inv', 'gid': 'abcdef0123456789', 'key': 'chess', 'seats': ['mallory', 'a'], 'c': commitHash('s', 't')});
      expect(hub.current, isNull);
    });

    test('only one game at a time, and no games when the umbrella flag is off', () {
      final hub = GameHub(me: 'a', people: ['b'], send: (p, {to}) async {}, flags: allGames());
      expect(hub.start(gameByKey('chess')!), isNotNull);
      expect(hub.start(gameByKey('ludo')!), isNull);
      final off = GameHub(me: 'a', people: ['b'], send: (p, {to}) async {}, flags: FeatureFlags({for (final g in gameCatalog) g.flag: const FlagView(on: true)}));
      expect(off.available(), isEmpty);
    });

    test('group sizes decide which games show', () {
      final hub = GameHub(me: 'a', people: ['b', 'c', 'd', 'e'], send: (p, {to}) async {}, flags: allGames());
      final keys = hub.available().map((g) => g.key).toSet();
      expect(keys, contains('quiz'));
      expect(keys, isNot(contains('chess')));
      expect(keys, isNot(contains('ludo')), reason: 'ludo is for up to four');
    });

    test('there are at least 25 games and the 10 coin games are two-player', () {
      expect(gameCatalog.length, greaterThanOrEqualTo(25));
      expect(gameCatalog.map((g) => g.key).toSet().length, gameCatalog.length);
      final rated = gameCatalog.where((g) => g.rated).toList();
      expect(rated.length, 10);
      expect(rated.every((g) => g.maxPlayers == 2), isTrue);
    });
  });
}

List<List<int>> ensureFleetFor(GameSession s) {
  final f = s.private['fleet'];
  if (f is List<List<int>>) return f;
  final fleet = HiddenFleet.randomFleet(GameRng.fromString(randomHex()));
  s.private['fleet'] = fleet;
  s.private['salt'] = randomHex();
  return fleet;
}
