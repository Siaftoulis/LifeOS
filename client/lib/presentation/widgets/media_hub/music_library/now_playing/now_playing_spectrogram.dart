import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';

/// Supported visualizer display modes
enum AudioVisualizerStyle {
  bars, // Neon Spectrum Columns with Floating Peak Caps
  beam, // Oscilloscope Fluorescent Electron Beam
  halo, // Radial Cyber Frequency Halo
  vu, // Vintage Studio Analog VU Meter
}

/// Dynamic Audio-Reactive Multi-Mode Visualizer Painter
class AudioReactiveSpectrogramPainter extends CustomPainter {
  final Duration position;
  final String trackId;
  final bool playing;
  final List<double> peakCaps;
  final List<double> capVelocities;
  final List<double> dspGains;
  final double bassBoost;
  final AudioVisualizerStyle style;
  final AppSkin? skin;
  final double animTimeMs;
  final double dt;

  AppSkin get _s => skin ?? AppSkinManager.currentSkin;

  AudioReactiveSpectrogramPainter({
    required this.position,
    required this.trackId,
    required this.playing,
    required this.peakCaps,
    required this.capVelocities,
    required this.dspGains,
    required this.bassBoost,
    this.style = AudioVisualizerStyle.bars,
    this.skin,
    this.animTimeMs = 0.0,
    this.dt = 0.016,
  });

  // Reusable static paint/geometry caches to avoid per-frame allocations & TextPainter layouts
  static final Paint _barsPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.fill;
  static final Paint _capPaint = Paint()
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.fill;
  static Size? _cachedBarsShaderSize;
  static int _cachedBarsShaderColors = 0;

  static final Paint _gridPaint = Paint()..strokeWidth = 1.0;
  static final Paint _centerAxisPaint = Paint()..strokeWidth = 1.2;
  static final Paint _idleGlowPaint = Paint()
    ..strokeWidth = 5.5
    ..strokeCap = StrokeCap.round;
  static final Paint _idleCorePaint = Paint()..strokeWidth = 1.6;
  static final Paint _beamGlowPaint = Paint()
    ..strokeWidth = 7.5
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  static final Paint _beamRefPaint = Paint()
    ..strokeWidth = 2.0
    ..style = PaintingStyle.stroke;
  static final Paint _beamCorePaint = Paint()
    ..strokeWidth = 2.8
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  static final Paint _beamFilamentPaint = Paint()
    ..color = Colors.white
    ..strokeWidth = 1.2
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  static final Path _beamPath = Path();
  static final Path _beamReflectionPath = Path();

  static final Paint _haloCenterPaint = Paint();
  static final Paint _haloRingPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  static final Paint _haloRayPaint = Paint()
    ..strokeWidth = 2.4
    ..strokeCap = StrokeCap.round;
  static final Paint _haloDotPaint = Paint()..style = PaintingStyle.fill;

  static final Paint _vuBgPaint = Paint();
  static final Paint _vuBorderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;
  static final Paint _vuScalePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  static final Paint _vuRedZonePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.0;
  static final Paint _vuTickPaint = Paint();
  static final Paint _vuNeedleShadowPaint = Paint()
    ..color = Colors.black.withValues(alpha: 0.4)
    ..strokeWidth = 2.0
    ..strokeCap = StrokeCap.round;
  static final Paint _vuNeedlePaint = Paint()
    ..strokeWidth = 1.6
    ..strokeCap = StrokeCap.round;
  static final Paint _vuPivotPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _vuPivotRingPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2;
  static final Paint _vuLedPaint = Paint()..style = PaintingStyle.fill;

  static final Map<String, TextPainter> _vuLabelPainters = {};
  static int _vuLabelColorValue = 0;

