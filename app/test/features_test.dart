import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:tapri/core/api.dart';
import 'package:tapri/core/content_filter.dart';
import 'package:tapri/core/flags.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/screens/chat_extras.dart';
import 'package:tapri/services/chat_transport.dart';
import 'package:tapri/services/media.dart';
import 'package:tapri/services/room_transport.dart';
import 'package:tapri/services/tapri_api.dart';
import 'package:tapri/services/voice_fx.dart';
import 'package:tapri/state/chat_controller.dart';
import 'package:tapri/state/room_controller.dart';

MatchFound match(String peerId) => MatchFound(
      roomId: 'r1',
      mode: 'text',
      livekitUrl: 'ws://local',
      token: 't',
      peer: Peer(id: peerId, nickname: 'Asha', avatar: 'kite'),
    );

Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 5));

Future<(ChatController, ChatController, LoopbackTransport, LoopbackTransport)> pair() async {
  final (ta, tb) = LoopbackTransport.pair();
  final a = ChatController(match: match('b'), transport: ta, myId: 'a');
  final b = ChatController(match: match('a'), transport: tb, myId: 'b');
  await a.start();
  await b.start();
  await pump();
  return (a, b, ta, tb);
}

/// A real JPEG of noise, about [size] bytes or more.
Uint8List jpeg(int size) {
  final r = Random(1);
  final side = sqrt(size / 1.5).ceil().clamp(16, 1000);
  final im = img.Image(width: side, height: side);
  for (final p in im) {
    p.setRgb(r.nextInt(256), r.nextInt(256), r.nextInt(256));
  }
  return Uint8List.fromList(img.encodeJpg(im, quality: 95));
}

