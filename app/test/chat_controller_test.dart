import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/services/chat_transport.dart';
import 'package:tapri/state/chat_controller.dart';

MatchFound match() => const MatchFound(
      roomId: 'r1',
      mode: 'text',
      livekitUrl: 'ws://local',
      token: 't',
      peer: Peer(id: 'p', nickname: 'Asha', avatar: 'kite'),
    );

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  test('messages flow both ways and the filter stops numbers', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    final b = ChatController(match: match(), transport: theirs);
    await a.start();
    await b.start();
    await pump();
    expect(a.phase, ChatPhase.live);

    expect(await a.send('hello'), isNull);
    await pump();
    expect(b.messages.single.text, 'hello');
    expect(b.messages.single.mine, isFalse);

    final refused = await a.send('call 9876543210');
    expect(refused, contains('Phone numbers'));
    expect(mine.sent, ['hello']);
    a.dispose();
    b.dispose();
  });

  test('report carries only the last 20 messages', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    final b = ChatController(match: match(), transport: theirs);
    await a.start();
    await b.start();
    await pump();
    for (var i = 0; i < 30; i++) {
      await (i.isEven ? a : b).send('m$i');
    }
    await pump();
    final last = a.lastForReport();
    expect(last.length, 20);
    expect(last.first.text, 'm10');
    expect(last.last.text, 'm29');
    a.dispose();
    b.dispose();
  });

  test('duplicate packets are shown once', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    await a.start();
    await pump();
    final at = DateTime.now();
    await theirs.sendMessage('x', 'hi', at);
    await theirs.sendMessage('x', 'hi', at);
    await pump();
    expect(a.messages.length, 1);
    a.dispose();
  });

  test('peer leaving ends the chat; sending afterwards does nothing', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    await a.start();
    await pump();
    await theirs.sendBye('skip');
    await pump();
    expect(a.phase, ChatPhase.ended);
    expect(a.endReason, 'peer_left');
    await a.send('still there?');
    expect(mine.sent, isEmpty);
    a.dispose();
  });

  test('disposing wipes messages and closes the line', () async {
    final (mine, _) = LoopbackTransport.pair();
    final a = ChatController(match: match(), transport: mine);
    await a.start();
    await pump();
    await a.send('hi');
    a.dispose();
    expect(a.messages, isEmpty);
    expect(mine.closed, isTrue);
  });
}
