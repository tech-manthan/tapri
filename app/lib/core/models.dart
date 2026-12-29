/// Data shapes the Tapri server returns.
class Me {
  final String id;
  final String? nickname;
  final String? avatar;
  final List<String> interests;
  final List<String> languages;
  final String? region;
  final String status;
  final int karma;
  final int coins;
  final bool plus;
  final bool verified;
  final List<String> missing;
  final bool profileComplete;
  final bool rulesAccepted;

  const Me({
    required this.id,
    this.nickname,
    this.avatar,
    this.interests = const [],
    this.languages = const [],
    this.region,
    this.status = 'active',
    this.karma = 100,
    this.coins = 0,
    this.plus = false,
    this.verified = false,
    this.missing = const [],
    this.profileComplete = false,
    this.rulesAccepted = false,
  });

  factory Me.fromJson(Map<String, dynamic> j) => Me(
        id: j['id'].toString(),
        nickname: j['nickname'] as String?,
        avatar: j['avatar'] as String?,
        interests: _strings(j['interests']),
        languages: _strings(j['languages']),
        region: j['region'] as String?,
        status: (j['status'] as String?) ?? 'active',
        karma: (j['karma'] as num?)?.toInt() ?? 100,
        coins: (j['coins'] as num?)?.toInt() ?? 0,
        plus: j['plus'] == true,
        verified: j['verified'] == true,
        missing: _strings(j['missing']),
        profileComplete: j['profile_complete'] == true,
        rulesAccepted: j['rules_accepted'] == true,
      );

  Me withCoins(int c) => Me(
        id: id,
        nickname: nickname,
        avatar: avatar,
        interests: interests,
        languages: languages,
        region: region,
        status: status,
        karma: karma,
        coins: c,
        plus: plus,
        verified: verified,
        missing: missing,
        profileComplete: profileComplete,
        rulesAccepted: rulesAccepted,
      );

  /// Date of birth is set once at sign-up; once set the server stops listing it.
  bool get needsBirthDate => missing.contains('date_of_birth');
}

List<String> _strings(Object? v) => v is List ? v.map((e) => e.toString()).toList() : const [];

class Peer {
  final String id;
  final String nickname;
  final String avatar;
  final List<String> interests;
  final List<String> languages;
  final bool verified;
  final String? region;

  const Peer({
    required this.id,
    required this.nickname,
    required this.avatar,
    this.interests = const [],
    this.languages = const [],
    this.verified = false,
    this.region,
  });

  factory Peer.fromJson(Map<String, dynamic> j) => Peer(
        id: j['id'].toString(),
        nickname: (j['nickname'] as String?) ?? 'Stranger',
        avatar: (j['avatar'] as String?) ?? 'chai',
        interests: _strings(j['interests']),
        languages: _strings(j['languages']),
        verified: j['verified'] == true,
        region: j['region'] as String?,
      );
}

class MatchFound {
  final String roomId;
  final String mode;
  final String livekitUrl;
  final String token;
  final Peer peer;
  final List<String> sharedInterests;
  final String? icebreaker;

  const MatchFound({
    required this.roomId,
    required this.mode,
    required this.livekitUrl,
    required this.token,
    required this.peer,
    this.sharedInterests = const [],
    this.icebreaker,
  });

  factory MatchFound.fromJson(Map<String, dynamic> j) => MatchFound(
        roomId: j['room_id'] as String,
        mode: (j['mode'] as String?) ?? 'text',
        livekitUrl: j['livekit_url'] as String,
        token: j['token'] as String,
        peer: Peer.fromJson((j['peer'] as Map).cast<String, dynamic>()),
        sharedInterests: _strings(j['shared_interests']),
        icebreaker: j['icebreaker'] as String?,
      );
}

/// What a match/join or match/poll call came back with.
sealed class MatchState {
  const MatchState();
  factory MatchState.fromJson(Map<String, dynamic> j) {
    switch (j['status']) {
      case 'matched':
        return Matched(MatchFound.fromJson(j));
      case 'waiting':
        return Waiting(
          waitedSecs: (j['waited_secs'] as num?)?.toInt() ?? 0,
          online: (j['online'] as num?)?.toInt() ?? 0,
          aiBuddyOffer: j['ai_buddy_offer'] == true,
        );
      default:
        return const Idle();
    }
  }
}

class Matched extends MatchState {
  final MatchFound match;
  const Matched(this.match);
}

class Waiting extends MatchState {
  final int waitedSecs;
  final int online;
  final bool aiBuddyOffer;
  const Waiting({this.waitedSecs = 0, this.online = 0, this.aiBuddyOffer = false});
}

class Idle extends MatchState {
  const Idle();
}

