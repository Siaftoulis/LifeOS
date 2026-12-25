import 'package:flutter/material.dart';

/// Shared LifeOS design tokens grounded in Material 3, WCAG 2.2 AA, and
/// ergonomic mobile/desktop guidelines (8dp spacing grid, 44px+ hit targets,
/// readable typography floor, and reduced-motion awareness).
abstract final class LifeTokens {
  // Spacing scale (4/8dp rhythm)
  static const double s2 = 2;
  static const double s4 = 4;
  static const double s6 = 6;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s20 = 20;
  static const double s24 = 24;
  static const double s32 = 32;

  // Shape radii
  static const double r8 = 8;
  static const double r12 = 12;
  static const double r16 = 16;
  static const double r20 = 20;
  static const double r28 = 28;
  static const double rPill = 999;

  // Touch target ergonomics (WCAG / HIG / ui-ux-pro-max floor)
  static const double minTouchTarget = 44;
  static const double m3TouchTarget = 48;

  // Responsive layout breakpoints
  static const double compactMaxWidth = 600;
  static const double mediumMaxWidth = 1024;

  // Motion tokens
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration gentle = Duration(milliseconds: 320);
  static const Curve easeOut = Curves.easeOutCubic;

  /// Returns [Duration.zero] when the user has enabled reduced motion in OS settings.
  static Duration motionDuration(BuildContext context, [Duration base = fast]) {
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return reduced ? Duration.zero : base;
  }

  /// Exact WCAG 2.2 contrast ratio between two opaque colors (1.0 to 21.0).
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final lighter = la > lb ? la : lb;
    final darker = la > lb ? lb : la;
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// Picks pure black or pure white foreground guaranteed to maximize WCAG
  /// contrast ratio against [background] (exact crossover at luminance ~0.179).
  static Color contrastOn(Color background) {
    const black = Color(0xFF000000);
    const white = Color(0xFFFFFFFF);
    return contrastRatio(black, background) >= contrastRatio(white, background)
        ? black
        : white;
  }
}
