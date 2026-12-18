import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/models.dart';
import '../state/app_state.dart';
import 'premium_screen.dart';

const regions = ['North', 'South', 'East', 'West', 'Central', 'North-east'];

Future<void> showFiltersSheet(BuildContext context) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _FiltersSheet(),
    );

class _FiltersSheet extends StatefulWidget {
  const _FiltersSheet();
  @override
  State<_FiltersSheet> createState() => _FiltersSheetState();
}

class _FiltersSheetState extends State<_FiltersSheet> {
  late MatchFilters _f;

  @override
  void initState() {
    super.initState();
    _f = context.read<AppState>().matchFilters;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final t = Theme.of(context).textTheme;
    final regionFlag = app.flags['region_age_filters'];
    final locked = regionFlag.showLocked;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Filters', style: t.titleLarge),
          const SizedBox(height: 8),
          if (app.flags.usable('interest_matching'))
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Only people with a shared interest'),
              subtitle: const Text('Waits a little longer'),
              value: _f.sharedInterestOnly,
              onChanged: (v) => setState(() => _f = _f.copyWith(sharedInterestOnly: v)),
            ),
          if (regionFlag.on) ...[
            const SizedBox(height: 8),
            Row(children: [
              Text('Region', style: t.titleMedium),
              if (locked) ...[const SizedBox(width: 8), const Icon(Icons.lock, size: 16)],
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ChoiceChip(
                label: const Text('Anywhere'),
                selected: _f.region == null,
                onSelected: locked ? null : (_) => setState(() => _f = _f.copyWith(clearRegion: true)),
              ),
              for (final r in regions)
                ChoiceChip(
                  label: Text(r),
                  selected: _f.region == r,
                  onSelected: locked ? null : (_) => setState(() => _f = _f.copyWith(region: r)),
                ),
            ]),
            const SizedBox(height: 16),
            Text('Age', style: t.titleMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final (label, lo, hi) in const [('Any', null, null), ('18-24', 18, 24), ('25-34', 25, 34), ('35+', 35, 99)])
                ChoiceChip(
                  label: Text(label),
                  selected: _f.ageMin == lo && _f.ageMax == hi,
                  onSelected: locked
                      ? null
                      : (_) => setState(() => _f = lo == null ? _f.copyWith(clearAge: true) : _f.copyWith(ageMin: lo, ageMax: hi)),
                ),
            ]),
            if (locked) ...[
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PremiumScreen())),
                child: const Text('Region and age filters come with Plus'),
              ),
            ],
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              app.setFilters(_f);
              Navigator.of(context).pop();
            },
            child: const Text('Apply'),
          ),
        ]),
      ),
    );
  }
}
