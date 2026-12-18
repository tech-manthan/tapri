import 'package:material_ui/material_ui.dart';

import '../config.dart';

class RulesScreen extends StatelessWidget {
  const RulesScreen({super.key});

  static const rules = [
    ('18+ only', 'Tapri is for adults. Anyone under 18 is removed for good.'),
    ('Be kind', 'No harassment, hate, threats or bullying.'),
    ('Keep it clean', 'No nudity or sexual messages to people who did not ask.'),
    ('Stay private', "Don't share phone numbers, addresses or social handles. Don't ask others for theirs."),
    ('No selling or scams', 'No ads, spam, money requests or links.'),
    ('Report, don\'t fight', 'If someone breaks the rules, report them. The last 20 messages go with your report, only for review.'),
  ];

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Community rules')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          for (final (title, body) in rules) ...[
            Text(title, style: t.titleMedium),
            const SizedBox(height: 4),
            Text(body, style: t.bodyMedium),
            const SizedBox(height: 16),
          ],
          const Divider(),
          const SizedBox(height: 8),
          Text('Full rules, privacy and terms are at ${AppConfig.page('/rules')}', style: t.bodyMedium),
        ],
      ),
    );
  }
}
