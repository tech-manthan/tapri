import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/billing.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Tapri Plus and coin packs, sold through Google Play.
class PremiumScreen extends StatefulWidget {
  final bool coins;
  const PremiumScreen({super.key, this.coins = false});
  @override
  State<PremiumScreen> createState() => _PremiumScreenState();
}

class _PremiumScreenState extends State<PremiumScreen> {
  late final Future<(bool, List<StoreProduct>)> _load;

  static const perks = [
    ('🚫', 'No ads'),
    ('⏭️', 'Unlimited skips'),
    ('📍', 'Region and age filters'),
    ('⚡', 'Matched faster'),
    ('🎨', 'Chat themes'),
  ];

  @override
  void initState() {
    super.initState();
    final billing = context.read<AppState>().billing;
    final ids = widget.coins ? BillingService.coinPacks.toSet() : {BillingService.plusMonthly, BillingService.plusYearly};
    _load = () async {
      if (!await billing.available()) return (false, <StoreProduct>[]);
      return (true, await billing.products(ids));
    }();
  }

  Future<void> _buy(String id) async {
    final app = context.read<AppState>();
    try {
      await app.buy(id);
    } catch (_) {
      if (mounted) showSnack(context, "Couldn't open Google Play. Try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final plus = app.me?.plus ?? false;
    return Scaffold(
      appBar: AppBar(title: Text(widget.coins ? 'Coins' : 'Tapri Plus')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        if (widget.coins) ...[
          Text('🪙 ${app.me?.coins ?? 0}', style: t.headlineMedium),
          const SizedBox(height: 8),
          Text('Send gifts and boost your chats. Coins have no cash value.', style: t.bodyMedium),
        ] else ...[
          Text(plus ? "You're on Plus" : 'More chats, no ads', style: t.headlineMedium),
          const SizedBox(height: 16),
          for (final (icon, text) in perks)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [Text(icon, style: const TextStyle(fontSize: 22)), const SizedBox(width: 12), Text(text, style: t.bodyLarge)]),
            ),
        ],
        const SizedBox(height: 24),
        if (app.purchaseMessage != null) ...[
          Panel(child: Text(app.purchaseMessage!, key: const Key('purchase_message'))),
          const SizedBox(height: 16),
        ],
        if (!plus || widget.coins)
          FutureBuilder(
            future: _load,
            builder: (context, snap) {
              if (!snap.hasData) return const Center(child: CircularProgressIndicator());
              final (ok, products) = snap.data!;
              if (!ok || products.isEmpty) {
                return Text('Google Play isn\'t available on this phone right now.', style: t.bodyMedium);
              }
              return Column(children: [
                for (final p in products) ...[
                  Panel(
                    onTap: () => _buy(p.id),
                    child: Row(children: [
                      Expanded(child: Text(_label(p.id), style: t.titleMedium)),
                      Text(p.price, style: t.titleMedium?.copyWith(color: c.primary)),
                    ]),
                  ),
                  const SizedBox(height: 12),
                ],
                if (!widget.coins) Text('Renews until you cancel in Google Play.', style: t.bodyMedium),
              ]);
            },
          ),
      ]),
    );
  }

  static String _label(String id) => switch (id) {
        'plus_monthly' => 'Plus, monthly',
        'plus_yearly' => 'Plus, yearly',
        'coins_60' => '60 coins',
        'coins_150' => '150 coins',
        'coins_400' => '400 coins',
        _ => id,
      };
}
