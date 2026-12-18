import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import '../widgets/common.dart';
import 'rules_screen.dart';
import 'sign_up_screen.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 24),
              const TapriLogo(size: 40, wordmark: true),
              const Spacer(),
              const Center(child: TapriLogo(size: 160)),
              const Spacer(),
              Text('Chai pe charcha,\nwith someone new.', style: t.headlineMedium),
              const SizedBox(height: 12),
              Text('Talk to a random person who shares your interests. Chats are never saved.', style: t.bodyLarge?.copyWith(color: c.text2)),
              const SizedBox(height: 24),
              FilledButton(
                key: const Key('get_started'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SignUpScreen())),
                child: const Text('Get started'),
              ),
              const SizedBox(height: 12),
              Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RulesScreen())),
                  child: Text('For adults 18+. Read the rules', style: TextStyle(color: c.text2)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
