import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../core/api.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'premium_screen.dart';
import 'store_screen.dart';
import 'verify_screen.dart';
import 'profile_setup_screen.dart';
import 'rules_screen.dart';

class MeScreen extends StatelessWidget {
  const MeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final me = app.me;
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    return SafeArea(
      child: ListView(padding: const EdgeInsets.all(20), children: [
        Row(children: [
          AvatarBubble(avatar: me?.avatar, size: 64),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(me?.nickname ?? '', style: t.titleLarge),
              if (me?.plus ?? false) const Pill('Plus'),
              if ((me?.verified ?? false) && app.flags['verified_badge'].on) const Pill('Verified ✓'),
              if (app.flags['karma_score'].on) Text('Karma ${me?.karma ?? 0}', style: t.bodyMedium),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: [for (final i in me?.interests ?? const <String>[]) Chip(label: Text(i))]),
        const SizedBox(height: 16),
        ListTile(
          leading: const Icon(Icons.edit_outlined),
          title: const Text('Edit profile'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProfileSetupScreen(editing: true))),
        ),
        if (app.flags.usable('themes_skins') || app.flags.usable('voice_filters'))
          ListTile(
            key: const Key('open_store'),
            leading: const Icon(Icons.palette_outlined),
            title: const Text('Themes and voice filters'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StoreScreen())),
          ),
        if (app.flags.usable('verified_badge') && !(me?.verified ?? false))
          ListTile(
            key: const Key('open_verify'),
            leading: const Icon(Icons.verified_outlined),
            title: const Text('Get verified'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VerifyScreen())),
          ),
        if ((me?.creatorEarnings ?? 0) > 0)
          ListTile(
            leading: const Icon(Icons.savings_outlined),
            title: Text('Tips earned: 🪙 ${me!.creatorEarnings}'),
            subtitle: const Text('Cash-outs open once payouts are set up.'),
          ),
        if (app.flags['plus_subscription'].on)
          ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: Text(me?.plus ?? false ? 'Your Plus membership' : 'Go Plus'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PremiumScreen())),
          ),
        ListTile(
          leading: const Icon(Icons.rule),
          title: const Text('Community rules'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RulesScreen())),
        ),
        ListTile(
          leading: const Icon(Icons.support_agent),
          title: const Text('Complaints and grievances'),
          subtitle: Text(AppConfig.page('/grievance')),
        ),
        ListTile(
          leading: const Icon(Icons.privacy_tip_outlined),
          title: const Text('Privacy'),
          subtitle: Text(AppConfig.page('/privacy')),
        ),
        const Divider(),
        ListTile(
          key: const Key('logout'),
          leading: const Icon(Icons.logout),
          title: const Text('Log out'),
          onTap: () => app.logout(),
        ),
        ListTile(
          key: const Key('delete_account'),
          leading: Icon(Icons.delete_outline, color: c.danger),
          title: Text('Delete my account', style: TextStyle(color: c.danger)),
          onTap: () => _confirmDelete(context),
        ),
      ]),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final app = context.read<AppState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete your account?'),
        content: const Text('Your profile, friends and coins are removed for good. This can\'t be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          TextButton(key: const Key('confirm_delete'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await app.deleteAccount();
    } on ApiException catch (e) {
      if (context.mounted) showSnack(context, e.message);
    }
  }
}