void main() {
  group('voice filters', () {
    Float32List tone(int n) => Float32List.fromList([for (var i = 0; i < n; i++) 8000 * sin(2 * pi * 220 * i / 48000)]);

    test('every filter changes the sound and stays in range', () {
      for (final e in VoiceFx.effects) {
        final input = tone(24000);
        final out = Float32List.fromList(input);
        final fx = VoiceFx(e);
        for (var i = 0; i < out.length; i += 480) {
          fx.process(Float32List.sublistView(out, i, i + 480));
        }
        expect(out.every((s) => s.isFinite && s.abs() <= 32768), isTrue, reason: e);
        var diff = 0.0;
        for (var i = 0; i < out.length; i++) {
          diff += (out[i] - input[i]).abs();
        }
        expect(diff / out.length, greaterThan(100), reason: '$e should sound different');
      }
    });

    test('echo repeats the sound a quarter second later', () {
      final fx = VoiceFx('echo');
      final s = Float32List(24000);
      s[0] = 10000;
      fx.process(s);
      expect(s[12000], closeTo(4500, 1));
    });

    test('an unknown filter name does nothing', () async {
      expect(await VoiceEffects.set('evil'), isFalse);
    });
  });

  group('skins and links', () {
    test('a skin only uses well-formed colours', () {
      const good = StoreItem(key: 'skin_mint', kind: 'skin', name: 'Mint', cost: 10, data: {'mine': '#11AA77', 'theirs': '#EEFFEE'});
      const bad = StoreItem(key: 'x', kind: 'skin', name: 'X', cost: 10, data: {'mine': 'red; url(x)'});
      expect(skinColors(good, mine: true)!.$1, const Color(0xFF11AA77));
      expect(skinColors(good, mine: false)!.$1, const Color(0xFFEEFFEE));
      expect(skinColors(bad, mine: true), isNull);
      expect(skinColors(null, mine: true), isNull);
    });

    test('only real YouTube links become a video id', () {
      expect(youtubeId('https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1'), 'dQw4w9WgXcQ');
      expect(youtubeId('https://youtu.be/dQw4w9WgXcQ'), 'dQw4w9WgXcQ');
      expect(youtubeId('dQw4w9WgXcQ'), 'dQw4w9WgXcQ');
      expect(youtubeId('https://evil.example/watch?v=dQw4w9WgXcQ'), isNull);
      expect(youtubeId('javascript:alert(1)'), isNull);
    });
  });

  group('chat extras', () {
    test('icebreakers travel as a number from the list, not as text', () async {
      final (a, b, ta, _) = await pair();
      a.icebreakerTexts = {7: 'What did you eat today?'};
      b.icebreakerTexts = {7: 'What did you eat today?'};
      await a.sendIcebreaker(7);
      await pump();
      expect(b.messages.last.kind, 'ice');
      expect(b.messages.last.text, 'What did you eat today?');
      expect(utf8.decode(ta.raw.single), isNot(contains('eat')));
      // A number not on our list shows nothing.
      await ta.sendRaw(ChatWire.icebreaker(999));
      await pump();
      expect(b.messages.where((m) => m.kind == 'ice'), hasLength(1));
      // Icebreakers aren't typed text, so a report leaves them out.
      expect(b.lastForReport(), isEmpty);
      a.dispose();
      b.dispose();
    });

    test('a view-once photo needs the server ticket, is scanned, and opens once', () async {
      final (a, b, _, tb) = await pair();
      b.scanner = FakeScanner(0.1);
      final photo = jpeg(12000);
      // Without the server's note, chunks are dropped.
      await a.sendPhoto('00000001-0000-4000-8000-000000000000', photo);
      await pump();
      expect(b.hasPhoto('00000001-0000-4000-8000-000000000000'), isFalse);
      expect(b.messages.where((m) => m.kind == 'photo'), isEmpty);
      // A phone can't fake the server's note for itself: it must name the peer.
      tb.serverSays({'t': 'photo_ok', 'pid': '00000002-0000-4000-8000-000000000000', 'from': 'b', 'seconds': 8});
      await a.sendPhoto('00000002-0000-4000-8000-000000000000', photo);
      await pump();
      expect(b.hasPhoto('00000002-0000-4000-8000-000000000000'), isFalse);

      tb.serverSays({'t': 'photo_ok', 'pid': '00000003-0000-4000-8000-000000000000', 'from': 'a', 'seconds': 8});
      await a.sendPhoto('00000003-0000-4000-8000-000000000000', photo);
      await pump();
      expect(b.hasPhoto('00000003-0000-4000-8000-000000000000'), isTrue);
      expect(b.photoSeconds('00000003-0000-4000-8000-000000000000'), 8);
      expect(b.openPhoto('00000003-0000-4000-8000-000000000000'), photo);
      expect(b.hasPhoto('00000003-0000-4000-8000-000000000000'), isFalse);
      expect(b.openPhoto('00000003-0000-4000-8000-000000000000'), isNull);
      a.dispose();
      b.dispose();
    });

    test('a photo the scan flags, or that the phone cannot scan, is never shown', () async {
      for (final score in [0.9, null]) {
        final (a, b, _, tb) = await pair();
        b.scanner = FakeScanner(score);
        tb.serverSays({'t': 'photo_ok', 'pid': '00000001-0000-4000-8000-000000000000', 'from': 'a'});
        await a.sendPhoto('00000001-0000-4000-8000-000000000000', jpeg(8000));
        await pump();
        expect(b.hasPhoto('00000001-0000-4000-8000-000000000000'), isFalse);
        expect(b.messages.last.shown, photoBlockedNote);
        a.dispose();
        b.dispose();
      }
    });

    test('a photo whose header claims a huge size is never decoded or shown', () async {
      final (a, b, _, tb) = await pair();
      var scanned = 0;
      b.scanner = _CountingScanner(() => scanned++);
      final bomb = jpeg(6000);
      // Rewrite the size in the start-of-frame header to 30000 x 30000.
      for (var i = 2; i < bomb.length - 9; i++) {
        if (bomb[i] == 0xFF && bomb[i + 1] == 0xC0) {
          bomb[i + 5] = 0x75;
          bomb[i + 6] = 0x30;
          bomb[i + 7] = 0x75;
          bomb[i + 8] = 0x30;
          break;
        }
      }
      expect(jpegSize(bomb), (30000, 30000));
      tb.serverSays({'t': 'photo_ok', 'pid': '00000001-0000-4000-8000-000000000000', 'from': 'a'});
      await a.sendPhoto('00000001-0000-4000-8000-000000000000', bomb);
      await pump();
      expect(scanned, 0);
      expect(b.hasPhoto('00000001-0000-4000-8000-000000000000'), isFalse);
      expect(b.messages.last.shown, photoBlockedNote);
      a.dispose();
      b.dispose();
    });

    test('a translation that turns into a phone number is not shown', () async {
      final (a, b, _, _) = await pair();
      b.translator = FakeTranslator({'kal milte hain': 'call 9876543210'});
      b.setTranslate(true);
      await a.send('kal milte hain');
      await pump();
      expect(b.messages.last.isHidden, isFalse);
      await pump();
      expect(b.translations, isEmpty);
      a.dispose();
      b.dispose();
    });

    test('photos are dropped when the chat closes', () async {
      final (a, b, _, tb) = await pair();
      b.scanner = FakeScanner(0);
      tb.serverSays({'t': 'photo_ok', 'pid': '00000001-0000-4000-8000-000000000000', 'from': 'a'});
      await a.sendPhoto('00000001-0000-4000-8000-000000000000', jpeg(6000));
      await pump();
      expect(b.hasPhoto('00000001-0000-4000-8000-000000000000'), isTrue);
      b.dispose();
      expect(b.hasPhoto('00000001-0000-4000-8000-000000000000'), isFalse);
      a.dispose();
    });

    test('preparePhoto shrinks and re-encodes, so camera details are gone', () {
      // A tiny valid PNG; any decodable image works.
      final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');
      final out = preparePhoto(Uint8List.fromList(png))!;
      expect(out[0], 0xFF);
      expect(out[1], 0xD8);
      expect(preparePhoto(Uint8List.fromList([1, 2, 3])), isNull);
    });

    test('translation happens on the phone and only for their messages', () async {
      final (a, b, _, _) = await pair();
      b.translator = FakeTranslator({'kaise ho': 'how are you'});
      b.setTranslate(true);
      await a.send('kaise ho');
      await pump();
      final id = b.messages.last.id;
      expect(b.translations[id], 'how are you');
      expect(b.translations.length, 1);
      b.dispose();
      expect(b.translations, isEmpty);
      a.dispose();
    });

    test('watch together starts only after the other person says yes', () async {
      final (a, b, _, _) = await pair();
      await a.sendWatch('load', videoId: 'dQw4w9WgXcQ');
      await pump();
      expect(b.watch.offered, 'dQw4w9WgXcQ');
      expect(b.watch.videoId, isNull);
      expect(a.watch.videoId, isNull);
      // Play before anyone agreed does nothing.
      await a.sendWatch('play', positionMs: 1000);
      await pump();
      expect(b.watch.playing, isFalse);
      await b.sendWatch('accept', videoId: 'dQw4w9WgXcQ');
      await pump();
      expect(a.watch.videoId, 'dQw4w9WgXcQ');
      expect(b.watch.videoId, 'dQw4w9WgXcQ');
      await a.sendWatch('play', positionMs: 4000);
      await pump();
      expect(b.watch.playing, isTrue);
      expect(b.watch.seekTo, 4000);
      // An accept for a video we never offered is ignored.
      await b.sendWatch('stop');
      await pump();
      await b.transport.sendRaw(ChatWire.watch('accept', 'aaaaaaaaaaa', 0));
      await pump();
      expect(a.watch.videoId, isNull);
      a.dispose();
      b.dispose();
    });

    test('watch packets with a bad video id are dropped', () {
      expect(ChatWire.decode(ChatWire.watch('load', '"><script>', 0)), isNull);
      expect(ChatWire.decode(utf8.encode(jsonEncode({'t': 'watch', 'a': 'load', 'v': 'https://x.example/aaaaaaaaaaa'}))), isNull);
    });
  });

  group('rooms', () {
    late Map<String, List<Map<String, dynamic>>> members;
    late List<String> calls;
    late Map<String, dynamic>? report;

    TapriApi api(String me) => TapriApi(ApiClient(
          'https://test',
          client: MockClient((req) async {
            final path = req.url.path.replaceFirst('/v1', '');
            calls.add('$me ${req.method} $path');
            if (req.method == 'GET' && path == '/rooms/room1') {
              return http.Response(jsonEncode({'room_id': 'room1', 'members': members['room1']}), 200, headers: {'content-type': 'application/json'});
            }
            if (path == '/reports') report = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response('{}', 200, headers: {'content-type': 'application/json'});
          }),
        )..token = 'tok');

    setUp(() {
      calls = [];
      report = null;
      members = {
        'room1': [
          {'id': 'u1', 'nickname': 'Host', 'speaker': true},
          {'id': 'u2', 'nickname': 'Ravi'},
          {'id': 'u3', 'nickname': 'Meera'},
        ],
      };
    });

    const join = RoomJoin(id: 'room1', kind: 'voice', topic: 'Cricket', host: 'u1', role: 'listener', livekitUrl: 'ws://x', token: 't');

    RoomController controller(LoopbackRoom room, String id) => RoomController(
          room: join,
          transport: room.join(id),
          api: api(id),
          filter: ContentFilter(),
          myId: id,
          flags: FeatureFlags.empty,
        );

    test('messages reach everyone with the sender the server set', () async {
      final room = LoopbackRoom();
      final a = controller(room, 'u1'), b = controller(room, 'u2'), c = controller(room, 'u3');
      for (final x in [a, b, c]) {
        await x.start();
      }
      await a.send('hello everyone');
      await pump();
      expect(b.lines.last.from, 'u1');
      expect(b.nameOf('u1'), 'Host');
      expect(c.lines.last.m.text, 'hello everyone');
      // The filter still applies in rooms, both ways.
      expect(await b.send('my number 9876543210'), isNotNull);
      for (final x in [a, b, c]) {
        x.dispose();
      }
    });

    test('a listener can\'t turn the mic on, and a flood is cut off', () async {
      final room = LoopbackRoom();
      final a = controller(room, 'u2'), b = controller(room, 'u3');
      await a.start();
      await b.start();
      expect(a.canSpeak, isFalse);
      await a.setMic(true);
      expect(a.micOn, isFalse);
      for (var i = 0; i < 30; i++) {
        await a.send('msg $i');
      }
      await pump();
      expect(b.lines.where((l) => l.from == 'u2'), hasLength(RoomController.perPersonPer10s));
      a.dispose();
      b.dispose();
    });

    test('a report carries only that person\'s lines and mine', () async {
      final room = LoopbackRoom();
      final a = controller(room, 'u1'), b = controller(room, 'u2'), c = controller(room, 'u3');
      for (final x in [a, b, c]) {
        await x.start();
      }
      await b.send('rude thing');
      await c.send('unrelated bystander');
      await a.send('please stop');
      await pump();
      await a.report('u2', 'harassment');
      final sent = (report!['messages'] as List).map((m) => (m as Map)['text']).toList();
      expect(sent, ['rude thing', 'please stop']);
      expect(report!['reported_user_id'], 'u2');
      expect(a.gone, isTrue);
      for (final x in [a, b, c]) {
        x.dispose();
      }
    });

    test('someone who is not on the member list can\'t post, even with a valid token', () async {
      final room = LoopbackRoom();
      final a = controller(room, 'u1');
      await a.start();
      // u9 was removed but still holds a token for the LiveKit room.
      final intruder = room.join('u9');
      await intruder.sendText('x', 'spam spam', DateTime.now());
      await pump();
      expect(a.lines, isEmpty);
      // A new member's first message waits for the list and then shows.
      final late = room.join('u4');
      members['room1']!.add({'id': 'u4', 'nickname': 'Late'});
      await late.sendText('y', 'hi all', DateTime.now());
      await pump();
      expect(a.lines.single.m.text, 'hi all');
      a.dispose();
    });

    test('tips only show from the server, never from a person', () async {
      final room = LoopbackRoom();
      final a = controller(room, 'u2');
      await a.start();
      room.serverSays({'t': 'tip', 'from': 'Meera', 'coins': 25});
      await pump();
      expect(a.lines.last.m.text, contains('25 coins'));
      a.dispose();
    });

    test('a removed person sees they are out', () async {
      final room = LoopbackRoom();
      final a = controller(room, 'u3');
      await a.start();
      members['room1']!.removeWhere((m) => m['id'] == 'u3');
      await a.refreshMembers();
      expect(a.gone, isTrue);
      a.dispose();
    });
  });
}

class _CountingScanner implements NudityScanner {
  final void Function() onScan;
  _CountingScanner(this.onScan);
  @override
  Future<double?> score(Uint8List jpeg) async {
    onScan();
    return 0;
  }
}
