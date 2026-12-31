import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../../theme/app_skin_manager.dart';
import 'music_formatters.dart';

/// In-memory bounded LRU cache for computed waveform samples per track.
class BoundedWaveformCache {
  final int maxCapacity;
  final LinkedHashMap<String, List<double>> _cache =
      LinkedHashMap<String, List<double>>();

  BoundedWaveformCache({this.maxCapacity = 100});

  List<double>? get(String trackId) {
    if (trackId.isEmpty) return null;
    final value = _cache.remove(trackId);
    if (value != null) {
      _cache[trackId] = value;
      return value;
    }
    return null;
  }

  void put(String trackId, List<double> samples) {
    if (trackId.isEmpty || samples.isEmpty) return;
    _cache.remove(trackId);
    if (_cache.length >= maxCapacity) {
      _cache.remove(_cache.keys.first);
    }
    _cache[trackId] = List<double>.unmodifiable(samples);
  }

  bool containsKey(String trackId) => _cache.containsKey(trackId);

  int get length => _cache.length;

  void clear() => _cache.clear();
}

/// An interactive audio waveform seekbar with optimistic seek hold and cached
/// deterministic bar rendering for zero-flicker scrubbing and track switches.
class WaveformSeekbar extends StatefulWidget {
  final Duration position;
  final Duration duration;
  final ValueChanged<Duration> onSeek;
  final String trackId;
  final String? audioUrl; // Local file path or stream URL
  final double height;
  final Color? activeColor;
  final Color inactiveColor;

  static final BoundedWaveformCache waveformCache =
      BoundedWaveformCache(maxCapacity: 100);

  /// Generates a deterministic 70-bar waveform seeded by [trackId].
  static List<double> generateDeterministicWaveform(String trackId) {
    final seed = trackId.hashCode;
    final random = math.Random(seed);
    const int barCount = 70;
    final samples = <double>[];

    double prev = 0.4;
    for (int i = 0; i < barCount; i++) {
      final noise = (random.nextDouble() - 0.5) * 0.4;
      final wave = math.sin(i / barCount * math.pi * 3) * 0.25;
      double val =
          (prev * 0.6 + (0.35 + wave + noise) * 0.4).clamp(0.12, 1.0);
      if (i < 5) val *= (i + 1) / 6.0;
      if (i > barCount - 6) val *= (barCount - i) / 6.0;
      samples.add(val.clamp(0.1, 1.0));
      prev = val;
    }
    return samples;
  }

  const WaveformSeekbar({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    required this.trackId,
    this.audioUrl,
    this.height = 48,
    this.activeColor,
    this.inactiveColor = const Color(0x33FFFFFF),
  });

  @override
  State<WaveformSeekbar> createState() => _WaveformSeekbarState();
}

class _WaveformSeekbarState extends State<WaveformSeekbar> {
  static const Duration _optimisticHoldDuration = Duration(milliseconds: 1200);
  static const int _optimisticAckToleranceMs = 1500;

  bool _isDragging = false;
  double _dragFraction = 0.0;
  int? _optimisticPositionMs;
  Timer? _optimisticTimer;
  List<double> _waveformSamples = const [];

  @override
  void initState() {
    super.initState();
    _waveformSamples = _loadOrCreateWaveform(widget.trackId);
  }

