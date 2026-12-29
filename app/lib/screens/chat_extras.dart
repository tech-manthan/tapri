import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../services/chat_transport.dart';
import '../services/media.dart';
import '../services/voice_fx.dart';
import '../state/app_state.dart';
import '../state/chat_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Bubble colours from a store skin, or null for the default look.
(Color bg, Color ink)? skinColors(StoreItem? item, {required bool mine}) {
  if (item == null || item.kind != 'skin') return null;
  Color? parse(Object? v) {
    if (v is! String || !RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(v)) return null;
    return Color(int.parse('FF${v.substring(1)}', radix: 16));
  }

  final bg = parse(item.data[mine ? 'mine' : 'theirs']);
  final ink = parse(item.data[mine ? 'ink' : 'theirs_ink']) ?? (mine ? Colors.white : null);
  if (bg == null) return null;
  return (bg, ink ?? const Color(0xFF16131F));
}

// --- Icebreakers ------------------------------------------------------------

Future<void> showIcebreakers(BuildContext context, ChatController chat) async {
  final list = chat.icebreakerTexts.entries.toList();
  if (list.isEmpty) return;
  list.shuffle();
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('Ask an icebreaker')),
          for (final e in list.take(6))
            ListTile(
              key: Key('ice_${e.key}'),
              leading: const Text('💡'),
              title: Text(e.value),
              onTap: () {
                chat.sendIcebreaker(e.key);
                Navigator.pop(c);
              },
            ),
        ],
      ),
    ),
  );
}

// --- View-once photos -------------------------------------------------------

/// Pick a photo, shrink it, check it on the phone, get the server's ticket,
/// then send it. Any failure stops before anything is sent.
Future<void> sendViewOncePhoto(BuildContext context, ChatController chat) async {
  final app = context.read<AppState>();
  final picked = await ImagePicker().pickImage(source: ImageSource.camera, preferredCameraDevice: CameraDevice.front, imageQuality: 90);
  if (picked == null) return;
  final raw = await picked.readAsBytes();
  final jpeg = preparePhoto(raw);
  if (jpeg == null) {
    if (context.mounted) showSnack(context, "Couldn't use that photo.");
    return;
  }
  final score = await app.scanner.score(jpeg);
  if (score == null) {
    if (context.mounted) showSnack(context, "This phone can't check photos yet, so they can't be sent.");
    return;
  }
  if (score >= NudityScanner.blockAt) {
    if (context.mounted) showSnack(context, "That photo can't be sent. Keep it safe for strangers.");
    return;
  }
  try {
    final (pid, _) = await app.api.photoTicket(chat.match.roomId);
    await chat.sendPhoto(pid, jpeg);
  } on ApiException catch (e) {
    if (context.mounted) showSnack(context, e.message);
  }
}

class PhotoLine extends StatelessWidget {
  final ChatController chat;
  final ChatMessage m;
  const PhotoLine({super.key, required this.chat, required this.m});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final ready = !m.mine && chat.hasPhoto(m.id);
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: ActionChip(
          key: Key('photo_${m.id}'),
          avatar: Icon(m.isHidden ? Icons.block : Icons.photo_camera, size: 18, color: m.isHidden ? c.danger : c.primary),
          label: Text(m.mine ? m.text : (m.isHidden ? m.shown : (ready ? 'Tap to view once' : 'Photo viewed'))),
          onPressed: ready ? () => _open(context) : null,
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final secs = chat.photoSeconds(m.id);
    final bytes = chat.openPhoto(m.id);
    if (bytes == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PhotoViewer(bytes: bytes, seconds: secs),
      ),
    );
  }
}

/// Shows a photo for a few seconds, then it's gone. The whole app blocks
/// screenshots on Android.
class PhotoViewer extends StatefulWidget {
  final Uint8List bytes;
  final int seconds;
  const PhotoViewer({super.key, required this.bytes, required this.seconds});
  @override
  State<PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<PhotoViewer> {
  late int _left = widget.seconds;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _left--);
      if (_left <= 0) {
        _t?.cancel();
        Navigator.of(context).maybePop();
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    widget.bytes.fillRange(0, widget.bytes.length, 0);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white, title: Text('$_left')),
    body: Center(child: memoryImage(widget.bytes)),
  );
}

// --- Watch together ---------------------------------------------------------

/// The YouTube video id in a link someone pastes, or null.
String? youtubeId(String text) {
  final t = text.trim();
  if (ChatWire.videoId.hasMatch(t)) return t;
  final m = RegExp(r'(?:youtube\.com/(?:watch\?v=|shorts/|embed/)|youtu\.be/)([A-Za-z0-9_-]{11})').firstMatch(t);
  return m?.group(1);
}

Future<void> proposeWatch(BuildContext context, ChatController chat) async {
  final c = TextEditingController();
  final id = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Watch together'),
      content: TextField(
        controller: c,
        decoration: const InputDecoration(hintText: 'Paste a YouTube link'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(style: compactButton, onPressed: () => Navigator.pop(d, youtubeId(c.text)), child: const Text('Ask them')),
      ],
    ),
  );
  c.dispose();
  if (id == null) {
    if (context.mounted) showSnack(context, "That doesn't look like a YouTube link.");
    return;
  }
  await chat.sendWatch('load', videoId: id);
}

class WatchPanel extends StatefulWidget {
  final ChatController chat;
  const WatchPanel({super.key, required this.chat});
  @override
  State<WatchPanel> createState() => _WatchPanelState();
}

