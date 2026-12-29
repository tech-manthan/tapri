import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/game_vectors.dart' as vectors;

/// shared/game_vectors.json is what the server's Rust rules replay. If the
/// Dart rules change, this fails until the file is written again with
/// `dart run tool/game_vectors.dart`, and the server's test then checks the
/// Rust rules still agree.
void main() {
  test('the shared game vectors still match the Dart rules', () {
    final list = jsonDecode(File('../shared/game_vectors.json').readAsStringSync()) as List;
    expect(list.length, greaterThan(200));
    for (final (i, raw) in list.indexed) {
      final g = (raw as Map).cast<String, dynamic>();
      final e = vectors.makers[g['game']]!();
      for (final m in (g['moves'] as List).cast<Map>()) {
        final seat = m['seat'] as int;
        final mv = (m['mv'] as Map).cast<String, dynamic>();
        expect(e.check(seat, mv), isNull, reason: 'vector $i ${g['game']} $mv');
        e.apply(seat, mv);
      }
      expect(e.over, isTrue, reason: 'vector $i');
      expect(e.result!.draw, g['draw'], reason: 'vector $i');
      expect(e.result!.winners, (g['winners'] as List).cast<int>(), reason: 'vector $i');
    }
  });
}
