import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/core/flags.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/services/auth_service.dart';
import 'package:tapri/services/chat_transport.dart';

void main() {
  group('phone numbers', () {
    test('accepts Indian mobiles in common forms', () {
      expect(normalizeIndianPhone('98765 43210'), '+919876543210');
      expect(normalizeIndianPhone('+91 98765-43210'), '+919876543210');
      expect(normalizeIndianPhone('09876543210'), '+919876543210');
    });
    test('rejects others', () {
      expect(normalizeIndianPhone('12345'), isNull);
      expect(normalizeIndianPhone('5876543210'), isNull);
      expect(normalizeIndianPhone('987654321012'), isNull);
    });
  });

  test('age counts birthdays correctly', () {
    expect(ageOn(DateTime(2008, 12, 19), DateTime(2026, 12, 18)), 17);
    expect(ageOn(DateTime(2008, 12, 18), DateTime(2026, 12, 18)), 18);
  });

  test('match states parse', () {
    expect(MatchState.fromJson({'status': 'waiting', 'online': 4, 'ai_buddy_offer': true}), isA<Waiting>());
    expect(MatchState.fromJson({'status': 'idle'}), isA<Idle>());
    final m = MatchState.fromJson({
      'status': 'matched',
      'room_id': 'r1',
      'mode': 'text',
      'livekit_url': 'ws://x',
      'token': 't',
      'peer': {'id': 'p', 'nickname': 'Asha', 'avatar': 'kite', 'interests': ['Music']},
      'shared_interests': ['Music'],
    });
    expect(m, isA<Matched>());
    expect((m as Matched).match.peer.nickname, 'Asha');
    expect(m.match.icebreaker, isNull);
  });

  test('flags: unknown is off, locked is shown but not usable', () {
    final f = FeatureFlags.fromJson({
      'moods': {'on': true, 'locked': false, 'tier': 'free', 'config': {}},
      'region_age_filters': {'on': true, 'locked': true, 'locked_reason': 'plus', 'tier': 'plus', 'config': {}},
      'rewarded_ads': {'on': true, 'locked': false, 'tier': 'free', 'config': {'skips_per_ad': 5}},
    });
    expect(f.usable('moods'), isTrue);
    expect(f['region_age_filters'].showLocked, isTrue);
    expect(f.usable('region_age_filters'), isFalse);
    expect(f.usable('video_chat'), isFalse);
    expect(f['rewarded_ads'].cfg<int>('skips_per_ad', 1), 5);
  });

  group('chat wire', () {
    test('round trips a message', () {
      final at = DateTime.utc(2026, 1, 1);
      final e = ChatWire.decode(ChatWire.message('1', 'hello', at));
      expect(e, isA<PeerMessage>());
      expect((e as PeerMessage).text, 'hello');
    });
    test('drops malformed or oversized packets', () {
      expect(ChatWire.decode([1, 2, 3]), isNull);
      expect(ChatWire.decode('{"t":"msg","id":1,"text":"x"}'.codeUnits), isNull);
      expect(ChatWire.decode('{"t":"msg","id":"1","text":"   "}'.codeUnits), isNull);
      expect(ChatWire.decode('[1,2]'.codeUnits), isNull);
      expect(ChatWire.decode(List.filled(9000, 32)), isNull);
    });
    test('cuts long text', () {
      final e = ChatWire.decode(ChatWire.message('1', 'a' * 5000, DateTime.now())) as PeerMessage;
      expect(e.text.length, ChatWire.maxText);
    });
  });

  test('report payload labels sides', () {
    final m = ChatMessage(id: '1', mine: true, text: 'hi', at: DateTime.utc(2026));
    expect(m.toReportJson(), {'from': 'me', 'text': 'hi', 'at': DateTime.utc(2026).millisecondsSinceEpoch});
  });
}
