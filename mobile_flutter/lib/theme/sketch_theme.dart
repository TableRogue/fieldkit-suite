import 'package:flutter/material.dart';

/// Theme A · 暖米素描本 (Warm Sketchbook Colored-Pencil Palette) for 小华实施.
class SketchColors {
  SketchColors._();

  // Warm sketchbook paper & graphite ink
  static const Color paper = Color(0xFFFAF6EE);
  static const Color surface = Color(0xFFFFFDF8);
  static const Color surfaceSoft = Color(0xFFF3ECE0);
  static const Color ink = Color(0xFF2B2723);
  static const Color muted = Color(0xFF665E54);
  static const Color stroke = Color(0xFF3F3932);
  static const Color softLine = Color(0xFFE3DACB);
  static const Color shadow = Color(0x28A68A64);

  // Four core module colored-pencil hues (matching Warm Sketchbook + company HS cobalt/cyan)
  static const Color photo = Color(0xFF4E8C6F);
  static const Color photoSoft = Color(0xFFE5F2EA);

  static const Color notes = Color(0xFFD97E3A);
  static const Color notesSoft = Color(0xFFFBF0E4);

  static const Color lan = Color(0xFF3B6EA5);
  static const Color lanSoft = Color(0xFFE7F0FA);

  static const Color files = Color(0xFFC45B56);
  static const Color filesSoft = Color(0xFFFAEAE9);

  // Future Vision colored-pencil module hues (v2.0-vision)
  static const Color blueprint = Color(0xFF6B5B95);
  static const Color blueprintSoft = Color(0xFFEFEBF7);

  static const Color inspect = Color(0xFF2F8F83);
  static const Color inspectSoft = Color(0xFFE4F4F1);

  static const Color toolkit = Color(0xFFB8862D);
  static const Color toolkitSoft = Color(0xFFFBF3DF);

  static const Color vision = Color(0xFF9B4D73);
  static const Color visionSoft = Color(0xFFF8EAF1);

  // Brand & status accents
  static const Color brandCyan = Color(0xFF1AA7D4);
  static const Color danger = Color(0xFFC44742);
  static const Color dangerSoft = Color(0xFFFCE8E7);
  static const Color warning = Color(0xFFD98B2B);
  static const Color warningSoft = Color(0xFFFDF3E1);

  // Dark viewfinder accents (camera mode)
  static const Color darkCanvas = Color(0xFF1A1816);
  static const Color darkPanel = Color(0xFF24211E);
}

ThemeData buildSketchThemeData() {
  const colorScheme = ColorScheme.light(
    primary: SketchColors.lan,
    onPrimary: Colors.white,
    secondary: SketchColors.notes,
    onSecondary: Colors.white,
    surface: SketchColors.surface,
    onSurface: SketchColors.ink,
    error: SketchColors.danger,
    onError: Colors.white,
    outline: SketchColors.softLine,
    primaryContainer: SketchColors.lanSoft,
    onPrimaryContainer: SketchColors.ink,
    secondaryContainer: SketchColors.notesSoft,
    onSecondaryContainer: SketchColors.ink,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: SketchColors.paper,
    canvasColor: SketchColors.paper,
    dividerColor: SketchColors.softLine,
    dividerTheme: const DividerThemeData(color: SketchColors.softLine, thickness: 1),
    appBarTheme: const AppBarTheme(
      backgroundColor: SketchColors.paper,
      foregroundColor: SketchColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: SketchColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: SketchColors.stroke, width: 1.5),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: SketchColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: SketchColors.ink,
      contentTextStyle: const TextStyle(color: SketchColors.surface, fontSize: 13),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: SketchColors.ink,
        foregroundColor: SketchColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: SketchColors.ink,
        backgroundColor: SketchColors.surface,
        side: const BorderSide(color: SketchColors.stroke, width: 1.3),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: SketchColors.lan,
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: SketchColors.surface,
      hintStyle: const TextStyle(color: SketchColors.muted, fontSize: 13),
      labelStyle: const TextStyle(color: SketchColors.muted, fontSize: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SketchColors.softLine, width: 1.3),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SketchColors.softLine, width: 1.3),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: SketchColors.lan, width: 1.6),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: SketchColors.surface,
      selectedColor: SketchColors.ink,
      side: const BorderSide(color: SketchColors.softLine, width: 1.2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      labelStyle: const TextStyle(fontSize: 12, color: SketchColors.ink),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return SketchColors.surface;
        return SketchColors.muted;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return SketchColors.lan;
        return SketchColors.surfaceSoft;
      }),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return SketchColors.photo;
        return Colors.transparent;
      }),
      side: const BorderSide(color: SketchColors.stroke, width: 1.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: SketchColors.surface,
      indicatorColor: SketchColors.lanSoft,
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? SketchColors.lan : SketchColors.muted,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? SketchColors.lan : SketchColors.muted,
          size: 22,
        );
      }),
    ),
  );
}
