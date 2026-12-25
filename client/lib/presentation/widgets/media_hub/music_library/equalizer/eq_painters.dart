import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';

/// Shared spectrum tint derived from the active [AppSkin] so every EQ band
/// fader and the response curve harmonize seamlessly with dark, OLED, and light
/// themes.
Color eqBandColorAt(double t, AppSkin skin) {
  final clamped = t.clamp(0.0, 1.0);
  final low = skin.aqua;
  final mid = skin.accent;
  final high = Color.lerp(skin.accent, skin.yellow, skin.isDark ? 0.65 : 0.35)!;
  if (clamped < 0.5) {
    return Color.lerp(low, mid, clamped * 2.0)!;
  }
  return Color.lerp(mid, high, (clamped - 0.5) * 2.0)!;
}

class EqCurvePainter extends CustomPainter {
  final List<double> bands;
  final bool enabled;
  final Color? curveColor;
  final Color? glowColor;
  final double? viewportStart;
  final double? viewportEnd;
  final bool showGrid;
  final bool showFill;
  final bool showNodes;
  final bool useSpectrumGradient;
  final int? activeBandIndex;
  final Color? gridColor;
  final Color? labelColor;

  EqCurvePainter({
    required this.bands,
    required this.enabled,
    this.curveColor,
    this.glowColor,
    this.viewportStart,
    this.viewportEnd,
    this.showGrid = false,
    this.showFill = true,
    this.showNodes = false,
    this.useSpectrumGradient = false,
    this.activeBandIndex,
    this.gridColor,
    this.labelColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (bands.isEmpty || size.width <= 0 || size.height <= 0) return;

    final skin = AppSkinManager.currentSkin;
    const maxGain = 12.0;
    final padX = showGrid ? 10.0 : 4.0;
    final padY = showGrid ? 12.0 : 6.0;
    final usableW = math.max(1.0, size.width - padX * 2);
    final usableH = math.max(1.0, size.height - padY * 2);
    final centerY = padY + usableH / 2;

    // Optional viewport highlight synced to the horizontal fader scroll strip
    if (viewportStart != null && viewportEnd != null) {
      final vStart = viewportStart!.clamp(0.0, 1.0);
      final vEnd = viewportEnd!.clamp(vStart, 1.0);
      if (vEnd - vStart < 0.995) {
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            size.width * vStart,
            0,
            size.width * (vEnd - vStart),
            size.height,
          ),
          const Radius.circular(12),
        );
        canvas.drawRRect(
          rect,
          Paint()
            ..color = skin.fg.withValues(alpha: skin.isDark ? 0.06 : 0.05),
        );
        canvas.drawRRect(
          rect,
          Paint()
            ..color = skin.fg.withValues(alpha: skin.isDark ? 0.09 : 0.08)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }
    }

    // Subtle reference gridlines (+12 / +6 / 0 / -6 / -12 dB)
    final baseGrid = gridColor ?? skin.fg.withValues(alpha: skin.isDark ? 0.09 : 0.10);
    if (showGrid) {
      final minorPaint = Paint()
        ..color = baseGrid.withValues(alpha: baseGrid.a * 0.65)
        ..strokeWidth = 0.8;
      for (final ratio in const [-0.5, 0.5]) {
        final y = centerY - (ratio * (usableH / 2));
        canvas.drawLine(Offset(padX, y), Offset(size.width - padX, y), minorPaint);
      }
      final zeroPaint = Paint()
        ..color = baseGrid.withValues(alpha: math.min(1.0, baseGrid.a * 1.45))
        ..strokeWidth = 1.0;
      canvas.drawLine(
        Offset(padX, centerY),
        Offset(size.width - padX, centerY),
        zeroPaint,
      );

      final textColor = labelColor ?? skin.textMuted.withValues(alpha: 0.6);
      final markerStyle = TextStyle(
        color: textColor,
        fontSize: 8.0,
        fontWeight: FontWeight.w600,
        fontFamily: 'monospace',
      );
      for (final entry in const [(0.0, '+12'), (0.5, '0'), (1.0, '-12')]) {
        final tp = TextPainter(
          text: TextSpan(text: entry.$2, style: markerStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        final y = padY + usableH * entry.$1 - tp.height / 2;
        tp.paint(canvas, Offset(4, y.clamp(2.0, size.height - tp.height - 2.0)));
      }
    } else {
      final refPaint = Paint()
        ..color = baseGrid
        ..strokeWidth = 1.0;
      canvas.drawLine(
        Offset(0, centerY),
        Offset(size.width, centerY),
        refPaint,
      );
    }

    // Build smooth cubic curve path
    final step = bands.length > 1 ? usableW / (bands.length - 1) : usableW;
    final points = List<Offset>.generate(bands.length, (i) {
      final x = padX + i * step;
      final gainRatio = (bands[i] / maxGain).clamp(-1.0, 1.0);
      final y = centerY - (gainRatio * (usableH / 2));
      return Offset(x, y);
    });

    final curvePath = Path()..moveTo(points.first.dx, points.first.dy);
    for (int i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final curr = points[i];
      final cX = (prev.dx + curr.dx) / 2;
      curvePath.cubicTo(cX, prev.dy, cX, curr.dy, curr.dx, curr.dy);
    }

    final activeColor = curveColor ?? skin.accent;
    final mutedColor = skin.textMuted.withValues(alpha: 0.55);
    final spectrumStops = <Color>[
      eqBandColorAt(0.0, skin),
      eqBandColorAt(0.5, skin),
      eqBandColorAt(1.0, skin),
    ];

    final fullRect = Rect.fromLTWH(0, 0, size.width, size.height);
    Shader? strokeShader;
    if (enabled && useSpectrumGradient) {
      strokeShader = LinearGradient(colors: spectrumStops).createShader(fullRect);
    }

    // Soft translucent area fill under the curve (no blur shaders!)
    if (showFill) {
      final fillPath = Path.from(curvePath)
        ..lineTo(points.last.dx, centerY)
        ..lineTo(points.first.dx, centerY)
        ..close();

      final fillBase = enabled ? activeColor : mutedColor;
      final fillPaint = Paint()..style = PaintingStyle.fill;
      if (enabled && useSpectrumGradient) {
        fillPaint.shader = LinearGradient(
          colors: spectrumStops
              .map((c) => c.withValues(alpha: skin.isDark ? 0.22 : 0.16))
              .toList(),
        ).createShader(fullRect);
      } else {
        fillPaint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            fillBase.withValues(alpha: 0.22),
            fillBase.withValues(alpha: 0.04),
          ],
        ).createShader(fullRect);
      }
      canvas.drawPath(fillPath, fillPaint);
    }

    // Crisp zero-blur layered halo stroke under the main curve line
    if (enabled) {
      final haloPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.0
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      if (useSpectrumGradient) {
        haloPaint.shader = LinearGradient(
          colors: spectrumStops.map((c) => c.withValues(alpha: 0.18)).toList(),
        ).createShader(fullRect);
      } else {
        haloPaint.color = (glowColor ?? activeColor.withValues(alpha: 0.22))
            .withValues(alpha: 0.20);
      }
      canvas.drawPath(curvePath, haloPaint);
    }

    final curvePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = showGrid ? 2.6 : 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (strokeShader != null) {
      curvePaint.shader = strokeShader;
    } else {
      curvePaint.color = enabled ? activeColor : mutedColor;
    }
    canvas.drawPath(curvePath, curvePaint);

    // Optional band control dots for interactive curve sculpting
    if (showNodes) {
      for (int i = 0; i < points.length; i++) {
        final pt = points[i];
        final isActive = i == activeBandIndex;
        final nodeColor = enabled
            ? (useSpectrumGradient
                ? eqBandColorAt(
                    points.length > 1 ? i / (points.length - 1) : 0.5,
                    skin,
                  )
                : activeColor)
            : mutedColor;
        if (isActive) {
          canvas.drawCircle(
            pt,
            9.0,
            Paint()..color = nodeColor.withValues(alpha: 0.24),
          );
        }
        canvas.drawCircle(
          pt,
          isActive ? 4.8 : 2.8,
          Paint()..color = nodeColor,
        );
        if (isActive) {
          canvas.drawCircle(
            pt,
            2.1,
            Paint()..color = skin.bg0,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant EqCurvePainter oldDelegate) {
    if (oldDelegate.enabled != enabled ||
        oldDelegate.curveColor != curveColor ||
        oldDelegate.glowColor != glowColor ||
        oldDelegate.viewportStart != viewportStart ||
        oldDelegate.viewportEnd != viewportEnd ||
        oldDelegate.showGrid != showGrid ||
        oldDelegate.showFill != showFill ||
        oldDelegate.showNodes != showNodes ||
        oldDelegate.useSpectrumGradient != useSpectrumGradient ||
        oldDelegate.activeBandIndex != activeBandIndex ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.labelColor != labelColor ||
        oldDelegate.bands.length != bands.length) {
      return true;
    }
    for (int i = 0; i < bands.length; i++) {
      if ((oldDelegate.bands[i] - bands[i]).abs() > 0.001) return true;
    }
    return false;
  }
}

/// Zero-blur tactile capsule vertical fader painter matching modern studio EQ
/// ergonomics and harmonized with the active [AppSkin].
class EqFaderPainter extends CustomPainter {
  final double value; // -12.0 to +12.0
  final double minValue;
  final double maxValue;
  final Color activeColor;
  final AppSkin skin;
  final bool enabled;
  final bool isDragging;
  final bool fillFromCenter;
  final double? secondaryMarker; // Optional Auto-Preamp effective value marker

  EqFaderPainter({
    required this.value,
    this.minValue = -12.0,
    this.maxValue = 12.0,
    required this.activeColor,
    required this.skin,
    this.enabled = true,
    this.isDragging = false,
    this.fillFromCenter = false,
    this.secondaryMarker,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final cx = size.width / 2;
    final thumbW = (size.width * 0.72).clamp(24.0, 34.0);
    final thumbH = (size.height * 0.19).clamp(32.0, 48.0);
    final trackTop = thumbH / 2 + 4.0;
    final trackBottom = size.height - thumbH / 2 - 4.0;
    final trackH = math.max(1.0, trackBottom - trackTop);

    double yFor(double v) {
      final frac = ((v - minValue) / (maxValue - minValue)).clamp(0.0, 1.0);
      return trackBottom - frac * trackH;
    }

    final thumbY = yFor(value);
    final zeroY = yFor(0.0);
    final effectiveColor = enabled ? activeColor : skin.textMuted;

    // 1. Subtle rail tick marks (+, 0 dB center, -)
    final tickPaint = Paint()
      ..color = skin.fg.withValues(alpha: skin.isDark ? 0.18 : 0.16)
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;

    final endTickHalf = 9.0;
    final endTickGap = 5.0;
    for (final y in [trackTop, trackBottom]) {
      canvas.drawLine(
        Offset(cx - endTickHalf, y),
        Offset(cx - endTickGap, y),
        tickPaint,
      );
      canvas.drawLine(
        Offset(cx + endTickGap, y),
        Offset(cx + endTickHalf, y),
        tickPaint,
      );
    }

    final zeroTickPaint = Paint()
      ..color = skin.fg.withValues(alpha: skin.isDark ? 0.28 : 0.24)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(cx - 12.0, zeroY),
      Offset(cx - 5.0, zeroY),
      zeroTickPaint,
    );
    canvas.drawLine(
      Offset(cx + 5.0, zeroY),
      Offset(cx + 12.0, zeroY),
      zeroTickPaint,
    );

    // 2. Background recessed rail
    final railPaint = Paint()
      ..color = skin.fg.withValues(alpha: skin.isDark ? 0.13 : 0.14)
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(cx, trackTop), Offset(cx, trackBottom), railPaint);

    // 3. Active glowing vertical level bar (zero blur shader)
    final barStartY = fillFromCenter ? zeroY : trackBottom;
    if ((barStartY - thumbY).abs() > 1.0 && enabled) {
      final haloPaint = Paint()
        ..color = effectiveColor.withValues(alpha: isDragging ? 0.30 : 0.18)
        ..strokeWidth = isDragging ? 9.0 : 7.0
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx, barStartY), Offset(cx, thumbY), haloPaint);

      final barPaint = Paint()
        ..color = effectiveColor
        ..strokeWidth = 3.4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx, barStartY), Offset(cx, thumbY), barPaint);
    }

