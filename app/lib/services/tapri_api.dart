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

  Future<MatchState> join({String mode = 'text', String? mood, MatchFilters filters = const MatchFilters()}) async =>
      MatchState.fromJson(await api.post('/match/join', {'mode': mode, 'mood': ?mood, 'filters': filters.toJson()}));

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
}
