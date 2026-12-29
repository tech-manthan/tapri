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
  final String? chatSkin;
  final String? profileTheme;

  /// Coins earned from tips in creator rooms. Not spendable.
  final int creatorEarnings;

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
    this.chatSkin,
    this.profileTheme,
    this.creatorEarnings = 0,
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
        chatSkin: j['chat_skin'] as String?,
        profileTheme: j['profile_theme'] as String?,
        creatorEarnings: (j['creator_earnings'] as num?)?.toInt() ?? 0,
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
        chatSkin: chatSkin,
        profileTheme: profileTheme,
        creatorEarnings: creatorEarnings,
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

  /// Store items they picked: how their bubbles and profile card look.
  final String? skin;
  final String? theme;

  /// Karma of 90 or more.
  final bool goodKarma;

  const Peer({
    required this.id,
    required this.nickname,
    required this.avatar,
    this.interests = const [],
    this.languages = const [],
    this.verified = false,
    this.region,
    this.skin,
    this.theme,
    this.goodKarma = false,
  });

  factory Peer.fromJson(Map<String, dynamic> j) => Peer(
        id: j['id'].toString(),
        nickname: (j['nickname'] as String?) ?? 'Stranger',
        avatar: (j['avatar'] as String?) ?? 'chai',
        interests: _strings(j['interests']),
        languages: _strings(j['languages']),
        verified: j['verified'] == true,
        region: j['region'] as String?,
        skin: j['skin'] as String?,
        theme: j['theme'] as String?,
        goodKarma: j['good_karma'] == true,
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
  bool get isNote => kind == 'gift' || kind == 'game' || kind == 'ice' || kind == 'photo';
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

/// Something in the store: a chat skin, a profile theme or a voice filter.
class StoreItem {
  final String key;
  final String kind;
  final String name;
  final int cost;
  final Map<String, dynamic> data;
  final bool owned;
  const StoreItem({required this.key, required this.kind, required this.name, required this.cost, this.data = const {}, this.owned = false});

  factory StoreItem.fromJson(Map<String, dynamic> j) => StoreItem(
        key: j['key'] as String,
        kind: j['kind'] as String,
        name: j['name'] as String,
        cost: (j['cost'] as num).toInt(),
        data: (j['data'] as Map?)?.cast<String, dynamic>() ?? const {},
        owned: j['owned'] == true,
      );
}

/// A timed theme event, like "Cricket night".
class TapriEvent {
  final String id;
  final String title;
  final String blurb;
  final String emoji;
  final DateTime startsAt;
  final DateTime endsAt;
  final bool live;
  const TapriEvent({required this.id, required this.title, this.blurb = '', this.emoji = '🎉', required this.startsAt, required this.endsAt, this.live = false});

  factory TapriEvent.fromJson(Map<String, dynamic> j) => TapriEvent(
        id: j['id'].toString(),
        title: j['title'] as String,
        blurb: (j['blurb'] as String?) ?? '',
        emoji: (j['emoji'] as String?) ?? '🎉',
        startsAt: DateTime.parse(j['starts_at'] as String).toLocal(),
        endsAt: DateTime.parse(j['ends_at'] as String).toLocal(),
        live: j['live'] == true,
      );
}

/// A chat that ended a few minutes ago and could be reopened.
class ReconnectChat {
  final String roomId;
  final String nickname;
  final String? avatar;
  final bool iAsked;
  final bool theyAsked;
  const ReconnectChat({required this.roomId, required this.nickname, this.avatar, this.iAsked = false, this.theyAsked = false});

  factory ReconnectChat.fromJson(Map<String, dynamic> j) => ReconnectChat(
        roomId: j['room_id'] as String,
        nickname: (j['nickname'] as String?) ?? 'Someone',
        avatar: j['avatar'] as String?,
        iAsked: j['i_asked'] == true,
        theyAsked: j['they_asked'] == true,
      );
}

/// A room in the Rooms list.
class RoomSummary {
  final String id;
  final String topic;
  final String language;
  final int people;
  final int max;
  final String? host;
  const RoomSummary({required this.id, required this.topic, this.language = 'English', this.people = 0, this.max = 10, this.host});

  bool get full => people >= max;

  factory RoomSummary.fromJson(Map<String, dynamic> j) => RoomSummary(
        id: j['room_id'] as String,
        topic: j['topic'] as String,
        language: (j['language'] as String?) ?? 'English',
        people: (j['people'] as num?)?.toInt() ?? 0,
        max: (j['max'] as num?)?.toInt() ?? 10,
        host: j['host'] as String?,
      );
}

/// Joining a room: where it is and our token.
class RoomJoin {
  final String id;
  final String kind;
  final String topic;
  final String host;
  final String role;
  final String livekitUrl;
  final String token;
  const RoomJoin({required this.id, required this.kind, required this.topic, required this.host, required this.role, required this.livekitUrl, required this.token});

  bool get isHost => role == 'host';
  bool get canSpeak => role == 'host' || role == 'speaker';

  factory RoomJoin.fromJson(Map<String, dynamic> j) => RoomJoin(
        id: j['room_id'] as String,
        kind: j['kind'] as String,
        topic: j['topic'] as String,
        host: j['host'].toString(),
        role: j['role'] as String,
        livekitUrl: j['livekit_url'] as String,
        token: j['token'] as String,
      );
}

class RoomMember {
  final String id;
  final String nickname;
  final String? avatar;
  final bool speaker;
  final bool hand;
  const RoomMember({required this.id, required this.nickname, this.avatar, this.speaker = false, this.hand = false});

  factory RoomMember.fromJson(Map<String, dynamic> j) => RoomMember(
        id: j['id'].toString(),
        nickname: (j['nickname'] as String?) ?? 'Someone',
        avatar: j['avatar'] as String?,
        speaker: j['speaker'] == true,
        hand: j['hand'] == true,
      );
}
