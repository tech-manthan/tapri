import 'package:material_ui/material_ui.dart';

import '../games/catalog.dart';
import '../games/hub.dart';
import '../theme.dart';

/// The games sheet in a chat: the game being played, or the list to pick from.
Future<void> showGamesSheet(BuildContext context, {required GameHub hub}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (context, scroll) => ListenableBuilder(
          listenable: hub,
          builder: (context, _) {
            final g = hub.current;
            final spec = g == null ? null : gameByKey(g.kind.key);
            return SingleChildScrollView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: g != null && spec != null ? spec.view(g) : GameList(hub: hub),
            );
          },
        ),
      ),
    ).whenComplete(hub.dismiss);

class GameList extends StatelessWidget {
  final GameHub hub;
  const GameList({super.key, required this.hub});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = TapriColors.of(context);
    final games = hub.available();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Play a game', style: t.titleLarge),
      Text('They get an invite and can say no.', style: t.bodyMedium?.copyWith(color: c.text2)),
      const SizedBox(height: 12),
      GridView.count(
        crossAxisCount: 3,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 0.9,
        children: [
          for (final g in games)
            Material(
              color: c.surface,
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                key: Key('start_${g.key}'),
                borderRadius: BorderRadius.circular(16),
                onTap: () => hub.start(g),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(g.emoji, style: const TextStyle(fontSize: 32)),
                    const SizedBox(height: 4),
                    Text(g.name, textAlign: TextAlign.center, style: t.labelLarge, maxLines: 2),
                    if (g.rated) Text('coins', style: t.bodySmall?.copyWith(color: c.saffron)),
                  ]),
                ),
              ),
            ),
        ],
      ),
    ]);
  }
}
