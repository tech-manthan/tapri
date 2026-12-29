import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tapri/core/api.dart';
import 'package:tapri/core/session.dart';
import 'package:tapri/games/catalog.dart';
import 'package:tapri/games/hub.dart';
import 'package:tapri/main.dart';
import 'package:tapri/screens/sign_up_screen.dart';
import 'package:tapri/services/ads.dart';
import 'package:tapri/services/auth_service.dart';
import 'package:tapri/services/chat_transport.dart';
import 'package:tapri/state/app_state.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  late AppState app;
  late LoopbackTransport peer;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = FakeServer();
    final client = ApiClient('https://test', client: server.client);
    app = AppState(
      client: client,
      auth: ServerPhoneAuth(client),
      session: SessionStore(),
      ads: const NoAds(),
      newTransport: () {
        final (mine, theirs) = LoopbackTransport.pair();
        mine.id = 'me-1';
        theirs.id = 'peer-1';
        peer = theirs;
        return mine;
      },
    );
  });

  tearDown(() => AgeGateScreen.pickDateForTest = null);

  Future<void> signUp(WidgetTester tester, {required DateTime dob}) async {
    await tester.pumpWidget(TapriApp(state: app));
    await app.boot();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('get_started')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('phone')), '9876543210');
    await tester.tap(find.byKey(const Key('continue')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('code')), '123456');
    await tester.tap(find.byKey(const Key('continue')));
    await tester.pumpAndSettle();
    AgeGateScreen.pickDateForTest = (_) async => dob;
    await tester.tap(find.byKey(const Key('dob')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rules')));
    await tester.tap(find.byKey(const Key('continue')));
    await tester.pumpAndSettle();
  }

  testWidgets('under 18 cannot get in', (tester) async {
    final now = DateTime.now();
    await signUp(tester, dob: DateTime(now.year - 16, now.month, now.day));
    expect(find.text('Tapri is only for people 18 and over.'), findsOneWidget);
    expect(server.calls.where((c) => c == 'PUT /me/profile'), isEmpty, reason: 'blocked on the phone first');
  });

  testWidgets('wrong code shows the server message', (tester) async {
    await tester.pumpWidget(TapriApp(state: app));
    await app.boot();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('get_started')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('phone')), '9876543210');
    await tester.tap(find.byKey(const Key('continue')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('code')), '000000');
    await tester.tap(find.byKey(const Key('continue')));
    await tester.pumpAndSettle();
    expect(find.text("That code isn't right."), findsOneWidget);
  });

  testWidgets('sign up, match, chat, report with the last messages', (tester) async {
    await signUp(tester, dob: DateTime(1998, 5, 4));

    // Profile
    expect(find.text('Make it yours'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('nickname')), 'Chaiwala');
    for (final i in ['Cricket', 'Movies', 'Music']) {
      await tester.tap(find.text(i));
    }
    await tester.scrollUntilVisible(find.byKey(const Key('save_profile')), 300, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const Key('save_profile')));
    await tester.pumpAndSettle();

    // Home
    expect(find.text('Hi Chaiwala'), findsOneWidget);
    expect(find.text('42 online now'), findsOneWidget);
    expect(find.text('20 of 20 skips left today'), findsOneWidget);

    // Match and chat
    await tester.tap(find.byKey(const Key('start_text')));
    await tester.pumpAndSettle();
    expect(find.text('Asha'), findsOneWidget);
    expect(find.text("This chat isn't saved. Be kind."), findsOneWidget);

    await tester.enterText(find.byKey(const Key('message')), 'hello!');
    await tester.tap(find.byKey(const Key('send')));
    await tester.pumpAndSettle();
    expect(find.text('hello!'), findsOneWidget);
    expect(peer.sent, isEmpty);

    await peer.sendMessage('p1', 'hi, cricket fan?', DateTime.now());
    await tester.pumpAndSettle();
    expect(find.text('hi, cricket fan?'), findsOneWidget);

    // The filter stops a phone number before it leaves the phone.
    await tester.enterText(find.byKey(const Key('message')), 'my number 98765 43210');
    await tester.tap(find.byKey(const Key('send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notice')), findsOneWidget);

    // Report
    await tester.tap(find.byKey(const Key('chat_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    expect(find.text('The last 20 messages are sent with your report, only for review.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('reason_harassment')));
    await tester.scrollUntilVisible(find.byKey(const Key('send_report')), 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('send_report')));
    await tester.pumpAndSettle();

    final r = server.lastReport!;
    expect(r['reason'], 'harassment');
    expect(r['room_id'], 'room-1');
    expect(r['reported_user_id'], 'peer-1');
    expect((r['messages'] as List).map((m) => m['text']), ['hello!', 'hi, cricket fan?']);
    expect((r['messages'] as List).map((m) => m['from']), ['me', 'them']);
    // Back home after the report.
    expect(find.text('Hi Chaiwala'), findsOneWidget);
  });

  testWidgets('blocking tells the server it was a block, and a hidden number stays hidden', (tester) async {
    server
      ..dobSet = true
      ..rules = true
      ..nickname = 'Chaiwala'
      ..interests = ['A', 'B', 'C'];
    await app.session.saveToken('tok');
    await tester.pumpWidget(TapriApp(state: app));
    await app.boot();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('start_text')));
    await tester.pumpAndSettle();

    // A modified app on the other side skips its own filter.
    await peer.sendMessage('p1', 'whatsapp me 98765 43210', DateTime.now());
    await tester.pumpAndSettle();
    expect(find.text('whatsapp me 98765 43210'), findsNothing);
    expect(find.text('Message hidden: it had a phone number.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    expect(server.calls, contains('POST /blocks'));
    expect(server.leaveReasons, ['block'], reason: "a block is free on the server only when it's sent as 'block'");
  });

  testWidgets('skip counts down and finds the next person', (tester) async {
    server
      ..dobSet = true
      ..rules = true
      ..nickname = 'Chaiwala'
      ..interests = ['A', 'B', 'C'];
    await app.session.saveToken('tok');
    await tester.pumpWidget(TapriApp(state: app));
    await app.boot();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('start_text')));
    await tester.pumpAndSettle();
    expect(find.textContaining('20 left'), findsOneWidget);
    await tester.tap(find.byKey(const Key('skip')));
    await tester.pumpAndSettle();
    expect(server.calls, contains('POST /match/leave'));
    expect(find.textContaining('19 left'), findsOneWidget, reason: 'new match after the skip');
  });

  testWidgets('a bad packet from the other side never crashes the chat', (tester) async {
    server
      ..dobSet = true
      ..rules = true
      ..nickname = 'Chaiwala'
      ..interests = ['A', 'B', 'C'];
    await app.session.saveToken('tok');
    await tester.pumpWidget(TapriApp(state: app));
    await app.boot();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('start_text')));
    await tester.pumpAndSettle();
    expect(ChatWire.decode('{"t":"msg","text":{"x":1}}'.codeUnits), isNull);
    await peer.sendMessage('p1', '<b>not html</b> \u202Eevil', DateTime.now());
    await tester.pumpAndSettle();
    expect(find.textContaining('not html'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> signedIn(WidgetTester tester) async {
    server
      ..dobSet = true
      ..rules = true
      ..nickname = 'Chaiwala'
      ..interests = ['A', 'B', 'C'];
    await app.session.saveToken('tok');
    await tester.pumpWidget(TapriApp(state: app));
    await app.boot();
    await tester.pumpAndSettle();
  }

  testWidgets('send a gift: the server takes the coins, both sides see it', (tester) async {
    server.flags['gifts_coins'] = {'on': true, 'locked': false, 'tier': 'coins', 'config': {}};
    server.coins = 15;
    await signedIn(tester);
    await tester.tap(find.byKey(const Key('start_text')));
    await tester.pumpAndSettle();
    final seen = <TransportEvent>[];
    peer.events.listen(seen.add);
    await tester.tap(find.byKey(const Key('gift')));
    await tester.pumpAndSettle();
    expect(find.text('🪙 15'), findsWidgets);
    await tester.tap(find.byKey(const Key('gift_chai')));
    await tester.pumpAndSettle();
    expect(server.giftsSent, ['chai']);
    expect(app.me!.coins, 5);
    expect(find.text('You sent ☕ Chai'), findsOneWidget);
    expect(seen.whereType<PeerGift>().single.key, 'chai');

    // Not enough coins: no gift, the coin shop opens.
    await tester.tap(find.byKey(const Key('gift')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('gift_rose')));
    await tester.pumpAndSettle();
    expect(server.giftsSent, ['chai']);
    expect(find.text('Coins'), findsOneWidget);
  });

  testWidgets('a video chat shows the call panel with mic and camera', (tester) async {
    server.flags['video_chat'] = {'on': true, 'locked': false, 'tier': 'free', 'config': {}};
    await signedIn(tester);
    await tester.tap(find.byKey(const Key('start_video')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media_panel')), findsOneWidget);
    expect(find.byKey(const Key('local_video')), findsOneWidget);
    await tester.tap(find.byKey(const Key('camera')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local_video')), findsNothing);
    expect(find.byIcon(Icons.videocam_off), findsOneWidget);
  });

  testWidgets('a game invite shows in the chat and opens the game', (tester) async {
    final f = {'on': true, 'locked': false, 'tier': 'free', 'config': {}};
    server.flags['icebreakers'] = f;
    server.flags['game_tictactoe'] = f;
    await signedIn(tester);
    await tester.tap(find.byKey(const Key('start_text')));
    await tester.pumpAndSettle();
    final hub = GameHub(me: 'peer-1', people: ['me-1'], send: (p, {to}) => peer.sendGame(p, to: to), flags: app.flags);
    peer.events.listen((e) {
      if (e is PeerGamePacket) hub.handle(e.from, e.packet);
    });
    hub.start(gameByKey('tictactoe')!);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('game_invite')), findsOneWidget);
    await tester.tap(find.byKey(const Key('game_accept')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Tic-tac-toe'), findsWidgets);
  });
}
