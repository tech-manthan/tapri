import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A tiny in-memory stand-in for the Tapri server, enough for widget tests.
class FakeServer {
  bool dobSet = false;
  bool rules = false;
  String? nickname;
  String avatar = 'chai';
  List<String> interests = [];
  int skipsLeft = 20;
  int coins = 0;
  final giftsSent = <String>[];
  Map<String, dynamic>? lastReport;
  Map<String, dynamic>? lastPurchase;
  final calls = <String>[];
  final owned = <String>{};
  final leaveReasons = <String>[];
  final flags = <String, Map<String, dynamic>>{
    'banner_ads': {'on': true, 'locked': false, 'tier': 'free', 'config': {}},
    'report_attach_messages': {'on': true, 'locked': false, 'tier': 'free', 'config': {}},
  };

  Map<String, dynamic> me() {
    final missing = [
      if (!dobSet) 'date_of_birth',
      if (nickname == null) 'nickname',
      if (interests.length < 3) 'interests',
      if (!rules) 'rules',
    ];
    return {
      'id': 'me-1',
      'nickname': nickname,
      'avatar': avatar,
      'interests': interests,
      'languages': ['Hindi'],
      'karma': 100,
      'coins': coins,
      'plus': false,
      'verified': false,
      'missing': missing,
      'profile_complete': missing.isEmpty,
      'status': missing.isEmpty ? 'active' : 'pending',
      'rules_accepted': rules,
    };
  }

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  late final client = MockClient((req) async {
    final path = req.url.path.replaceFirst('/v1', '');
    calls.add('${req.method} $path');
    final body = req.body.isEmpty ? <String, dynamic>{} : (jsonDecode(req.body) as Map).cast<String, dynamic>();
    switch ('${req.method} $path') {
      case 'POST /auth/otp':
        return _json({'sent': true, 'resend_after_secs': 30});
      case 'POST /auth/verify':
        if (body['code'] != '123456') return _json({'error': 'bad_code', 'message': "That code isn't right."}, 400);
        return _json({'token': 'tok', 'new_user': true, 'me': me()});
      case 'GET /config':
        return _json({
          'me': me(),
          'flags': flags,
          'limits': {'free_skips_per_day': 20, 'skips_left': skipsLeft, 'skip_cooldown_secs': 3},
          'online': 42,
          'rules_version': 1,
          'moderation': {'extra_blocked_words': []},
        });
      case 'PUT /me/profile':
        if (body['date_of_birth'] != null) {
          final dob = DateTime.parse(body['date_of_birth'] as String);
          if (DateTime.now().difference(dob).inDays < 18 * 365) {
            return _json({'error': 'under_18', 'message': 'Tapri is only for people 18 and over.'}, 403);
          }
          dobSet = true;
        }
        if (body['accept_rules_version'] != null) rules = true;
        if (body['nickname'] != null) nickname = body['nickname'] as String;
        if (body['avatar'] != null) avatar = body['avatar'] as String;
        if (body['interests'] != null) interests = (body['interests'] as List).cast<String>();
        return _json(me());
      case 'POST /match/join':
        return _json({
          'status': 'matched',
          'room_id': 'room-1',
          'mode': body['mode'] ?? 'text',
          'livekit_url': 'ws://local',
          'token': 'lk',
          'peer': {'id': 'peer-1', 'nickname': 'Asha', 'avatar': 'kite', 'interests': ['Music']},
          'shared_interests': ['Music'],
        });
      case 'POST /match/leave':
        leaveReasons.add('${body['reason']}');
        if (body['reason'] == 'skip') skipsLeft--;
        return _json({'ended': true, 'skips_left': skipsLeft});
      case 'POST /match/cancel':
        return _json({'status': 'idle'});
      case 'POST /reports':
        lastReport = body;
        return _json({'reported': true, 'id': 'rep-1', 'blocked': true});
      case 'POST /blocks':
        return _json({'blocked': true});
      case 'POST /purchases/verify':
        lastPurchase = body;
        if (!(body['purchase_token'] as String).startsWith('test_')) {
          return _json({'error': 'purchase_invalid', 'message': "Google Play doesn't know this purchase."}, 400);
        }
        return _json({'plus': true, 'coins': 0});
      case 'GET /gifts':
        return _json({
          'coins': coins,
          'gifts': [
            {'key': 'chai', 'name': 'Chai', 'emoji': '☕', 'cost': 10},
            {'key': 'rose', 'name': 'Rose', 'emoji': '🌹', 'cost': 30},
          ],
        });
      case 'POST /gifts':
        final cost = body['gift_key'] == 'chai' ? 10 : 30;
        if (coins < cost) return _json({'error': 'not_enough_coins', 'message': "You don't have enough coins."}, 400);
        coins -= cost;
        giftsSent.add(body['gift_key'] as String);
        return _json({'sent': body['gift_key'], 'coins': coins});
      case 'POST /me/logout':
        return _json({'ok': true});
      case 'GET /store':
        return _json({
          'coins': coins,
          'items': [
            {'key': 'skin_mint', 'kind': 'skin', 'name': 'Mint', 'cost': 40, 'data': {'mine': '#11AA77', 'theirs': '#EEFFEE'}, 'owned': owned.contains('skin_mint')},
            {'key': 'theme_dusk', 'kind': 'theme', 'name': 'Dusk', 'cost': 60, 'data': {'card': '#33224A'}, 'owned': false},
            {'key': 'voice_robot', 'kind': 'voice_filter', 'name': 'Robot', 'cost': 80, 'data': {'effect': 'robot'}, 'owned': false},
          ],
          'chat_skin': null,
          'profile_theme': null,
        });
      case 'POST /store/buy':
        if (coins < 40) return _json({'error': 'not_enough_coins', 'message': "You don't have enough coins."}, 400);
        coins -= 40;
        owned.add(body['key'] as String);
        return _json({'coins': coins});
      case 'GET /icebreakers':
        return _json({'icebreakers': [{'id': 1, 'text': 'Chai or coffee?'}]});
      case 'GET /events':
        return _json({'events': [
          {'id': 'e1', 'title': 'Cricket night', 'emoji': '🏏', 'starts_at': '2026-01-01T00:00:00Z', 'ends_at': '2030-01-01T00:00:00Z', 'live': true},
        ]});
      case 'GET /rooms/room1':
        return _json({'room_id': 'room1', 'members': [
          {'id': 'me-1', 'nickname': nickname, 'speaker': false},
          {'id': 'u2', 'nickname': 'Ravi', 'speaker': true},
        ]});
      case 'POST /rooms/room1/leave':
        return _json({'left': true});
      case 'GET /rooms':
        return _json({
          'rooms': [{'room_id': 'room1', 'topic': 'Cricket', 'language': 'Hindi', 'people': 3, 'max': 10, 'host': 'Ravi'}],
          'topics': ['Cricket', 'Movies'],
          'languages': ['Hindi', 'English'],
        });
    }
    return _json({'error': 'not_found', 'message': 'Not found'}, 404);
  });
}
