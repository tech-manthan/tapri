import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../widgets/common.dart';
import 'chat_screen.dart';

/// Chats that ended in the last few minutes. If both people ask, they're
/// connected again; both pay the reconnect price.
class ReconnectScreen extends StatefulWidget {
  const ReconnectScreen({super.key});
  @override
  State<ReconnectScreen> createState() => _ReconnectScreenState();
}

class _ReconnectScreenState extends State<ReconnectScreen> {
  List<ReconnectChat> _chats = const [];
  int _cost = 0;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    // While we've asked someone, check whether they asked too.
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final (cost, chats) = await context.read<AppState>().api.reconnectList();
      if (mounted) {
        setState(() {
          _cost = cost;
          _chats = chats;
        });
      }
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  Future<void> _check() async {
    if (!_chats.any((c) => c.iAsked)) return;
    final app = context.read<AppState>();
    try {
      final s = await app.api.poll();
      if (s is Matched && mounted) {
        _poll?.cancel();
        await app.refresh();
        if (mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChatScreen(match: s.match)));
        return;
      }
      await _load();
    } catch (_) {}
  }

  Future<void> _ask(ReconnectChat c) async {
    final app = context.read<AppState>();
    try {
      final (status, match) = await app.api.reconnect(c.roomId);
      if (!mounted) return;
      if (match != null) {
        await app.refresh();
        if (mounted) Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChatScreen(match: match)));
        return;
      }
      showSnack(context, switch (status) {
        'asked' => "Asked. If they ask too, you'll be connected.",
        'busy' => "They're in another chat. Try again in a bit.",
        'needs_coins' => "One of you doesn't have enough coins.",
        _ => 'Done.',
      });
      await _load();
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Reconnect')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Skipped someone too soon? If you both ask within a few minutes, you can chat again. It costs $_cost coins each.', style: t.bodyMedium),
          const SizedBox(height: 16),
          if (_chats.isEmpty) Text('No recent chats to reopen.', style: t.bodyMedium),
          for (final c in _chats)
            ListTile(
              leading: AvatarBubble(avatar: c.avatar, size: 40),
              title: Text(c.nickname),
              subtitle: Text(c.theyAsked ? 'They want to reconnect!' : (c.iAsked ? 'Waiting for them' : 'Ended a few minutes ago')),
              trailing: c.iAsked
                  ? const Icon(Icons.hourglass_top)
                  : FilledButton.tonal(style: compactButton, key: Key('reconnect_${c.roomId}'), onPressed: () => _ask(c), child: const Text('Ask')),
            ),
        ],
      ),
    );
  }
}