  static TextPainter _getVuLabelPainter(String label, Color color) {
    final cv = color.toARGB32();
    if (_vuLabelColorValue != cv) {
      _vuLabelPainters.clear();
      _vuLabelColorValue = cv;
    }
    return _vuLabelPainters.putIfAbsent(label, () {
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: color,
            fontSize: 8.0,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
        textDirection: TextDirection.ltr,
      );
      tp.layout();
      return tp;
    });
  }

  @override
  void paint(Canvas canvas, Size size) {
    switch (style) {
      case AudioVisualizerStyle.bars:
        _paintBars(canvas, size);
        break;
      case AudioVisualizerStyle.beam:
        _paintBeam(canvas, size);
        break;
      case AudioVisualizerStyle.halo:
        _paintHalo(canvas, size);
        break;
      case AudioVisualizerStyle.vu:
        _paintVu(canvas, size);
        break;
    }
  }

  // ------------------------------------------------------------- 1. Bars
  void _paintBars(Canvas canvas, Size size) {
    const int barCount = 28;
    final barWidth = size.width / (barCount * 1.55);
    final totalStep = size.width / barCount;
    final bottomY = size.height * 0.88;
    final maxHeight = size.height * 0.75;

    final idSeed = trackId.hashCode.abs();
    final elapsedMs = animTimeMs > 0 ? animTimeMs : position.inMilliseconds.toDouble();
    const beatTempo = 120.0;
    const beatIntervalMs = (60000.0 / beatTempo);
    final beatPhase = (elapsedMs % beatIntervalMs) / beatIntervalMs;
    final beatPulse = math.exp(-beatPhase * 4.0);

    final colorTop = _s.yellow;
    final colorMid = _s.accent;
    final colorBot = _s.green;

    final colorsHash = Object.hash(colorTop, colorMid, colorBot);
    if (_cachedBarsShaderSize != size || _cachedBarsShaderColors != colorsHash) {
      _barsPaint.shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [colorTop, colorMid, colorBot],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
      _cachedBarsShaderSize = size;
      _cachedBarsShaderColors = colorsHash;
    }
    _capPaint.color = colorTop;

    for (int i = 0; i < barCount; i++) {
      final x = i * totalStep + (barWidth / 2);
      double targetHeight = size.height * 0.05;

      if (playing) {
        final isBass = i < 8;
        final isMid = i >= 8 && i < 19;

        final freqGain = (i < dspGains.length ? dspGains[i] : 0.0) / 12.0;
        final freqMultiplier = (1.0 + freqGain).clamp(0.2, 1.8);

        final noiseOffset = math.sin((elapsedMs * 0.008) + (i * 0.6) + (idSeed % 17));
        final harmonicOffset = math.cos((elapsedMs * 0.015) + (i * 1.2));

        if (isBass) {
          final bassFactor = (1.0 + bassBoost * 0.8);
          targetHeight = maxHeight * (0.25 + 0.65 * beatPulse * bassFactor + 0.15 * noiseOffset);
        } else if (isMid) {
          targetHeight = maxHeight *
              (0.20 + 0.45 * math.max(0, noiseOffset) + 0.25 * beatPulse * 0.4 + 0.15 * harmonicOffset);
        } else {
          final flutter = math.sin((elapsedMs * 0.025) + (i * 2.1)).abs();
          targetHeight = maxHeight * (0.15 + 0.50 * flutter + 0.20 * math.max(0, harmonicOffset));
        }

        targetHeight = (targetHeight * freqMultiplier).clamp(size.height * 0.06, maxHeight);
      }

      if (i < peakCaps.length && i < capVelocities.length) {
        if (targetHeight > peakCaps[i]) {
          peakCaps[i] = targetHeight;
          capVelocities[i] = 0.0;
        } else {
          const gravity = 650.0;
          capVelocities[i] += gravity * dt;
          peakCaps[i] = (peakCaps[i] - capVelocities[i] * dt).clamp(size.height * 0.05, maxHeight);
        }
      }

      final topY = bottomY - targetHeight;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTRB(x - (barWidth / 2), topY, x + (barWidth / 2), bottomY),
        Radius.circular(barWidth / 2),
      );
      canvas.drawRRect(rect, _barsPaint);

      final currentPeak = (i < peakCaps.length) ? peakCaps[i] : targetHeight;
      final capTopY = bottomY - currentPeak - 4;
      final capRect = RRect.fromRectAndRadius(
        Rect.fromLTRB(x - (barWidth / 2), capTopY - 2.5, x + (barWidth / 2), capTopY),
        const Radius.circular(1.5),
      );
      canvas.drawRRect(capRect, _capPaint);
    }
  }

  // ------------------------------------------------------------- 2. Beam (Oscilloscope)
  void _paintBeam(Canvas canvas, Size size) {
    final centerY = size.height * 0.5;
    final elapsedMs = animTimeMs > 0 ? animTimeMs : position.inMilliseconds.toDouble();
    final accentColor = _s.accent;
    final glowColor = _s.accentSecondary;

    // Reticle Grid Lines
    _gridPaint.color = Colors.white.withValues(alpha: 0.06);

    for (int y = -2; y <= 2; y++) {
      final lineY = centerY + (y * (size.height * 0.18));
      canvas.drawLine(Offset(10, lineY), Offset(size.width - 10, lineY), _gridPaint);
    }
    for (int x = 1; x <= 5; x++) {
      final lineX = (size.width / 6) * x;
      canvas.drawLine(Offset(lineX, 20), Offset(lineX, size.height - 20), _gridPaint);
    }

    // Baseline axis
    _centerAxisPaint.color = _s.fg.withValues(alpha: 0.12);
    canvas.drawLine(Offset(0, centerY), Offset(size.width, centerY), _centerAxisPaint);

    if (!playing) {
      // Idle straight beam (zero blur)
      _idleGlowPaint.color = accentColor.withValues(alpha: 0.22);
      _idleCorePaint.color = accentColor;
      canvas.drawLine(Offset(0, centerY), Offset(size.width, centerY), _idleGlowPaint);
      canvas.drawLine(Offset(0, centerY), Offset(size.width, centerY), _idleCorePaint);
      return;
    }

    const int steps = 64;
    final stepX = size.width / steps;
    _beamPath.reset();
    _beamReflectionPath.reset();

    const beatIntervalMs = (60000.0 / 120.0);
    final beatPhase = (elapsedMs % beatIntervalMs) / beatIntervalMs;
    final beatPulse = math.exp(-beatPhase * 4.0);
    final maxAmp = size.height * 0.38 * (1.0 + (bassBoost * 0.6));

    for (int i = 0; i <= steps; i++) {
      final x = i * stepX;
      final t = i / steps;
      final envelope = math.sin(t * math.pi); // Taper at the edges

      final harmonic1 = math.sin((elapsedMs * 0.012) + (i * 0.22));
      final harmonic2 = math.cos((elapsedMs * 0.024) + (i * 0.44)) * 0.45;
      final bassWave = math.sin((elapsedMs * 0.006) + (i * 0.10)) * (beatPulse * 0.8);

      final yOffset = (harmonic1 + harmonic2 + bassWave) * maxAmp * envelope;
      final y = centerY + yOffset;
      final refY = centerY - (yOffset * 0.45);

      if (i == 0) {
        _beamPath.moveTo(x, y);
        _beamReflectionPath.moveTo(x, refY);
      } else {
        _beamPath.lineTo(x, y);
        _beamReflectionPath.lineTo(x, refY);
      }
    }

    // Outer halo (zero blur)
    _beamGlowPaint.color = glowColor.withValues(alpha: 0.20);
    canvas.drawPath(_beamPath, _beamGlowPaint);

    // Reflection
    _beamRefPaint.color = accentColor.withValues(alpha: 0.15);
    canvas.drawPath(_beamReflectionPath, _beamRefPaint);

    // Neon laser beam
    _beamCorePaint.color = accentColor;
    canvas.drawPath(_beamPath, _beamCorePaint);

    // Center electron filament
    canvas.drawPath(_beamPath, _beamFilamentPaint);
  }

  // ------------------------------------------------------------- 3. Halo (Radial)
  void _paintHalo(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final minDimension = math.min(size.width, size.height);
    final innerRadius = minDimension * 0.24;
    final maxRayHeight = minDimension * 0.22;
    final elapsedMs = animTimeMs > 0 ? animTimeMs : position.inMilliseconds.toDouble();

    final accent = _s.accent;
    final secondary = _s.yellow;

    const beatIntervalMs = (60000.0 / 120.0);
    final beatPhase = (elapsedMs % beatIntervalMs) / beatIntervalMs;
    final beatPulse = math.exp(-beatPhase * 4.0);

    // Center pulsating orb
    final pulseScale = 1.0 + (playing ? (beatPulse * 0.08 * (1.0 + bassBoost)) : 0.0);
    final currentInnerRadius = innerRadius * pulseScale;

    _haloCenterPaint.shader = RadialGradient(
      colors: [
        accent.withValues(alpha: playing ? 0.35 : 0.15),
        secondary.withValues(alpha: 0.05),
        Colors.transparent,
      ],
      stops: const [0.0, 0.7, 1.0],
    ).createShader(Rect.fromCircle(center: center, radius: currentInnerRadius));
    canvas.drawCircle(center, currentInnerRadius, _haloCenterPaint);

    // Inner bounding ring
    _haloRingPaint.color = accent.withValues(alpha: 0.3);
    canvas.drawCircle(center, currentInnerRadius, _haloRingPaint);

    // 40 Radial audio rays
    const int rayCount = 40;
    final rotationOffset = elapsedMs * 0.0003;

    for (int i = 0; i < rayCount; i++) {
      final angle = (i * (2 * math.pi / rayCount)) + rotationOffset;

      double rayHeight = 4.0;
      if (playing) {
        final harmonic = math.sin((elapsedMs * 0.01) + (i * 0.4)).abs();
        final bassReact = (i < 10 || i > 30) ? (beatPulse * (1.0 + bassBoost * 0.8)) : 0.0;
        rayHeight = (maxRayHeight * (0.15 + (harmonic * 0.55) + (bassReact * 0.35)))
            .clamp(4.0, maxRayHeight);
      }

      final cosA = math.cos(angle);
      final sinA = math.sin(angle);
      final startOffset = Offset(
        center.dx + currentInnerRadius * cosA,
        center.dy + currentInnerRadius * sinA,
      );
      final endOffset = Offset(
        center.dx + (currentInnerRadius + rayHeight) * cosA,
        center.dy + (currentInnerRadius + rayHeight) * sinA,
      );

      final rayColor = Color.lerp(accent, secondary, i / rayCount)!;
      _haloRayPaint.color = rayColor;
      canvas.drawLine(startOffset, endOffset, _haloRayPaint);

      // Orbiting peak dots
      final dotOffset = Offset(
        center.dx + (currentInnerRadius + rayHeight + 4.0) * cosA,
        center.dy + (currentInnerRadius + rayHeight + 4.0) * sinA,
      );
      _haloDotPaint.color = rayColor.withValues(alpha: 0.6);
      canvas.drawCircle(dotOffset, 1.2, _haloDotPaint);
    }
  }

  // ------------------------------------------------------------- 4. VU Meter
  void _paintVu(Canvas canvas, Size size) {
    final meterWidth = (size.width - 24) / 2;
    final meterHeight = size.height * 0.78;
    final topY = (size.height - meterHeight) / 2;

    _paintSingleVu(canvas, Rect.fromLTWH(8, topY, meterWidth, meterHeight), 'CH 1 • LEFT', isLeft: true);
    _paintSingleVu(canvas, Rect.fromLTWH(16 + meterWidth, topY, meterWidth, meterHeight), 'CH 2 • RIGHT', isLeft: false);
  }

  void _paintSingleVu(Canvas canvas, Rect rect, String label, {required bool isLeft}) {
    final elapsedMs = animTimeMs > 0 ? animTimeMs : position.inMilliseconds.toDouble();
    final accent = _s.accent;
    final redColor = skin?.red ?? const Color(0xFFE67E80);

    // Bezel Box
    _vuBgPaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [_s.bg0, _s.bg1],
    ).createShader(rect);

    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(14));
    canvas.drawRRect(rrect, _vuBgPaint);

    _vuBorderPaint.color = Colors.white.withValues(alpha: 0.08);
    canvas.drawRRect(rrect, _vuBorderPaint);

    // Arched Meter Scale
    final pivot = Offset(rect.center.dx, rect.bottom - 12);
    final meterRadius = rect.height * 0.72;
    const minAngle = -math.pi * 0.70;
    const maxAngle = -math.pi * 0.30;
    const angleRange = maxAngle - minAngle;

    final scaleRect = Rect.fromCircle(center: pivot, radius: meterRadius);
    _vuScalePaint.color = Colors.white.withValues(alpha: 0.15);
    canvas.drawArc(scaleRect, minAngle, angleRange, false, _vuScalePaint);

    // Red Warning Zone (+0dB to +3dB)
    _vuRedZonePaint.color = redColor;
    canvas.drawArc(scaleRect, minAngle + (angleRange * 0.72), angleRange * 0.28, false, _vuRedZonePaint);

    // Scale Ticks
    const ticks = [-20, -10, -7, -5, -3, -1, 0, 1, 2, 3];
    for (int i = 0; i < ticks.length; i++) {
      final t = i / (ticks.length - 1);
      final angle = minAngle + (angleRange * t);
      final isRed = ticks[i] >= 0;
      final cosA = math.cos(angle);
      final sinA = math.sin(angle);

      final p1 = Offset(pivot.dx + (meterRadius - 4) * cosA, pivot.dy + (meterRadius - 4) * sinA);
      final p2 = Offset(pivot.dx + meterRadius * cosA, pivot.dy + meterRadius * sinA);

      _vuTickPaint
        ..color = isRed ? redColor : Colors.white.withValues(alpha: 0.4)
        ..strokeWidth = (ticks[i] == 0) ? 2.0 : 1.0;
      canvas.drawLine(p1, p2, _vuTickPaint);
    }

    // Dynamic Needle Deflection
    const beatIntervalMs = (60000.0 / 120.0);
    final beatPhase = (elapsedMs % beatIntervalMs) / beatIntervalMs;
    final beatPulse = math.exp(-beatPhase * 4.0);

    double fraction = 0.0;
    if (playing) {
      final channelOffset = isLeft ? 0.0 : 0.8;
      final noise = math.sin((elapsedMs * 0.015) + channelOffset).abs();
      fraction = (0.20 + (0.50 * beatPulse * (1.0 + bassBoost * 0.5)) + (0.30 * noise)).clamp(0.05, 0.98);
    }

    final needleAngle = minAngle + (angleRange * fraction);
    final needleEnd = pivot + Offset((meterRadius - 2) * math.cos(needleAngle), (meterRadius - 2) * math.sin(needleAngle));

    // Needle shadow
    canvas.drawLine(pivot + const Offset(1, 1), needleEnd + const Offset(1, 1), _vuNeedleShadowPaint);

    // Needle line
    _vuNeedlePaint.color = (fraction > 0.72) ? redColor : Colors.white;
    canvas.drawLine(pivot, needleEnd, _vuNeedlePaint);

    // Pivot cap
    _vuPivotPaint.color = _s.bg2;
    canvas.drawCircle(pivot, 5, _vuPivotPaint);
    _vuPivotRingPaint.color = accent;
    canvas.drawCircle(pivot, 5, _vuPivotRingPaint);

    // Cached Label TextPainter
    final textPainter = _getVuLabelPainter(label, _s.textMuted);
    textPainter.paint(canvas, Offset(rect.center.dx - (textPainter.width / 2), rect.top + 8));

    // Peak LED (zero blur)
    final isPeak = fraction > 0.72;
    final peakLedColor = isPeak ? _s.red : _s.fg.withValues(alpha: 0.14);
    final ledCenter = Offset(rect.right - 14, rect.top + 14);

    if (isPeak) {
      _vuLedPaint.color = peakLedColor.withValues(alpha: 0.28);
      canvas.drawCircle(ledCenter, 5.5, _vuLedPaint);
    }
    _vuLedPaint.color = peakLedColor;
    canvas.drawCircle(ledCenter, 2.5, _vuLedPaint);
  }

  @override
  bool shouldRepaint(covariant AudioReactiveSpectrogramPainter oldDelegate) {
    return playing ||
        oldDelegate.playing != playing ||
        oldDelegate.animTimeMs != animTimeMs ||
        oldDelegate.style != style ||
        oldDelegate.trackId != trackId ||
        oldDelegate.skin != skin ||
        oldDelegate.bassBoost != bassBoost;
  }
}

