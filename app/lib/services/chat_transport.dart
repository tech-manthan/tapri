import 'dart:async';
import 'dart:convert';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';

/// Something that happened on the line to the other person.
sealed class TransportEvent {
  const TransportEvent();
}

class PeerMessage extends TransportEvent {
  final String id;
  final String text;
  final DateTime at;
  const PeerMessage(this.id, this.text, this.at);
}

class PeerTyping extends TransportEvent {
  const PeerTyping();
}

/// The other person left, skipped or lost their connection.
class PeerLeft extends TransportEvent {
  final String reason;
  const PeerLeft(this.reason);
}

class TransportConnected extends TransportEvent {
  const TransportConnected();
}

/// The other person says they sent a gift. This is only a picture in the
/// chat: the server took the coins from the sender, and nothing of value goes
/// to whoever receives it, so a made-up gift packet costs nobody anything.
class PeerGift extends TransportEvent {
  final String key;
  const PeerGift(this.key);
}

/// The other person's camera or microphone turned on or off.
class PeerMediaChanged extends TransportEvent {
  const PeerMediaChanged();
}

/// The live link between two phones. Messages go straight from one phone to the
/// other; nothing is kept on any server.
abstract class ChatTransport {
  Stream<TransportEvent> get events;
  Future<void> connect(String url, String token);
  Future<void> sendMessage(String id, String text, DateTime at);
  Future<void> sendTyping();
  Future<void> sendBye(String reason);

  /// Leave the LiveKit room now, so the server sees we're gone as soon as we
  /// say goodbye. Safe to call more than once; [close] still cleans up.
  Future<void> hangUp();
  Future<void> sendGift(String key);

  /// Voice and video. A text chat's token can't publish media, so these only
  /// do something in a voice or video match.
  Future<void> setMicrophone(bool on);
  Future<void> setCamera(bool on);
  bool get peerHasVideo;

  /// What the other person's camera shows, or null when it's off.
  Widget? remoteVideo();

  /// A small preview of our own camera, or null when it's off.
  Widget? localVideo();

  Future<void> close();
}

/// Wire format for the "chat" data topic.
class ChatWire {
  static const topic = 'chat';
  static const maxText = 1000;

  static List<int> message(String id, String text, DateTime at) =>
      utf8.encode(jsonEncode({'t': 'msg', 'id': id, 'text': text, 'at': at.toUtc().toIso8601String()}));
  static List<int> typing() => utf8.encode(jsonEncode({'t': 'typing'}));
  static List<int> bye(String reason) => utf8.encode(jsonEncode({'t': 'bye', 'reason': reason}));
  static List<int> gift(String key) => utf8.encode(jsonEncode({'t': 'gift', 'key': key}));

  static final _giftKey = RegExp(r'^[a-z0-9_]{1,32}$');

  /// Reads one packet. Returns null for anything malformed, so a bad packet
  /// from the other side can never crash the chat.
  static TransportEvent? decode(List<int> data) {
    if (data.length > 8 * 1024) return null;
    try {
      final j = jsonDecode(utf8.decode(data));
      if (j is! Map) return null;
      switch (j['t']) {
        case 'msg':
          final text = j['text'];
          final id = j['id'];
          if (text is! String || id is! String || text.trim().isEmpty) return null;
          final at = DateTime.tryParse(j['at']?.toString() ?? '') ?? DateTime.now();
          return PeerMessage(id, text.length > maxText ? text.substring(0, maxText) : text, at);
        case 'typing':
          return const PeerTyping();
        case 'bye':
          return PeerLeft(j['reason']?.toString() ?? 'left');
        case 'gift':
          final key = j['key'];
          if (key is! String || !_giftKey.hasMatch(key)) return null;
          return PeerGift(key);
      }
    } catch (_) {}
    return null;
  }
}

