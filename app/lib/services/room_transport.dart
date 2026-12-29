import 'dart:async';
import 'dart:convert';

import 'package:livekit_client/livekit_client.dart' as lk;

import 'chat_transport.dart';

/// Something that happened in a room of up to 10 people.
sealed class RoomEvent {
  const RoomEvent();
}

/// A message from someone in the room. [from] is the identity the server put
/// in their token, so nobody can post as someone else.
class RoomText extends RoomEvent {
  final String from;
  final String id;
  final String text;
  final DateTime at;
  const RoomText(this.from, this.id, this.text, this.at);
}

class RoomGame extends RoomEvent {
  final String from;
  final Map<String, dynamic> packet;
  const RoomGame(this.from, this.packet);
}

/// From the Tapri server itself (no sender): a tip, for now.
class RoomNotice extends RoomEvent {
  final Map<String, dynamic> data;
  const RoomNotice(this.data);
}

/// People came or went, or someone's mic changed.
class RoomPeople extends RoomEvent {
  const RoomPeople();
}

/// We're out of the room: we left, were removed, or it closed.
class RoomGone extends RoomEvent {
  const RoomGone();
}

/// The live link to a room. Like the one-to-one chat, messages go phone to
/// phone through LiveKit and are never stored.
abstract class RoomTransport {
  Stream<RoomEvent> get events;
  Future<void> connect(String url, String token);
  Future<void> sendText(String id, String text, DateTime at);
  Future<void> sendGame(Map<String, dynamic> packet, {List<String>? to});
  Future<void> setMicrophone(bool on);

  /// Who is talking right now, by identity.
  Set<String> get speaking;
  Future<void> close();
}

class LiveKitRoomTransport implements RoomTransport {
  final _events = StreamController<RoomEvent>.broadcast();
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;

  @override
  Stream<RoomEvent> get events => _events.stream;

  @override
  Set<String> get speaking => {for (final p in _room?.activeSpeakers ?? const <lk.Participant>[]) p.identity};

  void _add(RoomEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  @override
  Future<void> connect(String url, String token) async {
    final room = lk.Room(roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true));
    _room = room;
    final listener = room.createListener();
    _listener = listener;
    listener
      ..on<lk.DataReceivedEvent>((e) {
        final from = e.participant?.identity;
        if (e.topic == 'srv') {
          if (from != null) return;
          final p = ChatWire.decodeGame(e.data);
          if (p != null) _add(RoomNotice(p));
          return;
        }
        if (from == null) return;
        if (e.topic == ChatWire.gameTopic) {
          final p = ChatWire.decodeGame(e.data);
          if (p != null) _add(RoomGame(from, p));
          return;
        }
        if (e.topic != ChatWire.topic) return;
        final ev = ChatWire.decode(e.data);
        if (ev is PeerMessage) _add(RoomText(from, ev.id, ev.text, ev.at));
      })
      ..on<lk.ParticipantConnectedEvent>((_) => _add(const RoomPeople()))
      ..on<lk.ParticipantDisconnectedEvent>((_) => _add(const RoomPeople()))
      ..on<lk.ActiveSpeakersChangedEvent>((_) => _add(const RoomPeople()))
      ..on<lk.RoomDisconnectedEvent>((_) => _add(const RoomGone()));
    await room.connect(url, token);
  }

  @override
  Future<void> sendText(String id, String text, DateTime at) async =>
      _room?.localParticipant?.publishData(ChatWire.message(id, text, at), reliable: true, topic: ChatWire.topic);

  @override
  Future<void> sendGame(Map<String, dynamic> packet, {List<String>? to}) async {
    final data = ChatWire.game(packet);
    if (data.length > ChatWire.maxGamePacket) return;
    await _room?.localParticipant?.publishData(data, reliable: true, topic: ChatWire.gameTopic, destinationIdentities: to);
  }

  @override
  Future<void> setMicrophone(bool on) async => _room?.localParticipant?.setMicrophoneEnabled(on);

  @override
  Future<void> close() async {
    await _listener?.dispose();
    await _room?.disconnect();
    await _room?.dispose();
    _room = null;
    await _events.close();
  }
}

/// An in-memory room for tests: every [LoopbackRoom.join] is one phone.
class LoopbackRoom {
  final _members = <String, _LoopbackRoomEnd>{};

  RoomTransport join(String identity) => _members[identity] = _LoopbackRoomEnd(this, identity);

  /// The server says something to everyone (it has no sender).
  void serverSays(Map<String, dynamic> data) {
    for (final m in _members.values) {
      m._add(RoomNotice(data));
    }
  }

  void _send(String from, RoomEvent Function() make, {List<String>? to}) {
    for (final e in _members.entries) {
      if (e.key == from || (to != null && !to.contains(e.key))) continue;
      e.value._add(make());
    }
  }
}

class _LoopbackRoomEnd implements RoomTransport {
  final LoopbackRoom room;
  final String me;
  final _events = StreamController<RoomEvent>.broadcast(sync: true);
  bool mic = false;
  _LoopbackRoomEnd(this.room, this.me);

  void _add(RoomEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  @override
  Stream<RoomEvent> get events => _events.stream;
  @override
  Set<String> get speaking => const {};
  @override
  Future<void> connect(String url, String token) async => room._send(me, () => const RoomPeople());
  @override
  Future<void> sendText(String id, String text, DateTime at) async {
    // Through the real wire format, so its limits apply here too.
    final ev = ChatWire.decode(ChatWire.message(id, text, at));
    if (ev is PeerMessage) room._send(me, () => RoomText(me, ev.id, ev.text, ev.at));
  }

  @override
  Future<void> sendGame(Map<String, dynamic> packet, {List<String>? to}) async {
    final p = ChatWire.decodeGame(utf8.encode(jsonEncode(packet)));
    if (p != null) room._send(me, () => RoomGame(me, p), to: to);
  }

  @override
  Future<void> setMicrophone(bool on) async => mic = on;
  @override
  Future<void> close() async {
    room._members.remove(me);
    room._send(me, () => const RoomPeople());
    await _events.close();
  }
}
