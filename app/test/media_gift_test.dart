import 'package:flutter_test/flutter_test.dart';
import 'package:tapri/core/models.dart';
import 'package:tapri/services/chat_transport.dart';
import 'package:tapri/state/chat_controller.dart';

MatchFound match(String mode) => MatchFound(
      roomId: 'r1',
      mode: mode,
      livekitUrl: 'ws://local',
      token: 't',
      peer: const Peer(id: 'p', nickname: 'Asha', avatar: 'kite'),
    );

Future<void> pump() => Future<void>.delayed(Duration.zero);

const rose = Gift(key: 'rose', name: 'Rose', emoji: '🌹', cost: 10);

void main() {
  test('a voice chat turns the microphone on and off', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match('voice'), transport: mine);
    await a.start();
    await pump();
    expect(a.micOn, isTrue);
    expect(mine.mic, isTrue);
    expect(mine.camera, isFalse, reason: 'voice never turns the camera on');
    await a.toggleCamera(true);
    expect(mine.camera, isFalse);
    await a.toggleMic();
    expect(mine.mic, isFalse);
    a.dispose();
    theirs.close();
  });

  test('a video chat shows the other camera and stops media when it ends', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match('video'), transport: mine);
    final b = ChatController(match: match('video'), transport: theirs);
    await a.start();
    await b.start();
    await pump();
    expect(mine.camera, isTrue);
    expect(theirs.peerHasVideo, isTrue);
    expect(theirs.remoteVideo(), isNotNull);
    await a.leave('left');
    await pump();
    expect(mine.camera, isFalse);
    expect(mine.mic, isFalse);
    expect(b.cameraOn, isFalse, reason: 'the other side hangs up too');
    a.dispose();
    b.dispose();
  });

  test('a text chat never turns media on', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match('text'), transport: mine);
    await a.start();
    await pump();
    await a.toggleMic(true);
    await a.toggleCamera(true);
    expect(mine.mic, isFalse);
    expect(mine.camera, isFalse);
    a.dispose();
    theirs.close();
  });

  test('gifts show on both sides, stay out of reports and cannot flood', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final a = ChatController(match: match('text'), transport: mine)..giftCatalog = {'rose': rose};
    final b = ChatController(match: match('text'), transport: theirs)..giftCatalog = {'rose': rose};
    await a.start();
    await b.start();
    await pump();
    await a.send('hi');
    await a.showSentGift(rose);
    await a.showSentGift(rose);
    await pump();
    expect(a.messages.where((m) => m.isGift).length, 2);
    expect(b.messages.where((m) => m.isGift).length, 1, reason: 'one gift line every 2 seconds');
    expect(b.messages.last.text, '🌹 Rose');
    expect(b.lastForReport().map((m) => m.text), ['hi']);
    a.dispose();
    b.dispose();
  });

  test('gift packets for unknown gifts or with bad keys are dropped', () {
    expect(ChatWire.decode(ChatWire.gift('rose')), isA<PeerGift>());
    expect(ChatWire.decode(ChatWire.gift('Rose<script>')), isNull);
    expect(ChatWire.decode(ChatWire.gift('a' * 40)), isNull);
  });

  test('a gift the catalog does not know is not shown', () async {
    final (mine, theirs) = LoopbackTransport.pair();
    final b = ChatController(match: match('text'), transport: theirs)..giftCatalog = {'rose': rose};
    await b.start();
    await pump();
    await mine.sendGift('diamond_ring');
    await pump();
    expect(b.messages, isEmpty);
    b.dispose();
    mine.close();
  });
}
