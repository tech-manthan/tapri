import 'package:material_ui/material_ui.dart';

/// Colours from the Tapri design canvas.
class TapriColors {
  final Color primary, primaryDark, saffron, online, danger, ground, surface, text2, ink, border;
  const TapriColors({
    required this.primary,
    required this.primaryDark,
    required this.saffron,
    required this.online,
    required this.danger,
    required this.ground,
    required this.surface,
    required this.text2,
    required this.ink,
    required this.border,
  });

  static const light = TapriColors(
    primary: Color(0xFF5B3DF5),
    primaryDark: Color(0xFF3F24C9),
    saffron: Color(0xFFFF8A2A),
    online: Color(0xFF0E8A5A),
    danger: Color(0xFFD2353B),
    ground: Color(0xFFFFFFFF),
    surface: Color(0xFFF4F1FF),
    text2: Color(0xFF5A5568),
    ink: Color(0xFF16131F),
    border: Color(0xFFE4E0EE),
  );

  static const dark = TapriColors(
    primary: Color(0xFF8C76FF),
    primaryDark: Color(0xFF6E55F0),
    saffron: Color(0xFFFF9D4D),
    online: Color(0xFF3DD598),
    danger: Color(0xFFFF6B70),
    ground: Color(0xFF0F0D16),
    surface: Color(0xFF1C1928),
    text2: Color(0xFFABA6BD),
    ink: Color(0xFFF3F1FA),
    border: Color(0xFF2C2840),
  );

  static TapriColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}

const _font = 'Plus Jakarta Sans';

ThemeData buildTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? TapriColors.dark : TapriColors.light;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.primary,
    onPrimary: Colors.white,
    secondary: c.saffron,
    onSecondary: Colors.white,
    error: c.danger,
    onError: Colors.white,
    surface: c.ground,
    onSurface: c.ink,
    surfaceContainerHighest: c.surface,
    outline: c.border,
  );
  final radius = BorderRadius.circular(16);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: c.ground,
    fontFamily: _font,
    appBarTheme: AppBarTheme(backgroundColor: c.ground, foregroundColor: c.ink, elevation: 0, centerTitle: false),
    textTheme: TextTheme(
      headlineMedium: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: c.ink, height: 1.2),
      titleLarge: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c.ink),
      titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.ink),
      bodyLarge: TextStyle(fontSize: 16, color: c.ink, height: 1.4),
      bodyMedium: TextStyle(fontSize: 14, color: c.text2, height: 1.4),
      labelLarge: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(56),
        shape: RoundedRectangleBorder(borderRadius: radius),
        textStyle: const TextStyle(fontFamily: _font, fontSize: 16, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(56),
        shape: RoundedRectangleBorder(borderRadius: radius),
        side: BorderSide(color: c.border),
        foregroundColor: c.ink,
        textStyle: const TextStyle(fontFamily: _font, fontSize: 16, fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surface,
      border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide(color: c.border),
      backgroundColor: c.ground,
      selectedColor: c.primary,
      labelStyle: TextStyle(fontFamily: _font, color: c.ink, fontWeight: FontWeight.w600),
      secondaryLabelStyle: const TextStyle(fontFamily: _font, color: Colors.white, fontWeight: FontWeight.w600),
      checkmarkColor: Colors.white,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.ground,
      indicatorColor: c.surface,
      labelTextStyle: WidgetStatePropertyAll(TextStyle(fontFamily: _font, fontSize: 12, fontWeight: FontWeight.w600, color: c.ink)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.ground,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
  );
}
