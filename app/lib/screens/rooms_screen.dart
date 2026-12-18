import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import '../widgets/common.dart';

/// Group rooms arrive in a later phase behind the group_rooms flag.
class RoomsScreen extends StatelessWidget {
  const RoomsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final t = Theme.of(context).textTheme;
    final on = app.flags['group_rooms'].on || app.flags['voice_rooms'].on;
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('🫖', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 12),
            Text('Rooms', style: t.titleLarge),
            const SizedBox(height: 8),
            Text('Chat with 5 to 10 people about one topic.', style: t.bodyMedium, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Pill(on ? 'Opening soon' : 'Soon'),
          ]),
        ),
      ),
    );
  }
}