/// LiveKit data channels: reliable, ordered, end-to-end through the SFU only.
class LiveKitChatTransport implements ChatTransport {
  final _events = StreamController<TransportEvent>.broadcast();
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;
  lk.VideoTrack? _remoteVideo;

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  Future<void> connect(String url, String token) async {
    final room = lk.Room(roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true));
    _room = room;
    final listener = room.createListener();
    _listener = listener;
    listener
      ..on<lk.DataReceivedEvent>((e) {
        if (e.topic != null && e.topic != ChatWire.topic) return;
        final ev = ChatWire.decode(e.data);
        if (ev != null && !_events.isClosed) _events.add(ev);
      })
      ..on<lk.TrackSubscribedEvent>((e) {
        if (e.track is lk.VideoTrack) _remoteVideo = e.track as lk.VideoTrack;
        if (!_events.isClosed) _events.add(const PeerMediaChanged());
      })
      ..on<lk.TrackUnsubscribedEvent>((e) {
        if (e.track == _remoteVideo) _remoteVideo = null;
        if (!_events.isClosed) _events.add(const PeerMediaChanged());
      })
      ..on<lk.TrackMutedEvent>((_) {
        if (!_events.isClosed) _events.add(const PeerMediaChanged());
      })
      ..on<lk.TrackUnmutedEvent>((_) {
        if (!_events.isClosed) _events.add(const PeerMediaChanged());
      })
      ..on<lk.ParticipantDisconnectedEvent>((_) {
        if (!_events.isClosed) _events.add(const PeerLeft('peer_left'));
      })
      ..on<lk.RoomDisconnectedEvent>((_) {
        if (!_events.isClosed) _events.add(const PeerLeft('disconnected'));
      });
    await room.connect(url, token);
    if (!_events.isClosed) _events.add(const TransportConnected());
  }

  Future<void> _publish(List<int> data) async {
    final p = _room?.localParticipant;
    if (p == null) return;
    await p.publishData(data, reliable: true, topic: ChatWire.topic);
  }

  @override
  Future<void> sendMessage(String id, String text, DateTime at) => _publish(ChatWire.message(id, text, at));

  @override
  Future<void> sendTyping() async {
    final p = _room?.localParticipant;
    if (p == null) return;
    await p.publishData(ChatWire.typing(), reliable: false, topic: ChatWire.topic);
  }

  @override
  Future<void> sendBye(String reason) async {
    try {
      await _publish(ChatWire.bye(reason));
    } catch (_) {}
  }

  @override
  Future<void> hangUp() async {
    try {
      await _room?.disconnect();
    } catch (_) {}
  }

  @override
  Future<void> sendGift(String key) => _publish(ChatWire.gift(key));

  @override
  Future<void> setMicrophone(bool on) async => _room?.localParticipant?.setMicrophoneEnabled(on);

  @override
  Future<void> setCamera(bool on) async => _room?.localParticipant?.setCameraEnabled(on);

  @override
  bool get peerHasVideo => _remoteVideo != null && !(_remoteVideo!.muted);

  @override
  Widget? remoteVideo() {
    final t = _remoteVideo;
    if (t == null || t.muted) return null;
    return lk.VideoTrackRenderer(t, fit: lk.VideoViewFit.cover);
  }

  @override
  Widget? localVideo() {
    final pubs = _room?.localParticipant?.videoTrackPublications ?? const [];
    final t = pubs.isEmpty ? null : pubs.first.track;
    if (t == null || t.muted) return null;
    return lk.VideoTrackRenderer(t, fit: lk.VideoViewFit.cover);
  }

  @override
  Future<void> close() async {
    _remoteVideo = null;
    await _listener?.dispose();
    _listener = null;
    await _room?.disconnect();
    await _room?.dispose();
    _room = null;
    await _events.close();
  }
}

/// Two in-memory ends that talk to each other. For tests and the demo build.
class LoopbackTransport implements ChatTransport {
  final _events = StreamController<TransportEvent>.broadcast();
  LoopbackTransport? other;
  final sent = <String>[];
  final gifts = <String>[];
  bool closed = false;
  bool mic = false;
  bool camera = false;

  static (LoopbackTransport, LoopbackTransport) pair() {
    final a = LoopbackTransport();
    final b = LoopbackTransport();
    a.other = b;
    b.other = a;
    return (a, b);
  }

  void _deliver(List<int> data) {
    final ev = ChatWire.decode(data);
    if (ev != null && !_events.isClosed) _events.add(ev);
  }

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  Future<void> connect(String url, String token) async => _events.add(const TransportConnected());

  @override
  Future<void> sendMessage(String id, String text, DateTime at) async {
    sent.add(text);
    other?._deliver(ChatWire.message(id, text, at));
  }

  @override
  Future<void> sendTyping() async => other?._deliver(ChatWire.typing());

  @override
  Future<void> sendBye(String reason) async => other?._deliver(ChatWire.bye(reason));

  /// Whether this side left the room.
  bool hungUp = false;

  @override
  Future<void> hangUp() async {
    hungUp = true;
    // Like LiveKit, our own hang-up shows up as a "disconnected" event, and it
    // arrives before the hang-up call returns.
    if (!_events.isClosed) _events.add(const PeerLeft('disconnected'));
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<void> sendGift(String key) async {
    gifts.add(key);
    other?._deliver(ChatWire.gift(key));
  }

  @override
  Future<void> setMicrophone(bool on) async => mic = on;

  @override
  Future<void> setCamera(bool on) async {
    camera = on;
    final o = other;
    if (o != null && !o._events.isClosed) o._events.add(const PeerMediaChanged());
  }

  @override
  bool get peerHasVideo => other?.camera ?? false;

  @override
  Widget? remoteVideo() => peerHasVideo ? const ColoredBox(key: Key('remote_video'), color: Colors.black) : null;

  @override
  Widget? localVideo() => camera ? const ColoredBox(key: Key('local_video'), color: Colors.black54) : null;

  @override
  Future<void> close() async {
    closed = true;
    await _events.close();
  }
}
