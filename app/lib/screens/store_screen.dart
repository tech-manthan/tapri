import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'chat_extras.dart';

/// Chat skins, profile themes and voice filters, bought with coins.
class StoreScreen extends StatefulWidget {
  const StoreScreen({super.key});
  @override
  State<StoreScreen> createState() => _StoreScreenState();
}

class _StoreScreenState extends State<StoreScreen> {
  List<StoreItem> _items = const [];
  String? _skin, _theme;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    try {
      final (coins, items, skin, theme) = await app.api.store();
      app.setCoins(coins);
      setState(() {
        _items = items;
        _skin = skin;
        _theme = theme;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
      setState(() => _loading = false);
    }
  }

  Future<void> _buy(StoreItem i) async {
    final app = context.read<AppState>();
    try {
      app.setCoins(await app.api.buyItem(i.key));
      await app.reloadStore();
      await _load();
      if (mounted) showSnack(context, '${i.name} is yours.');
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  Future<void> _wear(StoreItem i) async {
    final app = context.read<AppState>();
    try {
      await app.api.wear(chatSkin: i.kind == 'skin' ? i.key : null, profileTheme: i.kind == 'theme' ? i.key : null);
      await app.refresh();
      await _load();
    } on ApiException catch (e) {
      if (mounted) showSnack(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final t = Theme.of(context).textTheme;
    final c = TapriColors.of(context);
    Widget section(String title, String kind, String note) {
      final items = _items.where((i) => i.kind == kind).toList();
      if (items.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 16),
          Text(title, style: t.titleMedium),
          Text(note, style: t.bodySmall?.copyWith(color: c.text2)),
          const SizedBox(height: 8),
          for (final i in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Panel(
                child: Row(
                  children: [
                    _Swatch(i),
                    const SizedBox(width: 12),
                    Expanded(child: Text(i.name, style: t.titleSmall)),
                    if (!i.owned)
                      FilledButton.tonal(style: compactButton, key: Key('buy_${i.key}'), onPressed: () => _buy(i), child: Text('🪙 ${i.cost}'))
                    else if (kind == 'voice_filter')
                      const Pill('Yours')
                    else if ((kind == 'skin' ? _skin : _theme) == i.key)
                      const Pill('Wearing')
                    else
                      TextButton(key: Key('wear_${i.key}'), onPressed: () => _wear(i), child: const Text('Use')),
                  ],
                ),
              ),
            ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Store'),
        actions: [
          Center(
            child: Padding(padding: const EdgeInsets.only(right: 16), child: Pill('🪙 ${app.me?.coins ?? 0}')),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text('Coins have no cash value and are only for Tapri.', style: t.bodyMedium),
                section('Chat skins', 'skin', 'How your messages look, to you and to them.'),
                section('Profile themes', 'theme', 'The colour of your card when you match.'),
                section('Voice filters', 'voice_filter', 'Use them in voice chats. Applied on your phone.'),
              ],
            ),
    );
  }
}

class _Swatch extends StatelessWidget {
  final StoreItem i;
  const _Swatch(this.i);
  @override
  Widget build(BuildContext context) {
    if (i.kind == 'voice_filter') return const Text('🎙️', style: TextStyle(fontSize: 28));
    final colors = skinColors(i, mine: true);
    final card = i.data['card'];
    final color = colors?.$1 ?? (card is String && card.length == 7 ? Color(int.parse('FF${card.substring(1)}', radix: 16)) : Colors.grey);
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(10)),
    );
  }
}
