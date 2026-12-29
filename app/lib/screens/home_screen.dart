import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/flags.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../services/billing.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'filters_sheet.dart';
import 'matching_screen.dart';
import 'reconnect_screen.dart';
import 'premium_screen.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final me = app.me;
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    final flags = app.flags;

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: () async {
          try {
            await app.refresh();
          } on ApiException catch (e) {
            if (context.mounted) showSnack(context, e.message);
          }
        },
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(children: [
              AvatarBubble(avatar: me?.avatar, size: 44),
              const SizedBox(width: 12),
              Expanded(child: Text('Hi ${me?.nickname ?? ''}', style: t.titleLarge, overflow: TextOverflow.ellipsis)),
              if (flags['gifts_coins'].on)
                GestureDetector(
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PremiumScreen(coins: true))),
                  child: Pill('🪙 ${me?.coins ?? 0}'),
                ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: c.online, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text('${app.online} online now', key: const Key('online'), style: t.bodyMedium),
            ]),
            const SizedBox(height: 20),
            for (final e in app.events.where((e) => e.live))
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Panel(
                  key: Key('event_${e.id}'),
                  onTap: () => app.setEvent(app.event?.id == e.id ? null : e),
                  child: Row(children: [
                    Text(e.emoji, style: const TextStyle(fontSize: 28)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(e.title, style: t.titleMedium),
                        if (e.blurb.isNotEmpty) Text(e.blurb, style: t.bodySmall),
                      ]),
                    ),
                    Pill(app.event?.id == e.id ? 'Joined' : 'Join'),
                  ]),
                ),
              ),
            if (flags.usable('moods')) ...[
              Text("What's your mood?", style: t.titleMedium),
              const SizedBox(height: 8),
              ChipPicker(
                options: moodChoices,
                selected: {?app.mood},
                onTap: (m) => app.setMood(app.mood == m ? null : m),
              ),
              const SizedBox(height: 20),
            ],
            _StartCard(
              key: const Key('start_text'),
              icon: Icons.chat_bubble,
              title: 'Start a text chat',
              subtitle: 'Matched on your interests',
              primary: true,
              onTap: () => _start(context, 'text'),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: _StartCard(
                  key: const Key('start_voice'),
                  icon: Icons.mic,
                  title: 'Voice',
                  subtitle: _sub(flags['voice_chat'], 'Talk out loud'),
                  onTap: flags.usable('voice_chat') ? () => _start(context, 'voice') : null,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _StartCard(
                  key: const Key('start_video'),
                  icon: Icons.videocam,
                  title: 'Video',
                  subtitle: _sub(flags['video_chat'], 'Face to face'),
                  onTap: flags.usable('video_chat') ? () => _start(context, 'video') : null,
                ),
              ),
            ]),
            const SizedBox(height: 12),
            if (flags.usable('interest_matching') || flags.usable('region_age_filters'))
              OutlinedButton.icon(
                onPressed: () => showFiltersSheet(context),
                icon: const Icon(Icons.tune),
                label: Text(app.matchFilters.isEmpty ? 'Filters' : 'Filters on'),
              ),
            const SizedBox(height: 20),
            if (app.skipsLeft != null)
              Text('${app.skipsLeft} of ${app.freeSkipsPerDay} skips left today', key: const Key('skips'), style: t.bodyMedium),
            if (flags.usable('rewarded_ads') && !(me?.plus ?? false)) ...[
              const SizedBox(height: 12),
              Panel(
                onTap: () => _watchAd(context),
                child: Row(children: [
                  const Text('🎬', style: TextStyle(fontSize: 24)),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Watch an ad, get ${flags['rewarded_ads'].cfg<int>('skips_per_ad', 5)} skips', style: t.titleMedium)),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ],
            if (flags.usable('boost')) ...[
              const SizedBox(height: 12),
              Panel(
                key: const Key('boost'),
                onTap: () => _boost(context),
                child: Row(children: [
                  const Text('🚀', style: TextStyle(fontSize: 24)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                        'Boost: get matched first for ${flags['boost'].cfg<int>('minutes', 30)} minutes (🪙 ${flags['boost'].cfg<int>('cost_coins', 50)})',
                        style: t.titleMedium),
                  ),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ],
            if (flags.usable('reconnect')) ...[
              const SizedBox(height: 12),
              Panel(
                key: const Key('reconnect'),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReconnectScreen())),
                child: Row(children: [
                  const Text('🔁', style: TextStyle(fontSize: 24)),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Reconnect with a recent chat', style: t.titleMedium)),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ],
            if (flags.usable('daily_streaks')) ...[
              const SizedBox(height: 12),
              Panel(
                onTap: () => _claimStreak(context),
                child: Row(children: [
                  const Text('🔥', style: TextStyle(fontSize: 24)),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Claim today\'s streak reward', style: t.titleMedium)),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ],
            if (flags['plus_subscription'].on && !(me?.plus ?? false)) ...[
              const SizedBox(height: 12),
              Panel(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PremiumScreen())),
                child: Row(children: [
                  const Text('✨', style: TextStyle(fontSize: 24)),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Go Plus: no ads, unlimited skips', style: t.titleMedium)),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _start(BuildContext context, String mode) {
    final app = context.read<AppState>();
    if (app.skipsLeft == 0) {
      showSnack(context, "You've used today's skips. They come back tomorrow.");
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => MatchingScreen(mode: mode)));
  }

  Future<void> _watchAd(BuildContext context) async {
    final app = context.read<AppState>();
    final id = app.me?.id;
    final watched = await app.ads.showRewarded(userTag: id == null ? null : accountTagFor(id));
    if (!watched) {
      if (context.mounted) showSnack(context, 'No ad to show right now. Try again in a bit.');
      return;
    }
    try {
      app.setSkipsLeft(await app.api.claimRewardedSkips());
      if (context.mounted) showSnack(context, 'Skips added.');
    } on ApiException catch (e) {
      if (context.mounted) showSnack(context, e.message);
    }
  }

  Future<void> _boost(BuildContext context) async {
    final app = context.read<AppState>();
    try {
      final r = await app.api.buyBoost();
      app.setCoins((r['coins'] as num).toInt());
      if (context.mounted) showSnack(context, "Boosted. You'll be matched first for a while.");
    } on ApiException catch (e) {
      if (context.mounted) showSnack(context, e.message);
    }
  }

  Future<void> _claimStreak(BuildContext context) async {
    final app = context.read<AppState>();
    try {
      await app.api.claimStreak();
      await app.refresh();
      if (context.mounted) showSnack(context, 'Streak reward added.');
    } on ApiException catch (e) {
      if (context.mounted) showSnack(context, e.message);
    }
  }

  /// What a voice or video card says: Soon while the flag is off, why it is
  /// locked when it is on but not for this person yet.
  static String _sub(FlagView f, String open) {
    if (!f.on) return 'Soon';
    if (f.usable) return open;
    return f.lockedReason ?? 'Locked';
  }
}

class _StartCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool primary;
  final VoidCallback? onTap;
  const _StartCard({super.key, required this.icon, required this.title, required this.subtitle, this.primary = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final fg = primary ? Colors.white : (onTap == null ? c.text2 : c.ink);
    return Material(
      color: primary ? c.primary : c.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(primary ? 20 : 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: fg, size: primary ? 32 : 24),
            const SizedBox(height: 12),
            Text(title, style: TextStyle(color: fg, fontSize: primary ? 20 : 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(subtitle, style: TextStyle(color: fg.withValues(alpha: 0.8))),
          ]),
        ),
      ),
    );
  }
}
