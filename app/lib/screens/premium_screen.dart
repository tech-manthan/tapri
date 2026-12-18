import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// What Plus includes. Buying goes through Google Play Billing, which is
/// wired in a later phase; until then the button says so.
class PremiumScreen extends StatelessWidget {
  const PremiumScreen({super.key});

  static const perks = [
    ('🚫', 'No ads'),
    ('⏭️', 'Unlimited skips'),
    ('📍', 'Region and age filters'),
    ('⚡', 'Matched faster'),
    ('🎨', 'Chat themes'),
  ];

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final plus = app.me?.plus ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Tapri Plus')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Text(plus ? "You're on Plus" : 'More chats, no ads', style: t.headlineMedium),
        const SizedBox(height: 16),
        for (final (icon, text) in perks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [Text(icon, style: const TextStyle(fontSize: 22)), const SizedBox(width: 12), Text(text, style: t.bodyLarge)]),
          ),
        const SizedBox(height: 24),
        if (!plus) ...[
          Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('₹99 a month', style: t.titleLarge?.copyWith(color: c.primary)),
            Text('Cancel any time in Google Play.', style: t.bodyMedium),
          ])),
          const SizedBox(height: 16),
          const FilledButton(onPressed: null, child: Text('Coming soon on Google Play')),
        ],
      ]),
    );
  }
}
