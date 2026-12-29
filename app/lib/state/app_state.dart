import 'package:material_ui/material_ui.dart';

import '../core/api.dart';
import '../core/content_filter.dart';
import '../core/flags.dart';
import '../core/models.dart';
import '../core/session.dart';
import '../services/ads.dart';
import '../services/auth_service.dart';
import '../services/billing.dart';
import '../services/chat_transport.dart';
import '../services/media.dart';
import '../services/room_transport.dart';
import '../services/tapri_api.dart';

enum Stage { loading, signedOut, needsProfile, ready }

/// App-wide state: who is signed in, their flags and limits.
class AppState extends ChangeNotifier {
  final ApiClient client;
  final TapriApi api;
  final PhoneAuthService auth;
  final SessionStore session;
  final AdsService ads;
  final ChatTransport Function() newTransport;
  final RoomTransport Function() newRoomTransport;
  final BillingService billing;

  /// On-device checks for photos and translation of messages.
  final NudityScanner scanner;
  final Translator? translator;

  AppState({
    required this.client,
    required this.auth,
    required this.session,
    required this.ads,
    ChatTransport Function()? newTransport,
    RoomTransport Function()? newRoomTransport,
    TapriApi? api,
    BillingService? billing,
    NudityScanner? scanner,
    this.translator,
  })  : api = api ?? TapriApi(client),
        billing = billing ?? NoBilling(),
        scanner = scanner ?? TfliteNudityScanner(),
        newTransport = newTransport ?? LiveKitChatTransport.new,
        newRoomTransport = newRoomTransport ?? LiveKitRoomTransport.new {
    client.onUnauthorized = _signedOutByServer;
    this.billing.purchases.listen(_onPurchase);
  }

  /// Last purchase result, for the Plus and coin screens to show.
  String? purchaseMessage;

  Future<void> _onPurchase(CompletedPurchase p) async {
    if (me == null) return;
    try {
      await api.verifyPurchase(p.productId, p.token);
      await billing.finish(p);
      purchaseMessage = p.productId.startsWith('coins_') ? 'Coins added.' : 'Welcome to Plus!';
      await refresh();
    } on ApiException catch (e) {
      // Leave it unfinished so Play redelivers it and we can try again,
      // unless the server says it was already granted.
      if (e.code == 'already_used') await billing.finish(p);
      purchaseMessage = e.message;
      notifyListeners();
    }
  }

  Future<void> buy(String productId) async {
    final id = me?.id;
    if (id == null) return;
    purchaseMessage = null;
    await billing.buy(productId, accountTag: accountTagFor(id));
  }

  Stage stage = Stage.loading;
  Me? me;
  FeatureFlags flags = FeatureFlags.empty;
  int? skipsLeft;
  int freeSkipsPerDay = 20;
  int online = 0;
  int rulesVersion = 1;
  ContentFilter filter = ContentFilter();
  MatchFilters matchFilters = const MatchFilters();
  String? mood;
  String? error;

  /// No ads for Plus members, and only when the banner_ads flag is on.
  bool get showAds => flags.usable('banner_ads') && !(me?.plus ?? false);

  Future<void> boot() async {
    final token = await session.readToken();
    if (token == null) {
      _set(Stage.signedOut);
      return;
    }
    client.token = token;
    try {
      await refresh();
    } on ApiException catch (e) {
      if (e.status == 401 || e.status == 403) {
        await _clear();
      } else {
        error = e.message;
        // Offline at launch: still let them in to retry from home.
        _set(me == null ? Stage.signedOut : Stage.ready);
      }
    }
  }

  Future<void> refresh() async {
    final c = await api.config();
    _apply(c);
    await loadExtras();
  }

  /// Store items by key, so chat bubbles can show anyone's skin.
  Map<String, StoreItem> storeItems = const {};
  Map<int, String> icebreakers = const {};
  List<TapriEvent> events = const [];

  /// The timed event we're matching in, if any.
  TapriEvent? event;

  /// Lists that features need, loaded once their flags are on. A failure
  /// here only means the extra doesn't show.
  Future<void> loadExtras() async {
    try {
      if ((flags.usable('themes_skins') || flags.usable('voice_filters')) && storeItems.isEmpty) {
        final (_, items, _, _) = await api.store();
        storeItems = {for (final i in items) i.key: i};
      }
    } catch (_) {}
    try {
      if (flags.usable('icebreakers') && icebreakers.isEmpty) icebreakers = await api.icebreakers();
    } catch (_) {}
    try {
      events = flags.usable('timed_events') ? await api.events() : const [];
      if (event != null && !events.any((e) => e.id == event!.id && e.live)) event = null;
    } catch (_) {}
    notifyListeners();
  }

  void setEvent(TapriEvent? e) {
    event = e;
    notifyListeners();
  }

  /// Bought something: load the store again so it shows as owned.
  Future<void> reloadStore() async {
    storeItems = const {};
    await refresh();
  }

  void _apply(AppConfigData c) {
    me = c.me;
    flags = c.flags;
    skipsLeft = c.skipsLeft;
    freeSkipsPerDay = c.freeSkipsPerDay;
    online = c.online;
    rulesVersion = c.rulesVersion;
    filter = ContentFilter(extraWords: c.extraBlockedWords);
    _set(c.me.profileComplete && c.me.rulesAccepted ? Stage.ready : Stage.needsProfile);
  }

  Future<int> sendCode(String phone) => auth.sendCode(phone);

  Future<void> verify(String phone, String code) async {
    final r = await auth.verify(phone, code, await session.deviceId());
    client.token = r.token;
    await session.saveToken(r.token);
    me = r.me;
    await refresh();
  }

  /// Saves the sign-up details: birth date (once), rules, nickname and interests.
  Future<void> saveProfile({
    DateTime? dateOfBirth,
    bool acceptRules = false,
    String? nickname,
    String? avatar,
    List<String>? interests,
    List<String>? languages,
  }) async {
    me = await api.updateProfile(
      dateOfBirth: dateOfBirth,
      acceptRulesVersion: acceptRules ? rulesVersion : null,
      nickname: nickname,
      avatar: avatar,
      interests: interests,
      languages: languages,
    );
    await refresh();
  }

  void setCoins(int c) {
    final m = me;
    if (m == null) return;
    me = m.withCoins(c);
    notifyListeners();
  }

  void setSkipsLeft(int? v) {
    skipsLeft = v;
    notifyListeners();
  }

  void setFilters(MatchFilters f) {
    matchFilters = f;
    notifyListeners();
  }

  void setMood(String? m) {
    mood = m;
    notifyListeners();
  }

  Future<void> logout() async {
    try {
      await api.logout();
    } catch (_) {}
    await _clear();
  }

  Future<void> deleteAccount() async {
    await api.deleteAccount();
    await _clear();
  }

  void _signedOutByServer() {
    if (stage == Stage.signedOut) return;
    _clear();
  }

  Future<void> _clear() async {
    client.token = null;
    await session.saveToken(null);
    me = null;
    flags = FeatureFlags.empty;
    _set(Stage.signedOut);
  }

  void _set(Stage s) {
    stage = s;
    notifyListeners();
  }
}
