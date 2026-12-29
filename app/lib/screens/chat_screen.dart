import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../state/chat_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../games/catalog.dart';
import '../games/session.dart';
import 'matching_screen.dart';
import 'games_sheet.dart';
import 'gift_sheet.dart';
import 'report_sheet.dart';

class ChatScreen extends StatefulWidget {
  final MatchFound match;
  const ChatScreen({super.key, required this.match});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final ChatController chat;
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _leaving = false;
  bool _friendAsked = false;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    chat = ChatController(match: widget.match, transport: app.newTransport(), filter: app.filter, myId: app.me?.id, flags: app.flags)
      ..addListener(_onChange)
      ..start();
    final hub = chat.games;
    if (hub != null) {
      hub.addListener(_onChange);
      // Coin games: the server replays the finished game before paying out.
      if (app.flags.usable('game_rewards')) {
        hub.onRatedStart = (g) => app.api.startGame(widget.match.roomId, g.gid, g.kind.key).catchError((_) {});
        hub.onRatedEnd = (g) => _reportGame(g);
      }
    }
    if (app.flags.usable('gifts_coins')) _loadGifts(app);
  }

  /// Load the gift list up front so a gift from the other side can be shown.
  Future<void> _loadGifts(AppState app) async {
    try {
      final (coins, gifts) = await app.api.gifts();
      chat.giftCatalog = {for (final g in gifts) g.key: g};
      app.setCoins(coins);
    } catch (_) {}
  }

  Future<void> _reportGame(GameSession g) async {
    if (g.forfeit || g.engine?.result == null) return;
    final app = context.read<AppState>();
    try {
      final coins = await app.api.reportGame(g.gid, g.mySeat, g.movesForServer);
      if (coins != null && coins > 0 && mounted) {
        showSnack(context, 'You won $coins coins.');
        await app.refresh();
      }
    } catch (_) {}
  }

  void _openGames() => showGamesSheet(context, hub: chat.games!);

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
    if (chat.phase == ChatPhase.ended && chat.endReason != null && !_leaving) {
      // The other side left: tell the server so the match is closed.
      _closeOnServer('peer_left');
    }
  }

  @override
  void dispose() {
    chat.games?.removeListener(_onChange);
    chat.removeListener(_onChange);
    chat.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _closeOnServer(String reason) async {
    final app = context.read<AppState>();
    try {
      final left = await app.api.leave(widget.match.roomId, reason);
      app.setSkipsLeft(left);
    } on ApiException catch (e) {
      if (mounted && e.code != 'not_found') showSnack(context, e.message);
    }
  }

  Future<void> _send() async {
    final text = _input.text;
    final refused = await chat.send(text);
    if (refused == null) _input.clear();
  }

  /// Skip during a live chat counts against the daily skips; Next after the
  /// other person left does not.
  Future<void> _next({required bool skip}) async {
    if (_leaving) return;
    _leaving = true;
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    await chat.leave(skip ? 'skip' : 'next');
    try {
      app.setSkipsLeft(await app.api.leave(widget.match.roomId, skip ? 'skip' : 'next'));
    } on ApiException catch (e) {
      if (e.code == 'out_of_skips' || e.code == 'cooldown') {
        if (mounted) showSnack(context, e.message);
        nav.pop();
        return;
      }
    }
    if (app.skipsLeft == 0) {
      nav.pop();
      return;
    }
    nav.pushReplacement(MaterialPageRoute(builder: (_) => MatchingScreen(mode: widget.match.mode)));
  }

  Future<void> _exit() async {
    if (_leaving) return;
    _leaving = true;
    final nav = Navigator.of(context);
    if (chat.phase != ChatPhase.ended) {
      await chat.leave('left');
      await _closeOnServer('left');
    }
    nav.pop();
  }

  Future<void> _report() async {
    final reported = await showReportSheet(context, chat: chat, peer: widget.match.peer, roomId: widget.match.roomId);
    if (reported == true && mounted) {
      _leaving = true;
      await chat.leave('report');
      if (mounted) {
        showSnack(context, 'Thanks. We review every report.');
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _block() async {
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    try {
      await app.api.block(widget.match.peer.id);
      _leaving = true;
      // 'block' is free on the server only because the block was just saved.
      await chat.leave('block');
      await _closeOnServer('block');
      nav.pop();
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  Future<void> _addFriend() async {
    final app = context.read<AppState>();
    try {
      final status = await app.api.requestFriend(widget.match.roomId);
      setState(() => _friendAsked = true);
      if (mounted) showSnack(context, status == 'friends' ? 'You are friends now.' : 'Asked. If they ask too, you become friends.');
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final peer = widget.match.peer;
    final ended = chat.phase == ChatPhase.ended;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(onPressed: _exit, icon: const Icon(Icons.close)),
          titleSpacing: 0,
          title: Row(children: [
            AvatarBubble(avatar: peer.avatar, size: 36),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(child: Text(peer.nickname, style: t.titleMedium, overflow: TextOverflow.ellipsis)),
                  if (peer.verified && app.flags['verified_badge'].on) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.verified, size: 16, color: c.primary),
                  ],
                ]),
                Text(
                  chat.peerTyping ? 'typing…' : (ended ? 'left the chat' : (chat.phase == ChatPhase.live ? 'online' : 'connecting…')),
                  style: t.bodyMedium?.copyWith(fontSize: 12),
                ),
              ]),
            ),
          ]),
          actions: [
            if (app.flags.usable('add_friend') && !ended)
              IconButton(
                tooltip: 'Add friend',
                onPressed: _friendAsked ? null : _addFriend,
                icon: Icon(_friendAsked ? Icons.favorite : Icons.favorite_border),
              ),
            if (chat.games != null && chat.games!.available().isNotEmpty && !ended)
              IconButton(
                key: const Key('games'),
                tooltip: 'Play a game',
                onPressed: _openGames,
                icon: const Icon(Icons.sports_esports),
              ),
            if (app.flags.usable('gifts_coins') && !ended)
              IconButton(
                key: const Key('gift'),
                tooltip: 'Send a gift',
                onPressed: () => showGiftSheet(context, chat: chat, roomId: widget.match.roomId),
                icon: const Icon(Icons.card_giftcard),
              ),
            PopupMenuButton<String>(
              key: const Key('chat_menu'),
              onSelected: (v) => v == 'report' ? _report() : _block(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'report', child: Text('Report')),
                PopupMenuItem(value: 'block', child: Text('Block')),
              ],
            ),
          ],
        ),
        body: Column(children: [
          if (chat.hasMedia) _MediaPanel(chat: chat, peer: peer, ended: ended),
          Expanded(
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.all(16),
              children: [
                Center(child: Pill("This chat isn't saved. Be kind.", color: c.text2)),
                const SizedBox(height: 12),
                if (widget.match.sharedInterests.isNotEmpty)
                  Center(child: Text('You both like ${widget.match.sharedInterests.join(', ')}', style: t.bodyMedium)),
                if (widget.match.icebreaker != null) ...[
                  const SizedBox(height: 12),
                  Panel(key: const Key('icebreaker'), child: Text('💡 ${widget.match.icebreaker}', style: t.bodyLarge)),
                ],
                const SizedBox(height: 12),
                for (final m in chat.messages)
                  m.isGift
                      ? _GiftLine(m)
                      : (m.kind == 'game' ? _NoteLine(m) : _Bubble(m)),
                if (chat.games?.current case final g? when g.phase == SessionPhase.invited)
                  _InviteCard(session: g, onOpen: _openGames),
                if (chat.games?.current case final g? when g.active && g.phase != SessionPhase.invited)
                  Center(
                    child: TextButton.icon(
                      key: const Key('game_open'),
                      onPressed: _openGames,
                      icon: const Icon(Icons.sports_esports),
                      label: Text('Back to ${gameByKey(g.kind.key)?.name ?? 'the game'}'),
                    ),
                  ),
                if (ended) ...[
                  const SizedBox(height: 16),
                  Center(child: Text(_endText(chat.endReason), key: const Key('ended'), style: t.bodyMedium)),
                ],
              ],
            ),
          ),
          if (chat.notice != null)
            Container(
              width: double.infinity,
              color: c.danger.withValues(alpha: 0.1),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(chat.notice!, key: const Key('notice'), style: TextStyle(color: c.danger)),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: ended
                  ? FilledButton(key: const Key('next'), onPressed: () => _next(skip: false), child: const Text('Next person'))
                  : Row(children: [
                      OutlinedButton(
                        key: const Key('skip'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size(72, 52)),
                        onPressed: () => _next(skip: true),
                        child: Text(app.skipsLeft == null ? 'Skip' : 'Skip\n${app.skipsLeft} left',
                            textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('message'),
                          controller: _input,
                          maxLength: ChatController.maxLength,
                          minLines: 1,
                          maxLines: 4,
                          textInputAction: TextInputAction.send,
                          onChanged: (_) => chat.typing(),
                          onSubmitted: (_) => _send(),
                          enabled: chat.phase == ChatPhase.live,
                          decoration: const InputDecoration(hintText: 'Say hi', counterText: ''),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(key: const Key('send'), onPressed: _send, icon: const Icon(Icons.send)),
                    ]),
            ),
          ),
        ]),
      ),
    );
  }

  static String _endText(String? reason) => switch (reason) {
        'disconnected' => 'The connection dropped.',
        'connect_failed' => "Couldn't connect. Try the next person.",
        _ => 'They left the chat.',
      };
}

