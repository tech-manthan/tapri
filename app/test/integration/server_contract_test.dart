// Runs the app's own API code against a real Tapri server.
//   TAPRI_SERVER=http://127.0.0.1:8080 flutter test test/integration
// The server must run with OTP_PROVIDER=dev (every code is 123456).
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/core/api.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/services/auth_service.dart';
import 'package:tapri/services/tapri_api.dart';

void main() {
  final base = Platform.environment['TAPRI_SERVER'];
  final skip = base == null ? 'Set TAPRI_SERVER to run against a real server' : null;
  final rand = Random();

  String phone() => '+919${List.generate(9, (_) => rand.nextInt(10)).join()}';
  String device() => List.generate(32, (_) => rand.nextInt(16).toRadixString(16)).join();

  Future<TapriApi> newUser(String nick) async {
    final client = ApiClient(base!);
    final auth = ServerPhoneAuth(client);
    final p = phone();
    await auth.sendCode(p);
    final r = await auth.verify(p, '123456', device());
    expect(r.newUser, isTrue);
    expect(r.me.needsBirthDate, isTrue);
    client.token = r.token;
    final api = TapriApi(client);
    final me = await api.updateProfile(
      dateOfBirth: DateTime(1999, 3, 14),
      acceptRulesVersion: 1,
      nickname: nick,
      avatar: 'kite',
      interests: ['Cricket', 'Music', 'Movies'],
      languages: ['Hindi'],
    );
    expect(me.profileComplete, isTrue, reason: 'missing: ${me.missing}');
    return api;
  }

  test('sign up, config, match two people, report, leave', () async {
    final a = await newUser('Alpha');
    final b = await newUser('Bravo');

    final cfg = await a.config();
    expect(cfg.me.nickname, 'Alpha');
    expect(cfg.flags['banner_ads'].on, isA<bool>());

    final first = await a.join();
    expect(first, isA<Waiting>());
    final second = await b.join();
    expect(second, isA<Matched>());
    final mb = (second as Matched).match;
    final pa = await a.poll();
    expect(pa, isA<Matched>());
    final ma = (pa as Matched).match;
    expect(ma.roomId, mb.roomId);
    expect(ma.peer.nickname, 'Bravo');
    expect(ma.sharedInterests.toSet(), {'Cricket', 'Music', 'Movies'});

    await a.report(
      roomId: ma.roomId,
      userId: ma.peer.id,
      reason: 'harassment',
      lastMessages: [ChatMessage(id: '1', mine: false, text: 'rude thing', at: DateTime.now())],
    );
    final left = await a.leave(ma.roomId, 'report');
    expect(left, anyOf(isNull, isA<int>()));
  }, skip: skip);

  test('an under-18 birth date is refused', () async {
    final client = ApiClient(base!);
    final auth = ServerPhoneAuth(client);
    final p = phone();
    await auth.sendCode(p);
    final r = await auth.verify(p, '123456', device());
    client.token = r.token;
    final now = DateTime.now();
    await expectLater(
      TapriApi(client).updateProfile(dateOfBirth: DateTime(now.year - 15, 1, 1), acceptRulesVersion: 1),
      throwsA(isA<ApiException>()),
    );
  }, skip: skip);
}
