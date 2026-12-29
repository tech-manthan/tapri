import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tapri/core/api.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/core/session.dart';
import 'package:tapri/screens/home_screen.dart';
import 'package:tapri/screens/rooms_screen.dart';
import 'package:tapri/screens/store_screen.dart';
import 'package:tapri/services/ads.dart';
import 'package:tapri/services/auth_service.dart';
import 'package:tapri/services/room_transport.dart';
import 'package:tapri/state/app_state.dart';
import 'package:tapri/theme.dart';

import 'fake_server.dart';

void main() {
  late FakeServer server;
  late AppState app;
  late LoopbackRoom room;

  Map<String, dynamic> on() => {'on': true, 'locked': false, 'tier': 'free', 'config': {}};

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    server = FakeServer()
      ..dobSet = true
      ..rules = true
      ..nickname = 'Manu'
      ..interests = ['Cricket', 'Music', 'Movies']
      ..coins = 100;
    final client = ApiClient('https://test', client: server.client)..token = 'tok';
    room = LoopbackRoom();
    app = AppState(client: client, auth: ServerPhoneAuth(client), session: SessionStore(), ads: const NoAds(), newRoomTransport: () => room.join('me-1'));
  });

  Widget wrap(Widget child) => ChangeNotifierProvider.value(
        value: app,
        child: MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(body: child)),
      );

  testWidgets('with the flags off, none of the new things show', (tester) async {
    await app.refresh();
    await tester.pumpWidget(wrap(const HomeScreen()));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('boost')), findsNothing);
    expect(find.byKey(const Key('reconnect')), findsNothing);
    expect(find.byKey(const Key('event_e1')), findsNothing);
    expect(server.calls, isNot(contains('GET /store')));
    expect(server.calls, isNot(contains('GET /events')));
  });

  testWidgets('home shows boost, reconnect and a live event; joining it is remembered', (tester) async {
    server.flags.addAll({'boost': on(), 'reconnect': on(), 'timed_events': on()});
    await app.refresh();
    tester.view.physicalSize = const Size(1080, 5000);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(wrap(const HomeScreen()));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('boost')), findsOneWidget);
    expect(find.byKey(const Key('reconnect')), findsOneWidget);
    await tester.tap(find.byKey(const Key('event_e1')));
    await tester.pump();
    expect(app.event?.id, 'e1');
  });

  testWidgets('the store lists items and buying one marks it as yours', (tester) async {
    server.flags.addAll({'themes_skins': on(), 'voice_filters': on()});
    await app.refresh();
    await tester.pumpWidget(wrap(const StoreScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Mint'), findsOneWidget);
    expect(find.text('Robot'), findsOneWidget);
    await tester.tap(find.byKey(const Key('buy_skin_mint')));
    await tester.pumpAndSettle();
    expect(server.owned, contains('skin_mint'));
    expect(find.byKey(const Key('wear_skin_mint')), findsOneWidget);
    expect(app.storeItems['skin_mint']?.owned, isTrue);
  });

  testWidgets('rooms list the open rooms once a rooms flag is on', (tester) async {
    await app.refresh();
    await tester.pumpWidget(wrap(const RoomsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Soon'), findsOneWidget);

    server.flags['group_rooms'] = on();
    await app.refresh();
    await tester.pumpWidget(wrap(const RoomsScreen(key: Key('again'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('room_room1')), findsOneWidget);
    expect(find.textContaining('hosted by Ravi'), findsOneWidget);
  });

  testWidgets('in a voice room a listener can chat and ask to speak, and sees others\' messages', (tester) async {
    server.flags['voice_rooms'] = on();
    await app.refresh();
    const join = RoomJoin(id: 'room1', kind: 'voice', topic: 'Cricket', host: 'u2', role: 'listener', livekitUrl: 'ws://x', token: 't');
    await tester.pumpWidget(wrap(const RoomScreen(join: join)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('room_hand')), findsOneWidget);
    expect(find.byKey(const Key('room_mic')), findsNothing);
    final other = room.join('u2');
    await other.sendText('x1', 'kohli century!', DateTime.now());
    await tester.pumpAndSettle();
    expect(find.text('kohli century!'), findsOneWidget);
    expect(find.text('Ravi'), findsWidgets);
    await tester.enterText(find.byKey(const Key('room_input')), 'what a match');
    await tester.tap(find.byKey(const Key('room_send')));
    await tester.pumpAndSettle();
    expect(find.text('what a match'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(server.calls, contains('POST /rooms/room1/leave'));
  });
}