class _NoteLine extends StatelessWidget {
  final ChatMessage m;
  const _NoteLine(this.m);
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Pill('🎮 ${m.text}', color: TapriColors.of(context).text2),
        ),
      );
}

class _InviteCard extends StatelessWidget {
  final GameSession session;
  final VoidCallback onOpen;
  const _InviteCard({required this.session, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final spec = gameByKey(session.kind.key);
    return Panel(
      key: const Key('game_invite'),
      child: Row(children: [
        Text(spec?.emoji ?? '🎮', style: const TextStyle(fontSize: 28)),
        const SizedBox(width: 12),
        Expanded(child: Text('Play ${spec?.name ?? 'a game'}?')),
        TextButton(key: const Key('game_decline'), onPressed: session.decline, child: const Text('No thanks')),
        FilledButton(
          key: const Key('game_accept'),
          onPressed: () {
            session.accept();
            onOpen();
          },
          child: const Text('Play'),
        ),
      ]),
    );
  }
}

class _GiftLine extends StatelessWidget {
  final ChatMessage m;
  const _GiftLine(this.m);
  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Pill(m.mine ? 'You sent ${m.text}' : 'They sent ${m.text}', color: c.primary),
      ),
    );
  }
}

/// The voice or video part of a chat: who you're talking to, and the
/// microphone and camera buttons.
class _MediaPanel extends StatelessWidget {
  final ChatController chat;
  final Peer peer;
  final bool ended;
  const _MediaPanel({required this.chat, required this.peer, required this.ended});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final remote = chat.isVideo && !ended ? chat.transport.remoteVideo() : null;
    final local = chat.isVideo && !ended ? chat.transport.localVideo() : null;
    final live = chat.phase == ChatPhase.live;
    return Container(
      key: const Key('media_panel'),
      height: chat.isVideo ? 300 : 150,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(20)),
      child: Stack(children: [
        Positioned.fill(
          child: remote ??
              Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AvatarBubble(avatar: peer.avatar, size: 64),
                  const SizedBox(height: 8),
                  Text(chat.isVideo ? (ended ? 'Call ended' : 'Camera off') : (ended ? 'Call ended' : 'Voice chat'), style: t.bodyMedium),
                ]),
              ),
        ),
        if (local != null)
          Positioned(
            right: 10,
            top: 10,
            width: 90,
            height: 120,
            child: ClipRRect(borderRadius: BorderRadius.circular(12), child: local),
          ),
        if (!ended)
          Positioned(
            left: 0,
            right: 0,
            bottom: 10,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton.filledTonal(
                key: const Key('mic'),
                tooltip: chat.micOn ? 'Mute' : 'Unmute',
                onPressed: live ? () => chat.toggleMic() : null,
                icon: Icon(chat.micOn ? Icons.mic : Icons.mic_off),
              ),
              if (chat.isVideo) ...[
                const SizedBox(width: 16),
                IconButton.filledTonal(
                  key: const Key('camera'),
                  tooltip: chat.cameraOn ? 'Turn camera off' : 'Turn camera on',
                  onPressed: live ? () => chat.toggleCamera() : null,
                  icon: Icon(chat.cameraOn ? Icons.videocam : Icons.videocam_off),
                ),
              ],
            ]),
          ),
      ]),
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatMessage m;
  const _Bubble(this.m);

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    const r = Radius.circular(18);
    const s = Radius.circular(6);
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.75),
        decoration: BoxDecoration(
          color: m.mine ? c.primary : c.surface,
          borderRadius: m.mine
              ? const BorderRadius.only(topLeft: r, topRight: r, bottomLeft: r, bottomRight: s)
              : const BorderRadius.only(topLeft: r, topRight: r, bottomLeft: s, bottomRight: r),
        ),
        child: Text(m.shown,
            style: TextStyle(
                color: m.mine ? Colors.white : (m.isHidden ? c.text2 : c.ink),
                fontSize: 15,
                fontStyle: m.isHidden ? FontStyle.italic : FontStyle.normal)),
      ),
    );
  }
}