    // Optional marker line showing effective preamp after Auto-Preamp offset
    if (secondaryMarker != null && (secondaryMarker! - value).abs() > 0.15) {
      final markerY = yFor(secondaryMarker!);
      canvas.drawLine(
        Offset(cx - 10, markerY),
        Offset(cx + 10, markerY),
        Paint()
          ..color = skin.yellow.withValues(alpha: 0.9)
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round,
      );
    }

    // 4. Tactile rounded capsule thumb
    final thumbRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(cx, thumbY),
        width: thumbW,
        height: thumbH,
      ),
      Radius.circular(thumbW / 2),
    );

    // Crisp subtle shadow offset (zero blur)
    canvas.drawRRect(
      thumbRect.shift(const Offset(0, 2)),
      Paint()..color = Colors.black.withValues(alpha: skin.isDark ? 0.32 : 0.12),
    );

    final bodyColor = isDragging
        ? Color.lerp(skin.bg2, effectiveColor, 0.14)!
        : (skin.isDark
            ? Color.lerp(skin.bg1, skin.fg, 0.08)!
            : skin.bg0);
    canvas.drawRRect(thumbRect, Paint()..color = bodyColor);

    canvas.drawRRect(
      thumbRect,
      Paint()
        ..color = isDragging
            ? effectiveColor.withValues(alpha: 0.85)
            : skin.fg.withValues(alpha: skin.isDark ? 0.16 : 0.18)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDragging ? 1.5 : 1.0,
    );

    // Horizontal center notch line on capsule thumb
    final notchColor = isDragging
        ? effectiveColor
        : skin.fg.withValues(alpha: enabled ? 0.85 : 0.35);
    final notchHalf = thumbW * 0.24;
    canvas.drawLine(
      Offset(cx - notchHalf, thumbY),
      Offset(cx + notchHalf, thumbY),
      Paint()
        ..color = notchColor
        ..strokeWidth = 2.8
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant EqFaderPainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.minValue != minValue ||
        oldDelegate.maxValue != maxValue ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.skin != skin ||
        oldDelegate.enabled != enabled ||
        oldDelegate.isDragging != isDragging ||
        oldDelegate.fillFromCenter != fillFromCenter ||
        oldDelegate.secondaryMarker != secondaryMarker;
  }
}

