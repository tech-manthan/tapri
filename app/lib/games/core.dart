import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// How a game ended.
class GameResult {
  /// Seats that won. Empty with [draw] false means nobody won (an abandoned
  /// game, or a party game with no winner).
  final List<int> winners;
  final bool draw;

  /// Points per seat, for games that keep score.
  final Map<int, int> scores;

  /// A short line for the chat, like "X got three in a row".
  final String summary;

  /// Set when a phone sent a move the rules don't allow: the game stops there.
  final int? brokeRules;

  const GameResult({this.winners = const [], this.draw = false, this.scores = const {}, this.summary = '', this.brokeRules});

  bool won(int seat) => winners.contains(seat);
}

/// One move as the game log keeps it.
class LoggedMove {
  final int seat;
  final Map<String, dynamic> mv;
  const LoggedMove(this.seat, this.mv);
  Map<String, dynamic> toJson() => {'seat': seat, 'mv': mv};
}

/// The rules of one game. Every phone in the game runs the same engine with
/// the same seed and checks every move it receives, so a phone that sends a
/// move the rules don't allow is caught by everyone else.
///
/// Engines only hold what everyone in the game may see. A player's own
/// secrets (their hidden fleet, the word they're drawing) stay in that
/// player's view and are only committed to here as a hash.
abstract class GameEngine {
  final int seats;
  final GameRng rng;
  GameEngine(this.seats, this.rng);

  /// The seat whose move it is in a turn-based phase. Null when the game is
  /// over or during a sealed round.
  int? get turn;

  /// Seats that must each send one sealed move this round (rock paper
  /// scissors, quiz answers). Empty outside sealed rounds.
  Set<int> get sealedSeats => const {};

  /// Null when [mv] by [seat] is allowed right now, otherwise why not.
  String? check(int seat, Map<String, dynamic> mv);

  /// Plays a move that [check] allowed.
  void apply(int seat, Map<String, dynamic> mv);

  GameResult? get result;

  bool get over => result != null;
}

// Small helpers for reading moves. Moves come from the other phone, so
// nothing about their shape is trusted.
int? mvInt(Map<String, dynamic> mv, String k, {int min = -1 << 30, int max = 1 << 30}) {
  final v = mv[k];
  if (v is! int || v < min || v > max) return null;
  return v;
}

String? mvStr(Map<String, dynamic> mv, String k, {int maxLen = 200}) {
  final v = mv[k];
  if (v is! String || v.length > maxLen) return null;
  return v;
}

String? mvAction(Map<String, dynamic> mv) => mvStr(mv, 'a', maxLen: 16);

/// Deterministic random numbers from the game's shared seed (xoshiro128**).
/// Uses 32-bit arithmetic only, so every phone gets the same numbers.
class GameRng {
  int _a, _b, _c, _d;

  GameRng._(this._a, this._b, this._c, this._d);

  factory GameRng.fromSeed(List<int> seed) {
    final h = sha256.convert(seed).bytes;
    int word(int i) => (h[i] << 24 | h[i + 1] << 16 | h[i + 2] << 8 | h[i + 3]) & 0xFFFFFFFF;
    var r = GameRng._(word(0), word(4), word(8), word(12));
    if (r._a | r._b | r._c | r._d == 0) r = GameRng._(1, 2, 3, 4);
    return r;
  }

  factory GameRng.fromString(String s) => GameRng.fromSeed(utf8.encode(s));

  static int _rotl(int x, int k) => ((x << k) | (x >> (32 - k))) & 0xFFFFFFFF;

  /// A 32-bit unsigned number.
  int next32() {
    final result = (_rotl((_b * 5) & 0xFFFFFFFF, 7) * 9) & 0xFFFFFFFF;
    final t = (_b << 9) & 0xFFFFFFFF;
    _c ^= _a;
    _d ^= _b;
    _b ^= _c;
    _a ^= _d;
    _c ^= t;
    _d = _rotl(_d, 11);
    return result;
  }

  /// 0 <= n < [max], without modulo bias.
  int nextInt(int max) {
    if (max <= 0) throw ArgumentError('max must be positive');
    final limit = 0x100000000 - (0x100000000 % max);
    while (true) {
      final v = next32();
      if (v < limit) return v % max;
    }
  }

  void shuffle<T>(List<T> list) {
    for (var i = list.length - 1; i > 0; i--) {
      final j = nextInt(i + 1);
      final t = list[i];
      list[i] = list[j];
      list[j] = t;
    }
  }

  /// [n] different items from [from], in random order.
  List<T> sample<T>(List<T> from, int n) {
    final copy = List<T>.of(from);
    shuffle(copy);
    return copy.take(n).toList();
  }
}

/// JSON with map keys sorted, so the same move always hashes the same.
String canonicalJson(Object? v) {
  Object? sort(Object? x) {
    if (x is Map) {
      final keys = x.keys.map((k) => k.toString()).toList()..sort();
      return {for (final k in keys) k: sort(x[k])};
    }
    if (x is List) return x.map(sort).toList();
    return x;
  }

  return jsonEncode(sort(v));
}

/// A commitment to a secret: sha256 of the secret and a random salt. The
/// salt stops the other side guessing short secrets (a quiz answer, R/P/S).
String commitHash(Object? secret, String salt) => sha256.convert(utf8.encode('${canonicalJson(secret)}|$salt')).toString();

final _secure = Random.secure();

/// Random hex, for salts and seeds.
String randomHex([int bytes = 16]) {
  final b = Uint8List(bytes);
  for (var i = 0; i < bytes; i++) {
    b[i] = _secure.nextInt(256);
  }
  return b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
}

final _hex = RegExp(r'^[0-9a-f]{64}$');
bool isHash(Object? v) => v is String && _hex.hasMatch(v);

/// Text that players type into a game, trimmed and kept short.
String cleanGameText(String s, {int max = 120}) {
  final t = s.replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), ' ').trim().replaceAll(RegExp(r'\s+'), ' ');
  return t.length > max ? t.substring(0, max) : t;
}

/// Lower case letters and digits only, for comparing guesses.
String normalizeGuess(String s) {
  var t = s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u0900-\u097f ]'), ' ').trim().replaceAll(RegExp(r'\s+'), ' ');
  for (final a in const ['the ', 'a ', 'an ']) {
    if (t.startsWith(a)) t = t.substring(a.length);
  }
  return t.replaceAll(' ', '');
}

/// Result helper: the seats with the top score win; a tie for top is a draw.
GameResult byScore(Map<int, int> scores, String Function(List<int> winners, bool draw) describe) {
  if (scores.isEmpty) return GameResult(draw: true, summary: describe(const [], true));
  final top = scores.values.reduce(max);
  final winners = [for (final e in scores.entries) if (e.value == top) e.key]..sort();
  final draw = winners.length > 1;
  return GameResult(winners: draw ? const [] : winners, draw: draw, scores: Map.of(scores), summary: describe(winners, draw));
}
