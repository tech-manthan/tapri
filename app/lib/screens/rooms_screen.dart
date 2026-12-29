import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../games/catalog.dart';
import '../games/session.dart';
import '../state/app_state.dart';
import '../state/room_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'games_sheet.dart';

/// Rooms of up to 10 people about one topic: text rooms, voice rooms, and
/// creator rooms where the host talks and listeners can tip.
class RoomsScreen extends StatefulWidget {
  const RoomsScreen({super.key});
  @override
  State<RoomsScreen> createState() => _RoomsScreenState();
}

class _RoomsScreenState extends State<RoomsScreen> {
  static const kinds = [('group', 'group_rooms', 'Text'), ('voice', 'voice_rooms', 'Voice'), ('creator', 'creator_rooms', 'Creators')];

  String? _kind;
  List<RoomSummary> _rooms = const [];
  List<String> _topics = const [], _languages = const [];
  bool _loading = false;

  List<(String, String, String)> _on(AppState app) => [
    for (final k in kinds)
      if (app.flags.usable(k.$2)) k,
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final on = _on(context.read<AppState>());
    if (_kind == null && on.isNotEmpty) {
      _kind = on.first.$1;
      _load();
    }
  }

  Future<void> _load() async {
    final kind = _kind;
    if (kind == null) return;
    setState(() => _loading = true);
    try {
      final (rooms, topics, languages) = await context.read<AppState>().api.rooms(kind);
      if (mounted) {
        setState(() {
          _rooms = rooms;
          _topics = topics;
          _languages = languages;
        });
      }
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(Future<RoomJoin> Function() how) async {
    try {
      final join = await how();
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoomScreen(join: join)));
      _load();
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  Future<void> _create() async {
    if (_topics.isEmpty) return;
    var topic = _topics.first;
    var language = _languages.isEmpty ? 'English' : _languages.first;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, set) => AlertDialog(
          title: const Text('Start a room'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('room_topic'),
                initialValue: topic,
                decoration: const InputDecoration(labelText: 'Topic'),
                items: [for (final t in _topics) DropdownMenuItem(value: t, child: Text(t))],
                onChanged: (v) => set(() => topic = v ?? topic),
              ),
              DropdownButtonFormField<String>(
                initialValue: language,
                decoration: const InputDecoration(labelText: 'Language'),
                items: [for (final l in _languages) DropdownMenuItem(value: l, child: Text(l))],
                onChanged: (v) => set(() => language = v ?? language),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
            FilledButton(style: compactButton, key: const Key('room_create_go'), onPressed: () => Navigator.pop(d, true), child: const Text('Start')),
          ],
        ),
      ),
    );
    if (ok == true && mounted) await _open(() => context.read<AppState>().api.createRoom(_kind!, topic, language));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final t = Theme.of(context).textTheme;
    final on = _on(app);
    if (on.isEmpty) {
      return SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('🫖', style: TextStyle(fontSize: 48)),
                const SizedBox(height: 12),
                Text('Rooms', style: t.titleLarge),
                const SizedBox(height: 8),
                Text('Chat with 5 to 10 people about one topic.', style: t.bodyMedium, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                const Pill('Soon'),
              ],
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                Expanded(child: Text('Rooms', style: t.headlineSmall)),
                FilledButton.icon(
                  style: compactButton,
                  key: const Key('room_create'),
                  onPressed: _create,
                  icon: const Icon(Icons.add),
                  label: const Text('Start one'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (on.length > 1)
              SegmentedButton<String>(
                segments: [for (final k in on) ButtonSegment(value: k.$1, label: Text(k.$3))],
                selected: {_kind!},
                onSelectionChanged: (s) {
                  setState(() => _kind = s.first);
                  _load();
                },
              ),
            const SizedBox(height: 12),
            if (_loading) const Center(child: CircularProgressIndicator()),
            if (!_loading && _rooms.isEmpty) Text('No rooms right now. Start one?', style: t.bodyMedium),
            for (final r in _rooms)
              Card(
                child: ListTile(
                  key: Key('room_${r.id}'),
                  title: Text(r.topic),
                  subtitle: Text('${r.language} · ${r.people}/${r.max} people${r.host == null ? '' : ' · hosted by ${r.host}'}'),
                  trailing: r.full ? const Pill('Full') : const Icon(Icons.chevron_right),
                  onTap: r.full ? null : () => _open(() => app.api.joinRoom(r.id)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class RoomScreen extends StatefulWidget {
  final RoomJoin join;
  const RoomScreen({super.key, required this.join});
  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  late final RoomController room;
  final _input = TextEditingController();

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    room = RoomController(room: widget.join, transport: app.newRoomTransport(), api: app.api, filter: app.filter, myId: app.me?.id ?? '', flags: app.flags)
      ..addListener(_changed);
    room.start().catchError((Object _) {
      if (mounted) showSnack(context, "Couldn't connect to the room. Check your internet.");
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    room.removeListener(_changed);
    room.leave();
    room.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final err = await room.send(_input.text);
    if (err != null) {
      if (mounted) showSnack(context, err);
      return;
    }
    _input.clear();
  }

  Future<void> _tip() async {
    final app = context.read<AppState>();
    final coins = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Wrap(
          spacing: 12,
          runSpacing: 12,
          alignment: WrapAlignment.center,
          children: [
            for (final n in const [10, 25, 50, 100]) ActionChip(key: Key('tip_$n'), label: Text('🪙 $n'), onPressed: () => Navigator.pop(c, n)),
          ],
        ),
      ),
    );
    if (coins == null) return;
    try {
      app.setCoins(await app.api.tip(room.room.id, coins));
      if (mounted) showSnack(context, 'You tipped $coins coins.');
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  Future<void> _member(RoomMember m) async {
    final app = context.read<AppState>();
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(m.nickname)),
            if (room.isHost && room.hasVoice)
              ListTile(
                key: const Key('member_speaker'),
                leading: Icon(m.speaker ? Icons.mic_off : Icons.mic),
                title: Text(m.speaker ? 'Stop them speaking' : 'Let them speak'),
                onTap: () => Navigator.pop(c, m.speaker ? 'unspeak' : 'speak'),
              ),
            if (room.isHost)
              ListTile(
                key: const Key('member_remove'),
                leading: const Icon(Icons.person_remove),
                title: const Text('Remove from room'),
                onTap: () => Navigator.pop(c, 'remove'),
              ),
            ListTile(
              key: const Key('member_report'),
              leading: const Icon(Icons.flag),
              title: const Text('Report and block'),
              onTap: () => Navigator.pop(c, 'report'),
            ),
          ],
        ),
      ),
    );
    try {
      switch (action) {
        case 'speak' || 'unspeak':
          await app.api.setSpeaker(room.room.id, m.id, action == 'speak');
          await room.refreshMembers();
        case 'remove':
          await app.api.removeFromRoom(room.room.id, m.id);
          await room.refreshMembers();
        case 'report':
          if (!mounted) return;
          final reason = await showModalBottomSheet<String>(
            context: context,
            showDragHandle: true,
            builder: (c) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [for (final r in ReportReason.all) ListTile(title: Text(r.label), onTap: () => Navigator.pop(c, r.code))],
              ),
            ),
          );
          if (reason != null) await room.report(m.id, reason);
      }
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final g = room.games.current;
    final gamesOn = app.flags.usable('icebreakers') && room.games.available().isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.join.topic),
        actions: [
          if (gamesOn && !room.gone)
            IconButton(
              key: const Key('room_games'),
              tooltip: 'Games',
              onPressed: () => showGamesSheet(context, hub: room.games),
              icon: const Icon(Icons.sports_esports),
            ),
          if (room.tips && !room.isHost && !room.gone)
            IconButton(
              key: const Key('room_tip'),
              tooltip: 'Tip the host',
              onPressed: _tip,
              icon: const Text('🪙', style: TextStyle(fontSize: 20)),
            ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 84,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: [
                for (final m in room.members)
                  GestureDetector(
                    key: Key('member_${m.id}'),
                    onTap: m.id == room.myId ? null : () => _member(m),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Column(
                        children: [
                          Stack(
                            children: [
                              AvatarBubble(avatar: m.avatar, size: 44),
                              if (m.speaker) Positioned(right: 0, bottom: 0, child: Icon(Icons.mic, size: 14, color: c.primary)),
                              if (m.hand) const Positioned(left: 0, top: 0, child: Text('✋', style: TextStyle(fontSize: 12))),
                            ],
                          ),
                          Text(m.id == room.myId ? 'You' : m.nickname, style: t.bodySmall, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (room.hasVoice && !room.gone)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  if (room.canSpeak)
                    FilledButton.tonalIcon(
                      style: compactButton,
                      key: const Key('room_mic'),
                      onPressed: () => room.setMic(!room.micOn),
                      icon: Icon(room.micOn ? Icons.mic : Icons.mic_off),
                      label: Text(room.micOn ? 'Mute' : 'Unmute'),
                    )
                  else
                    TextButton.icon(
                      key: const Key('room_hand'),
                      onPressed: () => app.api.raiseHand(room.room.id).then((_) => room.refreshMembers()).catchError((_) {}),
                      icon: const Text('✋'),
                      label: const Text('Ask to speak'),
                    ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              reverse: true,
              padding: const EdgeInsets.all(12),
              children: [
                if (room.gone && room.notice != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(room.notice!, key: const Key('room_gone')),
                    ),
                  ),
                if (g != null && g.phase == SessionPhase.invited)
                  Panel(
                    key: const Key('room_game_invite'),
                    child: Row(
                      children: [
                        Text(gameByKey(g.kind.key)?.emoji ?? '🎮', style: const TextStyle(fontSize: 24)),
                        const SizedBox(width: 8),
                        Expanded(child: Text('Play ${gameByKey(g.kind.key)?.name ?? 'a game'}?')),
                        TextButton(onPressed: g.decline, child: const Text('No')),
                        FilledButton(
                          style: compactButton,
                          onPressed: () {
                            g.accept();
                            showGamesSheet(context, hub: room.games);
                          },
                          child: const Text('Play'),
                        ),
                      ],
                    ),
                  ),
                for (final l in room.lines.reversed)
                  l.m.isNote
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(l.m.text, style: t.bodySmall),
                          ),
                        )
                      : Align(
                          alignment: l.m.mine ? Alignment.centerRight : Alignment.centerLeft,
                          child: Container(
                            margin: const EdgeInsets.symmetric(vertical: 3),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.75),
                            decoration: BoxDecoration(color: l.m.mine ? c.primary : c.surface, borderRadius: BorderRadius.circular(16)),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (!l.m.mine) Text(room.nameOf(l.from), style: t.labelSmall?.copyWith(color: c.text2)),
                                Text(
                                  l.m.shown,
                                  style: TextStyle(
                                    color: l.m.mine ? Colors.white : (l.m.isHidden ? c.text2 : c.ink),
                                    fontStyle: l.m.isHidden ? FontStyle.italic : FontStyle.normal,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
              ],
            ),
          ),
          if (!room.gone)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('room_input'),
                        controller: _input,
                        maxLength: 500,
                        decoration: const InputDecoration(hintText: 'Say something', counterText: ''),
                        onSubmitted: (_) => _send(),
                      ),
                    ),
                    IconButton(key: const Key('room_send'), onPressed: _send, icon: const Icon(Icons.send)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
