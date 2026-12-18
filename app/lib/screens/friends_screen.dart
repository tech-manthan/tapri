import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../state/app_state.dart';
import '../widgets/common.dart';

class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key});
  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen> {
  Future<List<Map<String, dynamic>>>? _load;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final t = Theme.of(context).textTheme;
    if (!app.flags.usable('add_friend')) {
      return _Empty(
        icon: '💜',
        title: 'Friends are coming soon',
        body: app.flags['add_friend'].showLocked
            ? 'Keep chatting kindly to unlock friends.'
            : "When you both tap the heart in a chat, you'll find each other here.",
      );
    }
    _load ??= app.api.friends();
    return SafeArea(
      child: FutureBuilder(
        future: _load,
        builder: (context, snap) {
          if (snap.hasError) {
            final e = snap.error;
            return _Empty(icon: '⚠️', title: "Couldn't load friends", body: e is ApiException ? e.message : 'Try again.');
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final list = snap.data!;
          if (list.isEmpty) {
            return const _Empty(icon: '💜', title: 'No friends yet', body: 'Tap the heart in a chat. If they tap it too, you become friends.');
          }
          return RefreshIndicator(
            onRefresh: () async => setState(() => _load = app.api.friends()),
            child: ListView(padding: const EdgeInsets.all(20), children: [
              Text('Friends', style: t.headlineMedium),
              const SizedBox(height: 12),
              for (final f in list)
                ListTile(
                  leading: AvatarBubble(avatar: f['avatar'] as String?),
                  title: Text((f['nickname'] as String?) ?? 'Friend'),
                  subtitle: Text(f['waiting'] == true ? 'Online now' : 'Offline'),
                ),
            ]),
          );
        },
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final String icon, title, body;
  const _Empty({required this.icon, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(icon, style: const TextStyle(fontSize: 48)),
            const SizedBox(height: 12),
            Text(title, style: t.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(body, style: t.bodyMedium, textAlign: TextAlign.center),
          ]),
        ),
      ),
    );
  }
}
