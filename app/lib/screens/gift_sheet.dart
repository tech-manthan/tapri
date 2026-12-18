import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../state/chat_controller.dart';
import '../widgets/common.dart';
import 'premium_screen.dart';

/// Pick a gift for the person in this chat. The server takes the coins first;
/// only then does the gift show in the chat.
Future<void> showGiftSheet(BuildContext context, {required ChatController chat, required String roomId}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (_) => _GiftSheet(chat: chat, roomId: roomId),
  );
}

class _GiftSheet extends StatefulWidget {
  final ChatController chat;
  final String roomId;
  const _GiftSheet({required this.chat, required this.roomId});
  @override
  State<_GiftSheet> createState() => _GiftSheetState();
}

class _GiftSheetState extends State<_GiftSheet> {
  List<Gift>? _gifts;
  String? _error;
  String? _sending;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    try {
      final (coins, gifts) = await app.api.gifts();
      app.setCoins(coins);
      widget.chat.giftCatalog = {for (final g in gifts) g.key: g};
      if (mounted) setState(() => _gifts = gifts);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _send(Gift g) async {
    if (_sending != null) return;
    setState(() => _sending = g.key);
    final app = context.read<AppState>();
    final nav = Navigator.of(context);
    try {
      app.setCoins(await app.api.sendGift(widget.roomId, g.key));
      await widget.chat.showSentGift(g);
      nav.pop();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _sending = null);
      if (e.code == 'not_enough_coins') {
        nav.pop();
        nav.push(MaterialPageRoute(builder: (_) => const PremiumScreen(coins: true)));
      } else {
        showSnack(context, e.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final coins = context.watch<AppState>().me?.coins ?? 0;
    final gifts = _gifts;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Send a gift', style: t.titleLarge)),
            Pill('🪙 $coins', key: const Key('gift_coins')),
          ]),
          const SizedBox(height: 16),
          if (_error != null)
            Text(_error!)
          else if (gifts == null)
            const Center(child: CircularProgressIndicator())
          else
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final g in gifts)
                SizedBox(
                  width: 96,
                  child: OutlinedButton(
                    key: Key('gift_${g.key}'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(96, 96), padding: const EdgeInsets.all(8)),
                    onPressed: _sending == null ? () => _send(g) : null,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(g.emoji, style: const TextStyle(fontSize: 30)),
                      Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text('🪙 ${g.cost}', style: const TextStyle(fontSize: 12)),
                    ]),
                  ),
                ),
            ]),
        ]),
      ),
    );
  }
}
