import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../theme.dart';

/// The Chai from above mark, with or without the wordmark.
class TapriLogo extends StatelessWidget {
  final double size;
  final bool wordmark;
  const TapriLogo({super.key, this.size = 64, this.wordmark = false});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final asset = wordmark
        ? (dark ? 'assets/brand/logo-dark.svg' : 'assets/brand/logo-light.svg')
        : (dark ? 'assets/brand/symbol-dark.svg' : 'assets/brand/symbol.svg');
    return SvgPicture.asset(asset, height: size, semanticsLabel: 'Tapri');
  }
}

class AvatarBubble extends StatelessWidget {
  final String? avatar;
  final double size;
  const AvatarBubble({super.key, this.avatar, this.size = 48});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.surface, shape: BoxShape.circle),
      child: Text(avatars[avatar] ?? '☕', style: TextStyle(fontSize: size * 0.5)),
    );
  }
}

/// A wrap of selectable chips.
class ChipPicker extends StatelessWidget {
  final List<String> options;
  final Set<String> selected;
  final ValueChanged<String> onTap;
  const ChipPicker({super.key, required this.options, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final o in options)
            FilterChip(
              label: Text(o),
              selected: selected.contains(o),
              onSelected: (_) => onTap(o),
            ),
        ],
      );
}

/// A rounded panel in the surface colour.
class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = TapriColors.of(context);
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// A small coloured pill, e.g. "Soon" or "Plus".
class Pill extends StatelessWidget {
  final String text;
  final Color? color;
  const Pill(this.text, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final c = color ?? TapriColors.of(context).saffron;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(999)),
      child: Text(text, style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

void showSnack(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
}

/// The app's filled and outlined buttons are full width by default. Use this
/// for one that sits in a row or a card next to other things.
const compactButton = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(64, 44)),
  padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16)),
);