class MatchFilters {
  final bool sharedInterestOnly;
  final String? region;
  final int? ageMin;
  final int? ageMax;
  final bool verifiedOnly;

  const MatchFilters({this.sharedInterestOnly = false, this.region, this.ageMin, this.ageMax, this.verifiedOnly = false});

  bool get isEmpty => !sharedInterestOnly && region == null && ageMin == null && ageMax == null && !verifiedOnly;

  Map<String, dynamic> toJson() => {
        'shared_interest_only': sharedInterestOnly,
        if (region != null) 'region': region,
        if (ageMin != null) 'age_min': ageMin,
        if (ageMax != null) 'age_max': ageMax,
        'verified_only': verifiedOnly,
      };

  MatchFilters copyWith({bool? sharedInterestOnly, String? region, bool clearRegion = false, int? ageMin, int? ageMax, bool clearAge = false, bool? verifiedOnly}) =>
      MatchFilters(
        sharedInterestOnly: sharedInterestOnly ?? this.sharedInterestOnly,
        region: clearRegion ? null : (region ?? this.region),
        ageMin: clearAge ? null : (ageMin ?? this.ageMin),
        ageMax: clearAge ? null : (ageMax ?? this.ageMax),
        verifiedOnly: verifiedOnly ?? this.verifiedOnly,
      );
}

/// One chat line. Lives only in memory on this phone.
class ChatMessage {
  final String id;
  final bool mine;
  final String text;
  final DateTime at;

  /// 'text' for a typed message, 'gift' for a gift line, 'game' for a line
  /// about a game, 'gametext' for something typed in a game, 'ice' for an
  /// icebreaker card.
  final String kind;

  /// Set when a message from the other side broke the filter. The screen shows
  /// this note instead of [text]; a report still carries the real text so
  /// moderators see what was sent.
  final String? hiddenNote;
  const ChatMessage(
      {required this.id, required this.mine, required this.text, required this.at, this.kind = 'text', this.hiddenNote});

  bool get isGift => kind == 'gift';

  /// A line the app wrote, not something a person typed.
  bool get isNote => kind == 'gift' || kind == 'game' || kind == 'ice';
  bool get isHidden => hiddenNote != null;

  /// What the chat screen shows.
  String get shown => hiddenNote ?? text;

  /// `at` is Unix milliseconds, as the server expects.
  Map<String, dynamic> toReportJson() => {'from': mine ? 'me' : 'them', 'text': text, 'at': at.millisecondsSinceEpoch};
}

class ReportReason {
  final String code;
  final String label;
  const ReportReason(this.code, this.label);

  static const all = [
    ReportReason('nudity', 'Nudity'),
    ReportReason('sexual', 'Sexual messages'),
    ReportReason('harassment', 'Harassment or bullying'),
    ReportReason('hate', 'Hate speech'),
    ReportReason('under_18', 'Seems under 18'),
    ReportReason('spam', 'Spam or selling'),
    ReportReason('scam', 'Scam or asking for money'),
    ReportReason('violence', 'Threats or violence'),
    ReportReason('self_harm', 'Talks about self-harm'),
    ReportReason('impersonation', 'Pretending to be someone'),
    ReportReason('other', 'Something else'),
  ];
}

/// Avatars the server accepts, with the emoji we draw for each.
const avatars = <String, String>{
  'chai': '☕', 'kite': '🪁', 'lotus': '🪷', 'tiger': '🐯', 'peacock': '🦚', 'mango': '🥭',
  'rocket': '🚀', 'guitar': '🎸', 'cricket': '🏏', 'moon': '🌙', 'star': '⭐', 'book': '📚',
};

const interestChoices = [
  'Cricket', 'Movies', 'Music', 'Gaming', 'Travel', 'Food', 'Tech', 'Books', 'Anime', 'Fitness',
  'Startups', 'Art', 'Memes', 'Bollywood', 'K-drama', 'Photography', 'Coding', 'Fashion', 'Spirituality', 'Exams',
];

const languageChoices = ['Hindi', 'English', 'Marathi', 'Tamil', 'Bengali', 'Telugu', 'Kannada', 'Gujarati', 'Punjabi', 'Malayalam'];

const moodChoices = ['Just chat', 'Bored', 'Need advice', 'Talk about life', 'Make friends', 'Practice English'];

/// One gift from the server's catalog.
class Gift {
  final String key;
  final String name;
  final String emoji;
  final int cost;
  const Gift({required this.key, required this.name, required this.emoji, required this.cost});

  factory Gift.fromJson(Map<String, dynamic> j) => Gift(
        key: j['key'] as String,
        name: j['name'] as String,
        emoji: j['emoji'] as String,
        cost: (j['cost'] as num).toInt(),
      );
}