/// Zero-blur tactile rotary dial painter matching the active [AppSkin].
class KnobDialPainter extends CustomPainter {
  final double fraction;
  final Color color;
  final Color? backgroundColor;
  final bool showTicks;
  final bool isDragging;

  KnobDialPainter({
    required this.fraction,
    required this.color,
    this.backgroundColor,
    this.showTicks = true,
    this.isDragging = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final skin = AppSkinManager.currentSkin;
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = (math.min(size.width, size.height) / 2) - 2;
    final knobRadius = showTicks ? outerRadius * 0.72 : outerRadius * 0.82;

    const startAngle = 0.75 * math.pi; // 135 deg
    const sweepTotal = 1.5 * math.pi; // 270 deg travel
    final clampedFraction = fraction.clamp(0.0, 1.0);
    final currentAngle = startAngle + (sweepTotal * clampedFraction);

    // 1. Optional Graduation Tick Marks
    if (showTicks) {
      const int tickCount = 21;
      for (int i = 0; i < tickCount; i++) {
        final tickFraction = i / (tickCount - 1);
        final tickAngle = startAngle + (sweepTotal * tickFraction);
        final isPassed = tickFraction <= clampedFraction + 0.01;
        final isCenter = (i == (tickCount - 1) ~/ 2);

        final tickInnerRadius = outerRadius - (isCenter ? 5.0 : 3.2);
        final p1 = Offset(
          center.dx + tickInnerRadius * math.cos(tickAngle),
          center.dy + tickInnerRadius * math.sin(tickAngle),
        );
        final p2 = Offset(
          center.dx + outerRadius * math.cos(tickAngle),
          center.dy + outerRadius * math.sin(tickAngle),
        );

        final tickPaint = Paint()
          ..color = isPassed
              ? color.withValues(alpha: isCenter ? 1.0 : 0.85)
              : skin.fg.withValues(alpha: isCenter ? 0.24 : 0.12)
          ..strokeWidth = isCenter ? 1.9 : (isPassed ? 1.5 : 1.0)
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(p1, p2, tickPaint);
      }
    }

    // 2. Track Arc
    final trackRadius = showTicks ? outerRadius - 6.0 : outerRadius - 3.0;
    final arcRect = Rect.fromCircle(center: center, radius: trackRadius);
    canvas.drawArc(
      arcRect,
      startAngle,
      sweepTotal,
      false,
      Paint()
        ..color = skin.fg.withValues(alpha: skin.isDark ? 0.11 : 0.13)
        ..style = PaintingStyle.stroke
        ..strokeWidth = showTicks ? 2.6 : 3.0
        ..strokeCap = StrokeCap.round,
    );

    // 3. Active Arc with zero-blur halo
    if (clampedFraction > 0.005) {
      final activeSweep = sweepTotal * clampedFraction;
      canvas.drawArc(
        arcRect,
        startAngle,
        activeSweep,
        false,
        Paint()
          ..color = color.withValues(alpha: isDragging ? 0.28 : 0.16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = isDragging ? 6.8 : 5.4
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawArc(
        arcRect,
        startAngle,
        activeSweep,
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = showTicks ? 2.8 : 3.2
          ..strokeCap = StrokeCap.round,
      );
    }

    // 4. Elevated matte dial body
    final baseBg = backgroundColor ?? skin.bg2;
    canvas.drawCircle(
      center + const Offset(0, 2),
      knobRadius,
      Paint()..color = Colors.black.withValues(alpha: skin.isDark ? 0.30 : 0.12),
    );

    final knobRect = Rect.fromCircle(center: center, radius: knobRadius);
    final topTint = skin.isDark
        ? Color.lerp(baseBg, Colors.white, 0.09)!
        : Color.lerp(baseBg, Colors.white, 0.45)!;
    final bottomTint = skin.isDark
        ? Color.lerp(baseBg, Colors.black, 0.18)!
        : Color.lerp(baseBg, Colors.black, 0.06)!;

    canvas.drawCircle(
      center,
      knobRadius,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [topTint, baseBg, bottomTint],
        ).createShader(knobRect),
    );

    // Crisp rim highlight
    canvas.drawCircle(
      center,
      knobRadius - 0.5,
      Paint()
        ..color = isDragging
            ? color.withValues(alpha: 0.72)
            : skin.fg.withValues(alpha: skin.isDark ? 0.14 : 0.15)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDragging ? 1.5 : 1.0,
    );

    // 5. Crisp pill indicator notch inside the dial
    final innerRatio = showTicks ? 0.42 : 0.48;
    final outerRatio = showTicks ? 0.80 : 0.82;
    final pointerInner = center +
        Offset(
          knobRadius * innerRatio * math.cos(currentAngle),
          knobRadius * innerRatio * math.sin(currentAngle),
        );
    final pointerOuter = center +
        Offset(
          knobRadius * outerRatio * math.cos(currentAngle),
          knobRadius * outerRatio * math.sin(currentAngle),
        );

    canvas.drawLine(
      pointerInner,
      pointerOuter,
      Paint()
        ..color = isDragging ? color : skin.fg.withValues(alpha: 0.88)
        ..strokeWidth = showTicks ? 2.6 : 3.4
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant KnobDialPainter oldDelegate) {
    return oldDelegate.fraction != fraction ||
        oldDelegate.color != color ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.showTicks != showTicks ||
        oldDelegate.isDragging != isDragging;
  }
}
