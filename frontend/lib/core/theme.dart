import 'package:flutter/material.dart';

/// Central app theme: plain greys, hairline borders, no shadows. Colour is kept for
/// meaning (something unfinished, a task's status), so whatever is coloured stands out.
class AppTheme {
  const AppTheme._();

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: Colors.grey,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
    ).copyWith(
      surface: dark ? const Color(0xFF141414) : Colors.white,
      surfaceContainerLow: dark ? const Color(0xFF1E1E1E) : const Color(0xFFF6F6F6),
      outlineVariant: dark ? const Color(0xFF333333) : const Color(0xFFE4E4E4),
      secondaryContainer: dark ? const Color(0xFF333333) : const Color(0xFFE8E8E8),
      tertiaryContainer: dark ? const Color(0xFF1F3A28) : const Color(0xFFDFF1E4),
      onTertiaryContainer: dark ? const Color(0xFFE6E6E6) : const Color(0xFF1B1B1B),
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      appBarTheme: const AppBarTheme(scrolledUnderElevation: 0),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(12),
        ),
      ),
    );
  }

  /// The one accent on the overview: work that was started and not finished.
  static Color attention(ColorScheme scheme) => scheme.brightness == Brightness.dark
      ? const Color(0xFFF0B25A)
      : const Color(0xFFA85508);

  /// Consistent per-status colors across board columns, chips, and activity.
  static Color statusColor(String status, ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    switch (status) {
      case 'in-progress':
        return dark ? const Color(0xFF7FB2F0) : const Color(0xFF2563B0);
      case 'in-review':
        return attention(scheme);
      case 'changes-requested':
        return scheme.error;
      case 'in-release':
        return scheme.onSurfaceVariant;
      case 'done':
        return dark ? const Color(0xFF7CC492) : const Color(0xFF2E7D46);
      default:
        return scheme.outline;
    }
  }
}