  @override
  void didUpdateWidget(covariant WaveformSeekbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackId != widget.trackId) {
      _waveformSamples = _loadOrCreateWaveform(widget.trackId);
      _clearOptimisticSeek();
      return;
    }
    if (_optimisticPositionMs != null && !_isDragging) {
      final diff = (widget.position.inMilliseconds - _optimisticPositionMs!).abs();
      if (diff <= _optimisticAckToleranceMs) {
        _clearOptimisticSeek();
      }
    }
  }

  @override
  void dispose() {
    _optimisticTimer?.cancel();
    super.dispose();
  }

  List<double> _loadOrCreateWaveform(String trackId) {
    final cached = WaveformSeekbar.waveformCache.get(trackId);
    if (cached != null) return cached;
    final generated = WaveformSeekbar.generateDeterministicWaveform(trackId);
    WaveformSeekbar.waveformCache.put(trackId, generated);
    return generated;
  }

  void _clearOptimisticSeek() {
    _optimisticTimer?.cancel();
    _optimisticTimer = null;
    _optimisticPositionMs = null;
  }

  void _commitSeek(int targetMs) {
    final clamped = widget.duration.inMilliseconds > 0
        ? targetMs.clamp(0, widget.duration.inMilliseconds)
        : math.max(0, targetMs);
    _optimisticTimer?.cancel();
    setState(() {
      _isDragging = false;
      _optimisticPositionMs = clamped;
    });
    _optimisticTimer = Timer(_optimisticHoldDuration, () {
      if (mounted && _optimisticPositionMs != null) {
        setState(() => _optimisticPositionMs = null);
      }
    });
    widget.onSeek(Duration(milliseconds: clamped));
  }

  void _handleSeek(double dx, double width) {
    if (widget.duration <= Duration.zero || width <= 0) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    final targetMs = (fraction * widget.duration.inMilliseconds).round();
    _commitSeek(targetMs);
  }

  @override
  Widget build(BuildContext context) {
    final effectiveActive = widget.activeColor ?? context.skin.accent;
    final durMs = widget.duration.inMilliseconds;
    final rawMs = _optimisticPositionMs ?? widget.position.inMilliseconds;
    final currentMs = durMs > 0
        ? (_isDragging
            ? (_dragFraction * durMs).round()
            : rawMs.clamp(0, durMs))
        : 0;

    final progressFraction = durMs > 0
        ? (_isDragging ? _dragFraction : (currentMs / durMs)).clamp(0.0, 1.0)
        : 0.0;

    final remaining = Duration(milliseconds: math.max(0, durMs - currentMs));

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (details) {
                if (widget.duration <= Duration.zero ||
                    constraints.maxWidth <= 0) {
                  return;
                }
                _optimisticTimer?.cancel();
                setState(() {
                  _isDragging = true;
                  _optimisticPositionMs = null;
                  _dragFraction = (details.localPosition.dx /
                          constraints.maxWidth)
                      .clamp(0.0, 1.0);
                });
              },
              onHorizontalDragUpdate: (details) {
                if (!_isDragging || constraints.maxWidth <= 0) return;
                setState(() {
                  _dragFraction = (details.localPosition.dx /
                          constraints.maxWidth)
                      .clamp(0.0, 1.0);
                });
              },
              onHorizontalDragEnd: (_) {
                if (!_isDragging) return;
                if (widget.duration > Duration.zero) {
                  final targetMs =
                      (_dragFraction * widget.duration.inMilliseconds).round();
                  _commitSeek(targetMs);
                } else {
                  setState(() => _isDragging = false);
                }
              },
              onHorizontalDragCancel: () {
                if (_isDragging) {
                  setState(() => _isDragging = false);
                }
              },
              onTapUp: (details) {
                _handleSeek(details.localPosition.dx, constraints.maxWidth);
              },
              child: SizedBox(
                height: widget.height,
                width: double.infinity,
                child: CustomPaint(
                  size: Size(double.infinity, widget.height),
                  painter: _WaveformPainter(
                    samples: _waveformSamples,
                    progress: progressFraction,
                    activeColor: effectiveActive,
                    inactiveColor: widget.inactiveColor,
                    isDragging: _isDragging,
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              formatDurationSpan(Duration(milliseconds: currentMs)),
              style: TextStyle(
                color: _isDragging ? effectiveActive : context.skin.textMuted,
                fontSize: 12,
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              '-${formatDurationSpan(remaining)}',
              style: TextStyle(
                color: context.skin.textMuted,
                fontSize: 12,
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _WaveformPainter extends CustomPainter {
  final List<double> samples;
  final double progress;
  final Color activeColor;
  final Color inactiveColor;
  final bool isDragging;

  final Paint _activePaint;
  final Paint _inactivePaint;
  final Paint _activeGlowPaint;
  final Paint _haloPaint;
  final Paint _ringPaint;
  final Paint _playheadPaint;

  _WaveformPainter({
    required this.samples,
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
    required this.isDragging,
  })  : _activePaint = Paint()
          ..color = activeColor
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.fill,
        _inactivePaint = Paint()
          ..color = inactiveColor
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.fill,
        _activeGlowPaint = Paint()
          ..color = activeColor.withValues(alpha: 0.24)
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.fill,
        _haloPaint = Paint()
          ..color = activeColor.withValues(alpha: isDragging ? 0.30 : 0.20)
          ..style = PaintingStyle.fill,
        _ringPaint = Paint()
          ..color = activeColor.withValues(alpha: 0.85)
          ..style = PaintingStyle.fill,
        _playheadPaint = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.fill;

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty || size.width <= 0 || size.height <= 0) return;

    final step = size.width / samples.length;
    final barWidth = step * 0.65;
    final halfBar = barWidth / 2;
    final centerY = size.height / 2;
    final currentProgressX = progress * size.width;
    final radius = Radius.circular(halfBar);

    for (int i = 0; i < samples.length; i++) {
      final x = i * step + halfBar;
      final height = samples[i] * (size.height * 0.9);
      final halfH = height / 2;

      final rect = RRect.fromRectAndRadius(
        Rect.fromLTRB(x - halfBar, centerY - halfH, x + halfBar, centerY + halfH),
        radius,
      );

      if (x <= currentProgressX) {
        if (isDragging) {
          canvas.drawRRect(rect.inflate(1.2), _activeGlowPaint);
        }
        canvas.drawRRect(rect, _activePaint);
      } else {
        canvas.drawRRect(rect, _inactivePaint);
      }
    }

    if (progress > 0) {
      final center = Offset(currentProgressX, centerY);
      canvas.drawCircle(center, isDragging ? 10.5 : 7.0, _haloPaint);
      canvas.drawCircle(center, isDragging ? 7.0 : 4.8, _ringPaint);
      canvas.drawCircle(center, isDragging ? 4.8 : 3.0, _playheadPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.isDragging != isDragging ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor ||
        oldDelegate.samples != samples;
  }
}