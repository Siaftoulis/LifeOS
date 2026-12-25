import 'package:flutter/material.dart';
import 'life_tokens.dart';

/// Represents a cohesive visual skin/theme across the LifeOS ecosystem.
class AppSkin {
  final String id;
  final String name;
  final String description;
  final Brightness brightness;
  final List<String> tags;

  // Background hierarchy
  final Color bg0; // Canvas / base scaffold
  final Color bg1; // Card / modal / sidebar
  final Color bg2; // Elevated surface / input border / divider

  // Typography / Foregrounds
  final Color fg; // Primary text & active icons
  final Color textMuted; // Secondary / muted labels

  // Accent & Brand Colors
  final Color accent; // Signature highlight
  final Color accentSecondary; // Companion highlight

  // Semantic & Syntax Palette
  final Color green;
  final Color red;
  final Color yellow;
  final Color blue;
  final Color purple;
  final Color aqua;
  final Color orange;
  final Color cyan;
  final Color grey;

  const AppSkin({
    required this.id,
    required this.name,
    required this.description,
    required this.brightness,
    required this.tags,
    required this.bg0,
    required this.bg1,
    required this.bg2,
    required this.fg,
    required this.textMuted,
    required this.accent,
    required this.accentSecondary,
    required this.green,
    required this.red,
    required this.yellow,
    required this.blue,
    required this.purple,
    required this.aqua,
    required this.orange,
    required this.cyan,
    required this.grey,
  });

  bool get isDark => brightness == Brightness.dark;
  bool get isOled => id == 'oled';
  Color get accentContrast => LifeTokens.contrastOn(accent);

  /// Generates a cohesive Material 3 [ThemeData] backed by exact WCAG contrast pairs.
  ThemeData toThemeData() {
    final base = isDark
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true);
    final onPrimary = LifeTokens.contrastOn(accent);
    final onSecondary = LifeTokens.contrastOn(accentSecondary);
    final onError = LifeTokens.contrastOn(red);

    final textTheme = base.textTheme.copyWith(
      headlineSmall: TextStyle(color: fg, fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.4),
      titleLarge: TextStyle(color: fg, fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleMedium: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.1),
      titleSmall: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w600),
      bodyLarge: TextStyle(color: fg, fontSize: 15, height: 1.38),
      bodyMedium: TextStyle(color: fg, fontSize: 13.5, height: 1.35),
      bodySmall: TextStyle(color: textMuted, fontSize: 12, height: 1.3),
      labelLarge: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600),
      labelMedium: TextStyle(color: textMuted, fontSize: 11.5, fontWeight: FontWeight.w600),
      labelSmall: TextStyle(color: textMuted, fontSize: 11, fontWeight: FontWeight.w500),
    );

    return base.copyWith(
      scaffoldBackgroundColor: bg0,
      canvasColor: bg0,
      cardColor: bg1,
      dividerColor: bg2,
      textTheme: textTheme,
      colorScheme: ColorScheme(
        brightness: brightness,
        primary: accent,
        onPrimary: onPrimary,
        secondary: accentSecondary,
        onSecondary: onSecondary,
        error: red,
        onError: onError,
        surface: bg1,
        onSurface: fg,
        onSurfaceVariant: textMuted,
        outline: bg2,
        outlineVariant: fg.withValues(alpha: 0.08),
        surfaceContainerLowest: bg0,
        surfaceContainerLow: bg0,
        surfaceContainer: bg1,
        surfaceContainerHigh: Color.lerp(bg1, bg2, 0.5)!,
        surfaceContainerHighest: bg2,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bg0,
        foregroundColor: fg,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        iconTheme: IconThemeData(color: fg),
        titleTextStyle: TextStyle(
          color: fg,
          fontSize: 17,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.25,
        ),
      ),
      cardTheme: CardThemeData(
        color: bg1,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r16),
          side: BorderSide(color: fg.withValues(alpha: 0.08)),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: bg1,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(LifeTokens.r28)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: bg1,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r16),
          side: BorderSide(color: fg.withValues(alpha: 0.10)),
        ),
        textStyle: TextStyle(color: fg, fontSize: 13.5),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: bg1,
        contentTextStyle: TextStyle(color: fg, fontSize: 13),
        actionTextColor: accent,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r12),
          side: BorderSide(color: bg2),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: fg.withValues(alpha: 0.08),
        thickness: 0.8,
        space: 1,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: fg,
        textColor: fg,
        subtitleTextStyle: TextStyle(color: textMuted, fontSize: 12),
        minVerticalPadding: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r12),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: onPrimary,
          minimumSize: const Size(0, LifeTokens.minTouchTarget),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LifeTokens.r12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          minimumSize: const Size(0, LifeTokens.minTouchTarget),
          side: BorderSide(color: fg.withValues(alpha: 0.18)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LifeTokens.r12),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accent,
          minimumSize: const Size(0, LifeTokens.minTouchTarget),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(LifeTokens.r12),
          ),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: bg1,
        selectedColor: accent.withValues(alpha: 0.20),
        labelStyle: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w500),
        secondaryLabelStyle: TextStyle(color: onPrimary, fontSize: 12, fontWeight: FontWeight.w700),
        side: BorderSide(color: fg.withValues(alpha: 0.12)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r16),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: bg0,
        elevation: 0,
        indicatorColor: accent.withValues(alpha: 0.16),
        iconTheme: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected)
                ? IconThemeData(color: accent, size: 24)
                : IconThemeData(color: textMuted, size: 22)),
        labelTextStyle: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected)
                ? TextStyle(color: accent, fontSize: 11.5, fontWeight: FontWeight.w600)
                : TextStyle(color: textMuted, fontSize: 11.5)),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: fg,
        unselectedLabelColor: textMuted,
        indicatorColor: accent,
        dividerColor: Colors.transparent,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: bg2,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: bg1,
        surfaceTintColor: Colors.transparent,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r20),
          side: BorderSide(color: bg2),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: bg1,
        hintStyle: TextStyle(color: textMuted),
        labelStyle: TextStyle(color: textMuted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r12),
          borderSide: BorderSide(color: bg2),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r12),
          borderSide: BorderSide(color: bg2),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(LifeTokens.r12),
          borderSide: BorderSide(color: accent, width: 1.8),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? accent : textMuted),
        trackColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected)
                ? accent.withValues(alpha: 0.30)
                : bg2),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: fg.withValues(alpha: 0.14),
        thumbColor: accent,
      ),
      extensions: [
        AppSkinExtension(this),
      ],
    );
  }
}

/// Allows Theme.of(context).extension<AppSkinExtension>()
class AppSkinExtension extends ThemeExtension<AppSkinExtension> {
  final AppSkin skin;

  const AppSkinExtension(this.skin);

  @override
  ThemeExtension<AppSkinExtension> copyWith({AppSkin? skin}) {
    return AppSkinExtension(skin ?? this.skin);
  }

  @override
  ThemeExtension<AppSkinExtension> lerp(ThemeExtension<AppSkinExtension>? other, double t) {
    if (other is! AppSkinExtension) return this;
    // Skins switch discretely rather than blending color matrices
    return t < 0.5 ? this : other;
  }
}
