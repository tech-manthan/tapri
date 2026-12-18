import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Nickname, avatar, interests and languages. Used at sign-up and from "Me".
class ProfileSetupScreen extends StatefulWidget {
  final bool editing;
  const ProfileSetupScreen({super.key, this.editing = false});
  @override
  State<ProfileSetupScreen> createState() => _ProfileSetupScreenState();
}

class _ProfileSetupScreenState extends State<ProfileSetupScreen> {
  late final TextEditingController _nick;
  late String _avatar;
  late Set<String> _interests;
  late Set<String> _languages;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final me = context.read<AppState>().me;
    _nick = TextEditingController(text: me?.nickname ?? '');
    _avatar = me?.avatar ?? 'chai';
    _interests = {...?me?.interests};
    _languages = me == null || me.languages.isEmpty ? {'Hindi', 'English'} : {...me.languages};
  }

  @override
  void dispose() {
    _nick.dispose();
    super.dispose();
  }

  void _toggle(Set<String> set, String v, {int? max}) => setState(() {
        if (!set.remove(v) && (max == null || set.length < max)) set.add(v);
      });

  Future<void> _save() async {
    final nick = _nick.text.trim();
    if (nick.length < 2) return setState(() => _error = 'Pick a nickname of at least 2 letters.');
    if (_interests.length < 3) return setState(() => _error = 'Pick at least 3 interests.');
    if (_languages.isEmpty) return setState(() => _error = 'Pick at least one language.');
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    try {
      await context.read<AppState>().saveProfile(
            nickname: nick,
            avatar: _avatar,
            interests: _interests.toList(),
            languages: _languages.toList(),
          );
      if (widget.editing) nav.pop();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.editing ? 'Edit profile' : '')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (!widget.editing) ...[
              Text('Make it yours', style: t.headlineMedium),
              const SizedBox(height: 8),
              Text('Strangers see only your nickname, avatar and interests.', style: t.bodyMedium),
              const SizedBox(height: 24),
            ],
            Text('Nickname', style: t.titleMedium),
            const SizedBox(height: 8),
            TextField(
              key: const Key('nickname'),
              controller: _nick,
              maxLength: 20,
              decoration: const InputDecoration(hintText: 'Not your real name', counterText: ''),
            ),
            const SizedBox(height: 16),
            Text('Avatar', style: t.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final a in avatars.keys)
                  GestureDetector(
                    onTap: () => setState(() => _avatar = a),
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: _avatar == a ? c.primary : Colors.transparent, width: 3),
                      ),
                      child: AvatarBubble(avatar: a, size: 48),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            Row(children: [
              Text('Interests', style: t.titleMedium),
              const Spacer(),
              Text('${_interests.length} of 10', style: t.bodyMedium),
            ]),
            const SizedBox(height: 4),
            Text('Pick at least 3. We match you with people who share them.', style: t.bodyMedium),
            const SizedBox(height: 8),
            ChipPicker(options: interestChoices, selected: _interests, onTap: (v) => _toggle(_interests, v, max: 10)),
            const SizedBox(height: 24),
            Text('Languages you chat in', style: t.titleMedium),
            const SizedBox(height: 8),
            ChipPicker(options: languageChoices, selected: _languages, onTap: (v) => _toggle(_languages, v, max: 5)),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(_error!, key: const Key('error'), style: TextStyle(color: c.danger)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              key: const Key('save_profile'),
              onPressed: _busy ? null : _save,
              child: Text(widget.editing ? 'Save' : 'Done, take me in'),
            ),
          ],
        ),
      ),
    );
  }
}
