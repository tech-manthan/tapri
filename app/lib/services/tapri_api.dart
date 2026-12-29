import '../core/api.dart';
import '../core/flags.dart';
import '../core/models.dart';

/// Everything the app reads at start from GET /v1/config.
class AppConfigData {
  final Me me;
  final FeatureFlags flags;
  final int freeSkipsPerDay;

  /// Null means no daily limit (Plus).
  final int? skipsLeft;
  final int online;
  final int rulesVersion;
  final List<String> extraBlockedWords;

  const AppConfigData({
    required this.me,
    required this.flags,
    this.freeSkipsPerDay = 20,
    this.skipsLeft,
    this.online = 0,
    this.rulesVersion = 1,
    this.extraBlockedWords = const [],
  });

  factory AppConfigData.fromJson(Map<String, dynamic> j) {
    final limits = (j['limits'] as Map?)?.cast<String, dynamic>() ?? const {};
    final moderation = (j['moderation'] as Map?)?.cast<String, dynamic>() ?? const {};
    return AppConfigData(
      me: Me.fromJson((j['me'] as Map).cast<String, dynamic>()),
      flags: FeatureFlags.fromJson((j['flags'] as Map?)?.cast<String, dynamic>() ?? const {}),
      freeSkipsPerDay: (limits['free_skips_per_day'] as num?)?.toInt() ?? 20,
      skipsLeft: (limits['skips_left'] as num?)?.toInt(),
      online: (j['online'] as num?)?.toInt() ?? 0,
      rulesVersion: (j['rules_version'] as num?)?.toInt() ?? 1,
      extraBlockedWords: ((moderation['extra_blocked_words'] as List?) ?? const []).map((e) => e.toString()).toList(),
    );
  }
}

/// Typed calls to the Tapri server, other than sign-in.
class TapriApi {
  final ApiClient api;
  TapriApi(this.api);

  Future<AppConfigData> config() async => AppConfigData.fromJson(await api.get('/config'));

  Future<Me> updateProfile({
    String? nickname,
    String? avatar,
    DateTime? dateOfBirth,
    int? acceptRulesVersion,
    List<String>? interests,
    List<String>? languages,
    String? region,
  }) async {
    final body = <String, dynamic>{
      'nickname': ?nickname,
      'avatar': ?avatar,
      if (dateOfBirth != null)
        'date_of_birth':
            '${dateOfBirth.year.toString().padLeft(4, '0')}-${dateOfBirth.month.toString().padLeft(2, '0')}-${dateOfBirth.day.toString().padLeft(2, '0')}',
      'accept_rules_version': ?acceptRulesVersion,
      'interests': ?interests,
      'languages': ?languages,
      'region': ?region,
    };
    return Me.fromJson(await api.put('/me/profile', body));
  }

  Future<void> logout() => api.post('/me/logout');
  Future<void> deleteAccount() => api.delete('/me');

  Future<MatchState> join({String mode = 'text', String? mood, MatchFilters filters = const MatchFilters(), String? event}) async =>
      MatchState.fromJson(await api.post('/match/join', {'mode': mode, 'mood': ?mood, 'filters': filters.toJson(), 'event': ?event}));

  Future<MatchState> poll() async => MatchState.fromJson(await api.get('/match/poll'));
  Future<void> cancel() => api.post('/match/cancel');

  /// Ends a chat. Returns skips left today (null when unlimited).
  Future<int?> leave(String roomId, String reason) async {
    final r = await api.post('/match/leave', {'room_id': roomId, 'reason': reason});
    return (r['skips_left'] as num?)?.toInt();
  }

  Future<void> report({
    required String roomId,
    required String userId,
    required String reason,
    String? details,
    required List<ChatMessage> lastMessages,
    bool alsoBlock = true,
  }) =>
      api.post('/reports', {
        'room_id': roomId,
        'reported_user_id': userId,
        'reason': reason,
        'details': ?details,
        'messages': lastMessages.map((m) => m.toReportJson()).toList(),
        'also_block': alsoBlock,
      });

  Future<void> block(String userId) => api.post('/blocks', {'user_id': userId});

  Future<int?> claimRewardedSkips() async => ((await api.post('/rewards/skips'))['skips_left'] as num?)?.toInt();

  Future<int> claimStreak() async => ((await api.post('/rewards/streak'))['coins'] as num?)?.toInt() ?? 0;

  Future<String> buddyReply(List<Map<String, String>> history) async =>
      (await api.post('/buddy/reply', {'history': history}))['text'] as String;

  /// Sends a Play purchase to the server, which checks it with Google.
  Future<Map<String, dynamic>> verifyPurchase(String productId, String token) =>
      api.post('/purchases/verify', {'product_id': productId, 'purchase_token': token});

  Future<String> requestFriend(String roomId) async => (await api.post('/friends', {'room_id': roomId}))['status'] as String;

  Future<List<Map<String, dynamic>>> friends() async =>
      ((await api.get('/friends'))['friends'] as List).map((e) => (e as Map).cast<String, dynamic>()).toList();

  Future<(int, List<Gift>)> gifts() async {
    final j = await api.get('/gifts');
    final list = ((j['gifts'] as List?) ?? const []).map((e) => Gift.fromJson((e as Map).cast<String, dynamic>())).toList();
    return ((j['coins'] as num?)?.toInt() ?? 0, list);
  }

