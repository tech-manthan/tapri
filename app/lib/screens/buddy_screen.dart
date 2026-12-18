import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Tapri Buddy: an AI to chat with while nobody is free. Always labelled as AI.
class BuddyScreen extends StatefulWidget {
  const BuddyScreen({super.key});
  @override
  State<BuddyScreen> createState() => _BuddyScreenState();
}

class _BuddyScreenState extends State<BuddyScreen> {
  final _turns = <Map<String, String>>[];
  final _input = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    setState(() => _busy = true);
    try {
      final recent = _turns.length > 20 ? _turns.sublist(_turns.length - 20) : _turns;
      final text = await context.read<AppState>().api.buddyReply(recent);
      if (mounted) setState(() => _turns.add({'from': 'buddy', 'text': text}));
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _send() {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    final verdict = context.read<AppState>().filter.check(text);
    if (verdict.name != 'ok') {
      showSnack(context, 'Keep it kind and private, even with Buddy.');
      return;
    }
    _input.clear();
    setState(() => _turns.add({'from': 'user', 'text': text.length > 500 ? text.substring(0, 500) : text}));
    _ask();
  }

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    return Scaffold(
      appBar: AppBar(title: const Row(children: [Text('🤖  Tapri Buddy'), SizedBox(width: 8), Pill('AI')])),
      body: Column(children: [
        Expanded(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Center(child: Pill("You're chatting with an AI, not a person.", color: c.text2)),
            const SizedBox(height: 12),
            for (final t in _turns)
              Align(
                alignment: t['from'] == 'user' ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: t['from'] == 'user' ? c.primary : c.surface,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Text(t['text']!, style: TextStyle(color: t['from'] == 'user' ? Colors.white : c.ink)),
                ),
              ),
          ]),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  maxLength: 500,
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(hintText: 'Message Buddy', counterText: ''),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(onPressed: _send, icon: const Icon(Icons.send)),
            ]),
          ),
        ),
      ]),
    );
  }
}
