import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'buddy_screen.dart';
import 'chat_screen.dart';

/// Waiting for a match. Polls the server every 2 seconds.
class MatchingScreen extends StatefulWidget {
  final String mode;
  final Duration pollEvery;
  const MatchingScreen({super.key, this.mode = 'text', this.pollEvery = const Duration(seconds: 2)});
  @override
  State<MatchingScreen> createState() => _MatchingScreenState();
}

class _MatchingScreenState extends State<MatchingScreen> {
  Timer? _poll;
  Timer? _clock;
  int _secs = 0;
  bool _buddyOffer = false;
  String? _error;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() => _secs++));
    _join();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _join() async {
    final app = context.read<AppState>();
    try {
      _handle(await app.api.join(mode: widget.mode, mood: app.mood, filters: app.matchFilters, event: app.event?.id));
    } on ApiException catch (e) {
      _fail(e);
    }
  }

  void _handle(MatchState s) {
    if (!mounted || _done) return;
    switch (s) {
      case Matched(:final match):
        _done = true;
        _poll?.cancel();
        Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChatScreen(match: match)));
      case Waiting(:final online, :final aiBuddyOffer):
        context.read<AppState>().online = online;
        setState(() => _buddyOffer = aiBuddyOffer && context.read<AppState>().flags.usable('ai_buddy'));
        _poll ??= Timer.periodic(widget.pollEvery, (_) => _tick());
      case Idle():
        // The server dropped us from the queue (timeout or restart): join again.
        _join();
    }
  }

  Future<void> _tick() async {
    try {
      _handle(await context.read<AppState>().api.poll());
    } on ApiException catch (e) {
      if (e.status == 0) return; // brief network blip, keep waiting
      _fail(e);
    }
  }

  void _fail(ApiException e) {
    _poll?.cancel();
    _clock?.cancel();
    if (mounted) setState(() => _error = e.message);
  }

  Future<void> _cancel() async {
    _done = true;
    _poll?.cancel();
    final nav = Navigator.of(context);
    try {
      await context.read<AppState>().api.cancel();
    } catch (_) {}
    nav.pop();
  }

  Future<void> _buddy() async {
    _done = true;
    _poll?.cancel();
    final nav = Navigator.of(context);
    try {
      await context.read<AppState>().api.cancel();
    } catch (_) {}
    nav.pushReplacement(MaterialPageRoute(builder: (_) => const BuddyScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final mm = (_secs ~/ 60).toString();
    final ss = (_secs % 60).toString().padLeft(2, '0');
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(children: [
              Align(alignment: Alignment.centerLeft, child: IconButton(onPressed: _cancel, icon: const Icon(Icons.close))),
              const Spacer(),
              if (_error == null) ...[
                const TapriLogo(size: 120),
                const SizedBox(height: 24),
                Text('Finding someone for you…', style: t.titleLarge, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text('$mm:$ss · ${app.online} online', key: const Key('timer'), style: t.bodyMedium),
                if (_buddyOffer) ...[
                  const SizedBox(height: 32),
                  Panel(
                    key: const Key('buddy_offer'),
                    onTap: _buddy,
                    child: Row(children: [
                      const Text('🤖', style: TextStyle(fontSize: 28)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Chat with Tapri Buddy', style: t.titleMedium),
                          Text("It's an AI, not a person. Here while you wait.", style: t.bodyMedium),
                        ]),
                      ),
                    ]),
                  ),
                ],
              ] else ...[
                Icon(Icons.error_outline, size: 56, color: c.danger),
                const SizedBox(height: 16),
                Text(_error!, key: const Key('error'), style: t.titleMedium, textAlign: TextAlign.center),
              ],
              const Spacer(),
              OutlinedButton(onPressed: _cancel, child: Text(_error == null ? 'Stop looking' : 'Back')),
              const SizedBox(height: 16),
              // Ads only while waiting, never on a live chat.
              if (app.showAds) app.ads.banner(),
            ]),
          ),
        ),
      ),
    );
  }
}