  /// Returns the coins left.
  /// Tell the server a coin game started in this chat.
  Future<void> startGame(String roomId, String gid, String game) => api.post('/games', {'room_id': roomId, 'gid': gid, 'game': game});

  /// Send the finished game's moves. Returns coins won, when the server has
  /// both players' moves and its replay agrees.
  Future<int?> reportGame(String gid, int seat, List<Map<String, dynamic>> moves) async =>
      ((await api.post('/games/$gid/result', {'seat': seat, 'moves': moves}))['coins_won'] as num?)?.toInt();

  Future<int> sendGift(String roomId, String giftKey) async =>
      ((await api.post('/gifts', {'room_id': roomId, 'gift_key': giftKey}))['coins'] as num?)?.toInt() ?? 0;

  // --- Icebreakers, store, events -----------------------------------------

  Future<Map<int, String>> icebreakers() async {
    final list = (await api.get('/icebreakers'))['icebreakers'] as List;
    return {for (final e in list.cast<Map>()) (e['id'] as num).toInt(): e['text'] as String};
  }

  Future<(int, List<StoreItem>, String?, String?)> store() async {
    final j = await api.get('/store');
    return (
      (j['coins'] as num?)?.toInt() ?? 0,
      [for (final i in (j['items'] as List).cast<Map>()) StoreItem.fromJson(i.cast<String, dynamic>())],
      j['chat_skin'] as String?,
      j['profile_theme'] as String?,
    );
  }

  Future<int> buyItem(String key) async => ((await api.post('/store/buy', {'key': key}))['coins'] as num).toInt();

  Future<void> wear({String? chatSkin, String? profileTheme}) =>
      api.put('/store/active', {'chat_skin': chatSkin, 'profile_theme': profileTheme}..removeWhere((k, v) => v == null));

  Future<List<TapriEvent>> events() async =>
      [for (final e in ((await api.get('/events'))['events'] as List).cast<Map>()) TapriEvent.fromJson(e.cast<String, dynamic>())];

  Future<Map<String, dynamic>> buyBoost() => api.post('/boost');

  // --- Reconnect ---------------------------------------------------------

  Future<(int, List<ReconnectChat>)> reconnectList() async {
    final j = await api.get('/reconnect');
    return (
      (j['cost_coins'] as num?)?.toInt() ?? 0,
      [for (final c in (j['chats'] as List).cast<Map>()) ReconnectChat.fromJson(c.cast<String, dynamic>())],
    );
  }

  /// Returns the new chat when both have asked, otherwise the status.
  Future<(String, MatchFound?)> reconnect(String roomId) async {
    final j = await api.post('/reconnect', {'room_id': roomId});
    final status = j['status'] as String;
    return (status, status == 'matched' ? MatchFound.fromJson(j) : null);
  }

  // --- Verification ------------------------------------------------------

  Future<(String, String, String)> startVerification() async {
    final j = await api.post('/verify');
    return (j['id'].toString(), j['gesture'] as String, j['status'] as String);
  }

  Future<Map<String, dynamic>> verificationStatus() => api.get('/verify');

  Future<void> sendSelfie(String id, String jpegBase64) => api.post('/verify/$id/photo', {'jpeg_base64': jpegBase64});

  // --- Photos ------------------------------------------------------------

  /// Ask to send one view-once photo. Returns its id and how long it shows.
  Future<(String, int)> photoTicket(String roomId) async {
    final j = await api.post('/photos', {'room_id': roomId});
    return (j['pid'].toString(), (j['seconds'] as num?)?.toInt() ?? 10);
  }

  // --- Rooms -------------------------------------------------------------

  Future<(List<RoomSummary>, List<String>, List<String>)> rooms(String kind) async {
    final j = await api.get('/rooms?kind=$kind');
    return (
      [for (final r in (j['rooms'] as List).cast<Map>()) RoomSummary.fromJson(r.cast<String, dynamic>())],
      (j['topics'] as List).cast<String>(),
      (j['languages'] as List).cast<String>(),
    );
  }

  Future<RoomJoin> createRoom(String kind, String topic, String language) async =>
      RoomJoin.fromJson(await api.post('/rooms', {'kind': kind, 'topic': topic, 'language': language}));

  Future<RoomJoin> joinRoom(String id) async => RoomJoin.fromJson(await api.post('/rooms/$id/join'));

  Future<List<RoomMember>> roomMembers(String id) async =>
      [for (final m in ((await api.get('/rooms/$id'))['members'] as List).cast<Map>()) RoomMember.fromJson(m.cast<String, dynamic>())];

  Future<void> leaveRoom(String id) => api.post('/rooms/$id/leave');
  Future<void> removeFromRoom(String id, String userId) => api.post('/rooms/$id/remove', {'user_id': userId});
  Future<void> raiseHand(String id) => api.post('/rooms/$id/hand');
  Future<void> setSpeaker(String id, String userId, bool speak) => api.post('/rooms/$id/speakers', {'user_id': userId, 'speak': speak});
  Future<int> tip(String id, int coins) async => ((await api.post('/rooms/$id/tips', {'coins': coins}))['coins'] as num).toInt();

  Future<void> reportInRoom({required String roomId, required String userId, required String reason, required List<Map<String, dynamic>> messages}) =>
      api.post('/reports', {'room_id': roomId, 'reported_user_id': userId, 'reason': reason, 'messages': messages, 'also_block': true});
}