class _WatchPanelState extends State<WatchPanel> {
  YoutubePlayerController? _player;
  String? _loaded;

  /// The offered video's title, fetched only when they ask to see it, so
  /// nothing goes to YouTube before they choose to.
  String? _title;
  String? _titleFor;

  Future<void> _preview(String id) async {
    setState(() {
      _title = 'Looking it up…';
      _titleFor = id;
    });
    String text;
    try {
      final r = await http
          .get(Uri.https('www.youtube.com', '/oembed', {'url': 'https://www.youtube.com/watch?v=$id', 'format': 'json'}))
          .timeout(const Duration(seconds: 8));
      final t = r.statusCode == 200 ? (jsonDecode(r.body) as Map)['title'] : null;
      text = t is String && t.trim().isNotEmpty
          ? '"${t.length > 100 ? '${t.substring(0, 100)}…' : t}"'
          // Age-restricted and private videos have no public title.
          : "This video can't be previewed. It may be age-restricted or private.";
    } catch (_) {
      text = "Couldn't look it up.";
    }
    if (mounted && _titleFor == id) setState(() => _title = text);
  }

  @override
  void initState() {
    super.initState();
    widget.chat.watch.addListener(_sync);
  }

  @override
  void dispose() {
    widget.chat.watch.removeListener(_sync);
    _player?.close();
    super.dispose();
  }

  Future<void> _sync() async {
    final w = widget.chat.watch;
    if (w.videoId != _loaded) {
      await _player?.close();
      _player = w.videoId == null
          ? null
          : YoutubePlayerController.fromVideoId(
              videoId: w.videoId!,
              // Our own buttons play and pause for both, so YouTube's are hidden.
              params: const YoutubePlayerParams(showControls: false, strictRelatedVideos: true, privacyEnhancedMode: true),
            );
      _loaded = w.videoId;
    }
    final p = _player;
    final seek = w.seekTo;
    if (p != null && seek != null) {
      w.seekTo = null;
      await p.seekTo(seconds: seek / 1000, allowSeekAhead: true);
      w.playing ? await p.playVideo() : await p.pauseVideo();
    }
    if (mounted) setState(() {});
  }

  Future<void> _control(String action) async {
    final p = _player;
    if (p == null) return;
    final pos = ((await p.currentTime) * 1000).round();
    action == 'play' ? await p.playVideo() : await p.pauseVideo();
    await widget.chat.sendWatch(action, positionMs: pos);
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.chat.watch;
    final t = Theme.of(context).textTheme;
    if (w.offered != null) {
      return Panel(
        key: const Key('watch_offer'),
        child: Row(
          children: [
            const Text('📺', style: TextStyle(fontSize: 24)),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('They want to watch a YouTube video together.'),
                  if (_titleFor == w.offered && _title != null)
                    Text(_title!, key: const Key('watch_title'), style: t.bodySmall)
                  else
                    TextButton(key: const Key('watch_preview'), onPressed: () => _preview(w.offered!), child: const Text('See what it is')),
                ],
              ),
            ),
            TextButton(onPressed: () => widget.chat.sendWatch('stop'), child: const Text('No')),
            FilledButton(
              style: compactButton,
              key: const Key('watch_accept'),
              onPressed: () => widget.chat.sendWatch('accept', videoId: w.offered),
              child: const Text('Watch'),
            ),
          ],
        ),
      );
    }
    if (w.waitingForThem) return Center(child: Text('Waiting for them to say yes…', style: t.bodyMedium));
    final p = _player;
    if (p == null) return const SizedBox.shrink();
    return Column(
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: YoutubePlayer(controller: p),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(onPressed: () => _control('play'), icon: const Icon(Icons.play_arrow)),
            IconButton(onPressed: () => _control('pause'), icon: const Icon(Icons.pause)),
            TextButton(onPressed: () => widget.chat.sendWatch('stop'), child: const Text('Stop watching')),
          ],
        ),
      ],
    );
  }
}

// --- Voice filters ----------------------------------------------------------

/// The voice filters this person owns, to pick from during a voice chat.
class VoiceFilterPicker extends StatefulWidget {
  const VoiceFilterPicker({super.key});
  @override
  State<VoiceFilterPicker> createState() => _VoiceFilterPickerState();
}

class _VoiceFilterPickerState extends State<VoiceFilterPicker> {
  String? _on;

  @override
  void dispose() {
    if (_on != null) VoiceEffects.set(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final owned = app.storeItems.values.where((i) => i.kind == 'voice_filter' && i.owned).toList();
    if (owned.isEmpty) return const SizedBox.shrink();
    return PopupMenuButton<String?>(
      key: const Key('voice_filter'),
      tooltip: 'Voice filter',
      icon: Icon(_on == null ? Icons.graphic_eq : Icons.auto_fix_high),
      onSelected: (key) async {
        final effect = key == null ? null : app.storeItems[key]?.data['effect'] as String?;
        final ok = await VoiceEffects.set(effect);
        if (!context.mounted) return;
        if (!ok && effect != null) {
          showSnack(context, "Voice filters don't work on this phone yet.");
          return;
        }
        setState(() => _on = effect);
      },
      itemBuilder: (_) => [const PopupMenuItem(value: null, child: Text('No filter')), for (final i in owned) PopupMenuItem(value: i.key, child: Text(i.name))],
    );
  }
}
