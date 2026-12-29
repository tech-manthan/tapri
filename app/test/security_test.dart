import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/config.dart';
import 'package:tapri/core/content_filter.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/services/ads.dart';
import 'package:tapri/services/billing.dart';
import 'package:tapri/services/chat_transport.dart';
import 'package:tapri/state/chat_controller.dart';
import 'package:tapri/core/flags.dart';
import 'package:tapri/games/catalog.dart';
import 'package:tapri/games/hub.dart';
import 'package:tapri/services/media.dart';

// Tests for the app-side fixes from the security review (docs/security/report.md).

MatchFound match() => const MatchFound(
      roomId: 'r1',
      mode: 'text',
      livekitUrl: 'ws://local',
      token: 't',
      peer: Peer(id: 'p', nickname: 'Asha', avatar: 'kite'),
    );

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  test('V24: messages that skip the sender filter are hidden on arrival, but reports keep them', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    await a.start();
    await pump();
    final at = DateTime.now();
    await theirs.sendMessage('1', 'call me 9876543210', at);
    await theirs.sendMessage('2', 'join t.me/somegroup', at);
    await theirs.sendMessage('3', 'hello there', at);
    await pump();

    expect(a.messages.map((m) => m.shown), [
      'Message hidden: it had a phone number.',
      'Message hidden: it had a link.',
      'hello there',
    ]);
    // Moderators still see what was really sent.
    expect(a.lastForReport().map((m) => m.toReportJson()['text']),
        ['call me 9876543210', 'join t.me/somegroup', 'hello there']);
    a.dispose();
  });

  test('V25: rewarded ads carry the account tag for the signed callback', () {
    final tag = accountTagFor('7c9e6679-7425-40de-944b-e07fc1f90ae7');
    expect(tag, '7c9e6679742540de944be07fc1f90ae7');
    expect(rewardOptionsFor(tag)?.userId, tag);
    expect(rewardOptionsFor(null), isNull);
    expect(rewardOptionsFor(''), isNull);
  });

  test('V26: a release build refuses a plain-http server', () {
    expect(AppConfig.checkApiUrl('http://api.tapri.app', release: true), isNotNull);
    expect(AppConfig.checkApiUrl('https://api.tapri.app', release: true), isNull);
    expect(AppConfig.checkApiUrl('http://10.0.2.2:8080', release: false), isNull);
    expect(AppConfig.checkApiUrl('ftp://x', release: false), isNotNull);
    expect(AppConfig.checkApiUrl('nonsense', release: true), isNotNull);
  });

  // Round 2.

  test('R2: leaving hangs up straight after the goodbye', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    await a.start();
    await pump();
    expect(mine.hungUp, isFalse);
    await a.leave('skip');
    expect(mine.hungUp, isTrue, reason: 'staying in the room would make the other person look like the one who left');
    a.dispose();
  });

  test('R2: Android blocks screenshots and screen recording of chats', () {
    final activity = File('android/app/src/main/kotlin/in/tapri/tapri/MainActivity.kt').readAsStringSync();
    expect(activity, contains('FLAG_SECURE'));
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:allowBackup="false"'));
    expect(manifest, contains('android:usesCleartextTraffic="false"'));
    expect(RegExp('android:exported="true"').allMatches(manifest).length, 1, reason: 'only the launcher screen');
  });

  // Round 3.

  test('R3: our own hang-up is not taken for the other person leaving', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    await a.start();
    await pump();
    await a.leave('skip');
    await pump();
    expect(a.endReason, 'skip', reason: "a 'disconnected' here would make the app tell the server the other person left");
    a.dispose();
  });

  test('R3: release builds refuse the public debug signing key', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('No release signing key'));
    expect(gradle, contains('allowDebugSigning'));
  });

  test('R3 fuzz: any packet from the other phone decodes or is dropped, never crashes', () {
    final r = Random(7);
    final shapes = <List<int> Function()>[
      () => List.generate(r.nextInt(300), (_) => r.nextInt(256)),
      () => utf8.encode(jsonEncode({'t': ['msg', 'gift', 'bye', 'typing', 'x'][r.nextInt(5)], 'id': r.nextInt(9), 'text': 'a' * r.nextInt(3000), 'at': r.nextDouble()})),
      () => utf8.encode(jsonEncode({'t': 'msg', 'id': null, 'text': [1, 2], 'at': 'never'})),
      () => utf8.encode('[' * r.nextInt(5000)),
      () => List.filled(9000, 65),
    ];
    for (var i = 0; i < 20000; i++) {
      final ev = ChatWire.decode(shapes[i % shapes.length]());
      if (ev is PeerMessage) expect(ev.text.length, lessThanOrEqualTo(ChatWire.maxText));
    }
  });

  test('R3 fuzz: the content filter never crashes on random text', () {
    final r = Random(11);
    final f = ContentFilter();
    for (var i = 0; i < 20000; i++) {
      final s = String.fromCharCodes(List.generate(r.nextInt(200), (_) => r.nextInt(0x3000) + 1));
      f.check(s);
    }
  });

  test('R4 fuzz: random game packets never crash a game or let a cheat through', () async {
    final r = Random(4);
    final all = {for (final g in gameCatalog) 'game_${g.key}': {'on': true, 'locked': false, 'tier': 'free', 'config': {}}};
    final flags = FeatureFlags.fromJson({...all, 'icebreakers': {'on': true, 'locked': false, 'tier': 'free', 'config': {}}});
    Object junk(int depth) => switch (r.nextInt(depth > 2 ? 5 : 8)) {
          0 => r.nextInt(1 << 31) - (1 << 30),
          1 => String.fromCharCodes(List.generate(r.nextInt(30), (_) => r.nextInt(0x2FFF) + 1)),
          2 => r.nextBool(),
          3 => r.nextDouble() * 1e9,
          4 => ['inv', 'acc', 'dec', 'go', 'seed', 'mv', 'sc', 'sr', 'x', 'quit'][r.nextInt(10)],
          5 => [for (var i = 0; i < r.nextInt(6); i++) junk(depth + 1)],
          _ => {for (var i = 0; i < r.nextInt(6); i++) ['t', 'g', 'k', 'n', 'm', 'h', 's', 'seats', 'c'][r.nextInt(9)]: junk(depth + 1)},
        };
    var sent = 0;
    for (final spec in gameCatalog) {
      final hub = GameHub(me: 'me', people: ['them'], send: (p, {to}) async => sent++, flags: flags);
      // Start a real game so packets hit a live session, then throw junk at it.
      final s = hub.start(spec);
      for (var i = 0; i < 800; i++) {
        final p = <String, dynamic>{'t': junk(0), 'g': r.nextBool() ? s?.gid : junk(0)};
        for (var k = 0; k < r.nextInt(5); k++) {
          p[['k', 'n', 'm', 'h', 's', 'seats', 'c', 'mv'][r.nextInt(8)]] = junk(1);
        }
        hub.handle(r.nextBool() ? 'them' : 'stranger', p);
      }
      await Future<void>.delayed(Duration.zero);
      // The invite was never accepted, so no game started and nobody won.
      expect(s == null || s.result == null || s.result!.winners.isEmpty, isTrue, reason: '${spec.key}: junk must never win');
      hub.endAll();
    }
    expect(sent, greaterThan(0));
  });

  test('R4: a JPEG header reader survives random bytes', () {
    final r = Random(5);
    for (var i = 0; i < 20000; i++) {
      final b = Uint8List.fromList([0xFF, 0xD8, for (var j = 0; j < r.nextInt(300); j++) r.nextBool() ? 0xFF : r.nextInt(256)]);
      jpegSize(b);
    }
  });
}
