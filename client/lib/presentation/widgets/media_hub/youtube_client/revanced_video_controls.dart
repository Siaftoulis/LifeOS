import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import 'youtube_player_controller_adapter.dart';

/// ReVanced-style interactive overlay for [YoutubePlayerScreen].
///
/// Features:
/// - Double-tap left/right to seek -10s / +10s (accumulates rapid taps)
/// - Long-press hold anywhere for temporary 2x playback speed
/// - Vertical drag on left side adjusts software brightness scrim (0.15..1.0)
/// - Vertical drag on right side adjusts player volume (0..100%)
/// - Horizontal drag scrubs video position with floating delta chip
/// - Screen lock mode, speed selector, loop toggle, Fit/Fill toggle,
///   remaining-time toggle, buffered seekbar, fullscreen & external open
class RevancedVideoControls extends StatefulWidget {
  const RevancedVideoControls({
    super.key,
    required this.snapshot,
    required this.title,
    required this.uploader,
    required this.isLive,
    required this.isLooping,
    required this.isFullscreen,
    required this.fit,
    required this.hasPrevious,
    required this.hasNext,
    required this.onBack,
    required this.onTogglePlay,
    required this.onSeekTo,
    required this.onSeekBy,
    required this.onSetSpeed,
    required this.onSetVolume,
    required this.onToggleLoop,
    required this.onToggleFit,
    required this.onToggleFullscreen,
    required this.onDownload,
    required this.onOpenExternal,
    this.onPrevious,
    this.onNext,
    this.controlsVisibleNotifier,
  });

  final YoutubePlaybackSnapshot snapshot;
  final String title;
  final String uploader;
  final bool isLive;
  final bool isLooping;
  final bool isFullscreen;
  final BoxFit fit;
  final bool hasPrevious;
  final bool hasNext;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;
  final ValueChanged<Duration> onSeekTo;
  final ValueChanged<Duration> onSeekBy;
  final ValueChanged<double> onSetSpeed;
  final ValueChanged<double> onSetVolume;
  final VoidCallback onToggleLoop;
  final VoidCallback onToggleFit;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onDownload;
  final VoidCallback onOpenExternal;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final ValueNotifier<bool>? controlsVisibleNotifier;

  static const List<double> speedOptions = [
    0.25,
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
  ];

  @override
  State<RevancedVideoControls> createState() => _RevancedVideoControlsState();
}

enum _VerticalHudMode { none, brightness, volume }

class _RevancedVideoControlsState extends State<RevancedVideoControls> {
  bool _showControls = true;
  bool _locked = false;
  bool _showUnlockPill = false;
  bool _showRemaining = false;

  // Double-tap seek feedback
  int _seekRippleSide = 0; // -1 left, +1 right, 0 none
  int _seekRippleSeconds = 0;
  Timer? _seekRippleTimer;
  Offset? _lastDoubleTapPos;

  // Long-press 2x speed
  bool _boostActive = false;
  double _preBoostSpeed = 1.0;

  // Vertical swipe gestures (brightness / volume)
  double _brightness = 1.0; // 0.15..1.0 software dim scrim
  double _lastNonZeroVolume = 1.0;
  _VerticalHudMode _verticalHud = _VerticalHudMode.none;
  double _dragStartValue = 0.0;
  double _dragAccumDy = 0.0;
  Timer? _hudTimer;

  // Horizontal swipe-to-seek / slider scrubbing
  bool _isScrubbing = false;
  bool _horizontalDragging = false;
  Duration _scrubStartPos = Duration.zero;
  Duration _scrubTargetPos = Duration.zero;
  double _horizontalAccumDx = 0.0;

  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _syncControlsNotifier();
    _scheduleHideControls();
  }

  @override
  void didUpdateWidget(covariant RevancedVideoControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.snapshot.volume > 0.01) {
      _lastNonZeroVolume = widget.snapshot.volume;
    }
    if (widget.snapshot.playing != oldWidget.snapshot.playing) {
      if (widget.snapshot.playing && _showControls) {
        _scheduleHideControls();
      } else if (!widget.snapshot.playing) {
        _hideTimer?.cancel();
      }
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _seekRippleTimer?.cancel();
    _hudTimer?.cancel();
    if (_boostActive) {
      widget.onSetSpeed(_preBoostSpeed);
    }
    super.dispose();
  }

  void _syncControlsNotifier() {
    widget.controlsVisibleNotifier?.value = _showControls && !_locked;
  }

  void _scheduleHideControls() {
    _hideTimer?.cancel();
    if (_locked) {
      _hideTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && _locked) {
          setState(() => _showUnlockPill = false);
        }
      });
      return;
    }
    if (widget.snapshot.playing && !_isScrubbing && !_boostActive) {
      _hideTimer = Timer(const Duration(milliseconds: 3200), () {
        if (mounted && widget.snapshot.playing && !_isScrubbing && !_boostActive) {
          setState(() => _showControls = false);
          _syncControlsNotifier();
        }
      });
    }
  }

  void _handleTap() {
    if (_locked) {
      setState(() => _showUnlockPill = !_showUnlockPill);
      if (_showUnlockPill) _scheduleHideControls();
      return;
    }
    setState(() => _showControls = !_showControls);
    _syncControlsNotifier();
    if (_showControls) _scheduleHideControls();
  }

  void _handleDoubleTapDown(TapDownDetails details) {
    _lastDoubleTapPos = details.localPosition;
  }

  void _handleDoubleTap(double width) {
    if (_locked || _lastDoubleTapPos == null) return;
    final x = _lastDoubleTapPos!.dx;
    if (x < width * 0.38) {
      if (widget.isLive) return;
      _triggerDoubleTapSeek(-1);
    } else if (x > width * 0.62) {
      if (widget.isLive) return;
      _triggerDoubleTapSeek(1);
    } else {
      widget.onTogglePlay();
      _scheduleHideControls();
    }
  }

  void _triggerDoubleTapSeek(int side) {
    final step = side < 0 ? -10 : 10;
    widget.onSeekBy(Duration(seconds: step));
    setState(() {
      if (_seekRippleSide == side) {
        _seekRippleSeconds += step.abs();
      } else {
        _seekRippleSide = side;
        _seekRippleSeconds = step.abs();
      }
    });
    _seekRippleTimer?.cancel();
    _seekRippleTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) {
        setState(() {
          _seekRippleSide = 0;
          _seekRippleSeconds = 0;
        });
      }
    });
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    if (_locked || widget.isLive || _boostActive) return;
    _preBoostSpeed = widget.snapshot.speed;
    _hideTimer?.cancel();
    setState(() {
      _boostActive = true;
      _showControls = false;
    });
    _syncControlsNotifier();
    widget.onSetSpeed(2.0);
  }

  void _handleLongPressEnd() {
    if (!_boostActive) return;
    setState(() => _boostActive = false);
    widget.onSetSpeed(_preBoostSpeed);
    _scheduleHideControls();
  }

  void _handleVerticalDragStart(DragStartDetails details, double width) {
    if (_locked) return;
    _hudTimer?.cancel();
    _dragAccumDy = 0.0;
    final isLeft = details.localPosition.dx < width * 0.5;
    setState(() {
      _verticalHud = isLeft ? _VerticalHudMode.brightness : _VerticalHudMode.volume;
      _dragStartValue = isLeft ? _brightness : widget.snapshot.volume;
    });
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details, double height) {
    if (_locked || _verticalHud == _VerticalHudMode.none || height <= 0) return;
    _dragAccumDy -= details.primaryDelta ?? 0.0;
    final delta = _dragAccumDy / (height * 0.65);
    if (_verticalHud == _VerticalHudMode.brightness) {
      final next = (_dragStartValue + delta).clamp(0.15, 1.0);
      setState(() => _brightness = next);
    } else if (_verticalHud == _VerticalHudMode.volume) {
      final next = (_dragStartValue + delta).clamp(0.0, 1.0);
      widget.onSetVolume(next);
    }
  }

  void _handleVerticalDragEnd() {
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _verticalHud = _VerticalHudMode.none);
    });
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (_locked || widget.isLive || widget.snapshot.duration <= Duration.zero) {
      return;
    }
    _hideTimer?.cancel();
    setState(() {
      _horizontalDragging = true;
      _isScrubbing = true;
      _horizontalAccumDx = 0.0;
      _scrubStartPos = widget.snapshot.position;
      _scrubTargetPos = widget.snapshot.position;
    });
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details, double width) {
    if (!_horizontalDragging || width <= 0) return;
    _horizontalAccumDx += details.primaryDelta ?? 0.0;
    final totalMs = widget.snapshot.duration.inMilliseconds;
    // Scale sensitivity: full width swipe maps to ~min(180s, 60% of duration).
    final spanMs = (totalMs * 0.6).clamp(15000.0, 180000.0);
    final deltaMs = (_horizontalAccumDx / width) * spanMs;
    final nextMs = (_scrubStartPos.inMilliseconds + deltaMs).clamp(0.0, totalMs.toDouble());
    setState(() {
      _scrubTargetPos = Duration(milliseconds: nextMs.round());
    });
  }

  void _handleHorizontalDragEnd({required bool commit}) {
    if (!_horizontalDragging) return;
    final target = _scrubTargetPos;
    setState(() {
      _horizontalDragging = false;
      _isScrubbing = false;
    });
    if (commit) {
      widget.onSeekTo(target);
    }
    _scheduleHideControls();
  }

  void _toggleLock() {
    setState(() {
      _locked = !_locked;
      _showUnlockPill = _locked;
      if (!_locked) {
        _showControls = true;
      }
    });
    _syncControlsNotifier();
    _scheduleHideControls();
  }

  void _toggleMute() {
    if (widget.snapshot.volume > 0.01) {
      _lastNonZeroVolume = widget.snapshot.volume;
      widget.onSetVolume(0.0);
    } else {
      widget.onSetVolume(_lastNonZeroVolume > 0.05 ? _lastNonZeroVolume : 1.0);
    }
    _scheduleHideControls();
  }

  void _showSpeedPicker() {
    _hideTimer?.cancel();
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(LifeTokens.r16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              LifeTokens.s16,
              LifeTokens.s12,
              LifeTokens.s16,
              LifeTokens.s16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Playback Speed',
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: LifeTokens.s12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final speed in RevancedVideoControls.speedOptions)
                      ChoiceChip(
                        label: Text(
                          speed == 1.0 ? 'Normal (1x)' : '${_fmtSpeed(speed)}x',
                        ),
                        selected: (widget.snapshot.speed - speed).abs() < 0.02,
                        selectedColor: skin.accent,
                        backgroundColor: skin.bg2,
                        labelStyle: TextStyle(
                          color: (widget.snapshot.speed - speed).abs() < 0.02
                              ? LifeTokens.contrastOn(skin.accent)
                              : skin.fg,
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                        onSelected: (_) {
                          widget.onSetSpeed(speed);
                          Navigator.of(ctx).pop();
                          _scheduleHideControls();
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ).whenComplete(_scheduleHideControls);
  }

  String _fmtSpeed(double s) {
    if (s == s.roundToDouble()) return s.toInt().toString();
    return s.toString();
  }

  String _fmtDuration(Duration d) {
    final total = d.inSeconds.clamp(0, 86400 * 10);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final snap = widget.snapshot;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final compact = w < 520;
        final dimAlpha = (1.0 - _brightness).clamp(0.0, 0.85);
        final displayPos = _isScrubbing ? _scrubTargetPos : snap.position;
        final maxMs = snap.duration.inMilliseconds > 0 ? snap.duration.inMilliseconds : 1;
        final clampedPosMs = displayPos.inMilliseconds.clamp(0, maxMs);
        final bufferedRatio = (snap.buffered.inMilliseconds / maxMs).clamp(0.0, 1.0);
        final remaining = snap.duration > displayPos
            ? snap.duration - displayPos
            : Duration.zero;

        return Stack(
          fit: StackFit.expand,
          children: [
            // Software brightness scrim (cross-platform, zero native plugins).
            if (dimAlpha > 0.005)
              IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: dimAlpha),
                ),
              ),

            // Gesture surface beneath interactive chrome buttons.
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _handleTap,
              onDoubleTapDown: _handleDoubleTapDown,
              onDoubleTap: () => _handleDoubleTap(w),
              onLongPressStart: _handleLongPressStart,
              onLongPressEnd: (_) => _handleLongPressEnd(),
              onLongPressCancel: _handleLongPressEnd,
              onVerticalDragStart: (d) => _handleVerticalDragStart(d, w),
              onVerticalDragUpdate: (d) => _handleVerticalDragUpdate(d, h),
              onVerticalDragEnd: (_) => _handleVerticalDragEnd(),
              onVerticalDragCancel: _handleVerticalDragEnd,
              onHorizontalDragStart: _handleHorizontalDragStart,
              onHorizontalDragUpdate: (d) => _handleHorizontalDragUpdate(d, w),
              onHorizontalDragEnd: (_) => _handleHorizontalDragEnd(commit: true),
              onHorizontalDragCancel: () => _handleHorizontalDragEnd(commit: false),
              child: const SizedBox.expand(),
            ),

            // Double-tap ripple seek badge (-10s / +10s)
            if (_seekRippleSide != 0)
              Align(
                alignment:
                    _seekRippleSide < 0 ? Alignment.centerLeft : Alignment.centerRight,
                child: IgnorePointer(
                  child: Container(
                    width: (w * 0.42).clamp(110.0, 280.0),
                    height: double.infinity,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.14),
                      borderRadius: _seekRippleSide < 0
                          ? const BorderRadius.horizontal(right: Radius.circular(180))
                          : const BorderRadius.horizontal(left: Radius.circular(180)),
                    ),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _seekRippleSide < 0
                              ? Icons.fast_rewind_rounded
                              : Icons.fast_forward_rounded,
                          color: Colors.white,
                          size: 34,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${_seekRippleSide < 0 ? '-' : '+'}${_seekRippleSeconds}s',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Top floating 2x speed pill during long-press hold
            if (_boostActive)
              Positioned(
                top: 18,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '2x',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          SizedBox(width: 4),
                          Icon(Icons.fast_forward_rounded, color: Colors.white, size: 17),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // Vertical Brightness / Volume HUD pill
            if (_verticalHud != _VerticalHudMode.none)
              IgnorePointer(
                child: Align(
                  alignment: _verticalHud == _VerticalHudMode.brightness
                      ? const Alignment(0.72, 0.0)
                      : const Alignment(-0.72, 0.0),
                  child: _buildVerticalHudPill(
                    skin: skin,
                    isBrightness: _verticalHud == _VerticalHudMode.brightness,
                    value: _verticalHud == _VerticalHudMode.brightness
                        ? _brightness
                        : snap.volume,
                  ),
                ),
              ),

            // Horizontal swipe-to-seek preview chip
            if (_horizontalDragging)
              IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Text(
                      _formatSwipeSeekLabel(_scrubTargetPos, _scrubStartPos),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),

            // Center buffering spinner when controls are hidden
            if (snap.buffering && (!_showControls || _locked))
              const IgnorePointer(
                child: Center(
                  child: SizedBox(
                    width: 42,
                    height: 42,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),

            // Lock pill when controls are locked
            if (_locked && _showUnlockPill)
              Positioned(
                bottom: 26,
                left: 0,
                right: 0,
                child: Center(
                  child: FilledButton.icon(
                    key: const Key('revanced_unlock_button'),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.78),
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                    ),
                    onPressed: _toggleLock,
                    icon: const Icon(Icons.lock_rounded, size: 18),
                    label: const Text('Tap to unlock'),
                  ),
                ),
              ),

            // Full ReVanced overlay chrome (top bar, center transport, bottom seekbar)
            if (!_locked && _showControls) ...[
              // Top bar with dark gradient scrim
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.82),
                        Colors.black.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 4, 6, 14),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: 'Back',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                            onPressed: widget.onBack,
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Row(
                                  children: [
                                    if (widget.isLive) ...[
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: skin.red,
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          'LIVE',
                                          style: TextStyle(
                                            color: LifeTokens.contrastOn(skin.red),
                                            fontSize: 9,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    if (widget.uploader.isNotEmpty)
                                      Expanded(
                                        child: Text(
                                          widget.uploader,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: const Key('revanced_lock_button'),
                            tooltip: 'Lock screen',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.lock_open_rounded,
                                color: Colors.white, size: 20),
                            onPressed: _toggleLock,
                          ),
                          if (!widget.isLive)
                            InkWell(
                              key: const Key('revanced_speed_button'),
                              borderRadius: BorderRadius.circular(8),
                              onTap: _showSpeedPicker,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 7, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '${_fmtSpeed(snap.speed)}x',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          IconButton(
                            tooltip: widget.isLooping ? 'Loop on' : 'Loop off',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              widget.isLooping
                                  ? Icons.repeat_one_rounded
                                  : Icons.repeat_rounded,
                              color: widget.isLooping ? skin.red : Colors.white,
                              size: 20,
                            ),
                            onPressed: () {
                              widget.onToggleLoop();
                              _scheduleHideControls();
                            },
                          ),
                          if (!compact) ...[
                            IconButton(
                              tooltip: 'Download',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.download_rounded,
                                  color: Colors.white, size: 20),
                              onPressed: widget.onDownload,
                            ),
                            IconButton(
                              tooltip: 'Open on YouTube',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.open_in_new_rounded,
                                  color: Colors.white, size: 19),
                              onPressed: widget.onOpenExternal,
                            ),
                          ] else
                            PopupMenuButton<String>(
                              icon: const Icon(Icons.more_vert_rounded,
                                  color: Colors.white, size: 20),
                              color: skin.bg2,
                              onSelected: (value) {
                                if (value == 'download') widget.onDownload();
                                if (value == 'external') widget.onOpenExternal();
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 'download',
                                  child: Text('Download',
                                      style: TextStyle(color: skin.fg)),
                                ),
                                PopupMenuItem(
                                  value: 'external',
                                  child: Text('Open on YouTube',
                                      style: TextStyle(color: skin.fg)),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Center transport buttons
              Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.hasPrevious && widget.onPrevious != null) ...[
                      _CircleControlButton(
                        tooltip: 'Previous video',
                        icon: Icons.skip_previous_rounded,
                        size: compact ? 38 : 44,
                        iconSize: compact ? 22 : 26,
                        onPressed: widget.onPrevious!,
                      ),
                      SizedBox(width: compact ? 10 : 18),
                    ],
                    if (!widget.isLive) ...[
                      _CircleControlButton(
                        tooltip: 'Rewind 10s',
                        icon: Icons.replay_10_rounded,
                        size: compact ? 42 : 48,
                        iconSize: compact ? 24 : 28,
                        onPressed: () {
                          widget.onSeekBy(const Duration(seconds: -10));
                          _scheduleHideControls();
                        },
                      ),
                      SizedBox(width: compact ? 12 : 22),
                    ],
                    Container(
                      width: compact ? 58 : 68,
                      height: compact ? 58 : 68,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.56),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white24),
                      ),
                      child: snap.buffering
                          ? const Padding(
                              padding: EdgeInsets.all(16),
                              child: CircularProgressIndicator(
                                strokeWidth: 3,
                                color: Colors.white,
                              ),
                            )
                          : IconButton(
                              key: const Key('revanced_play_pause_button'),
                              tooltip: snap.playing ? 'Pause' : 'Play',
                              color: Colors.white,
                              iconSize: compact ? 36 : 42,
                              onPressed: () {
                                widget.onTogglePlay();
                                _scheduleHideControls();
                              },
                              icon: Icon(
                                snap.playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                            ),
                    ),
                    if (!widget.isLive) ...[
                      SizedBox(width: compact ? 12 : 22),
                      _CircleControlButton(
                        tooltip: 'Forward 10s',
                        icon: Icons.forward_10_rounded,
                        size: compact ? 42 : 48,
                        iconSize: compact ? 24 : 28,
                        onPressed: () {
                          widget.onSeekBy(const Duration(seconds: 10));
                          _scheduleHideControls();
                        },
                      ),
                    ],
                    if (widget.hasNext && widget.onNext != null) ...[
                      SizedBox(width: compact ? 10 : 18),
                      _CircleControlButton(
                        tooltip: 'Next video',
                        icon: Icons.skip_next_rounded,
                        size: compact ? 38 : 44,
                        iconSize: compact ? 22 : 26,
                        onPressed: widget.onNext!,
                      ),
                    ],
                  ],
                ),
              ),

              // Bottom seekbar + controls row with dark gradient scrim
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.85),
                        Colors.black.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 16, 10, 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!widget.isLive)
                            Stack(
                              alignment: Alignment.center,
                              children: [
                                // Buffered track overlay
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(2),
                                    child: LinearProgressIndicator(
                                      value: bufferedRatio,
                                      minHeight: 3,
                                      backgroundColor: Colors.white24,
                                      valueColor: const AlwaysStoppedAnimation<Color>(
                                        Colors.white54,
                                      ),
                                    ),
                                  ),
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    activeTrackColor: skin.red,
                                    inactiveTrackColor: Colors.transparent,
                                    thumbColor: skin.red,
                                    overlayColor: skin.red.withValues(alpha: 0.2),
                                    trackHeight: 3,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12,
                                    ),
                                  ),
                                  child: Slider(
                                    value: clampedPosMs.toDouble(),
                                    max: maxMs.toDouble(),
                                    onChangeStart: (v) {
                                      _hideTimer?.cancel();
                                      setState(() {
                                        _isScrubbing = true;
                                        _scrubTargetPos =
                                            Duration(milliseconds: v.round());
                                      });
                                    },
                                    onChanged: (v) {
                                      setState(() {
                                        _scrubTargetPos =
                                            Duration(milliseconds: v.round());
                                      });
                                    },
                                    onChangeEnd: (v) {
                                      final target =
                                          Duration(milliseconds: v.round());
                                      setState(() => _isScrubbing = false);
                                      widget.onSeekTo(target);
                                      _scheduleHideControls();
                                    },
                                  ),
                                ),
                              ],
                            ),
                          Row(
                            children: [
                              if (widget.isLive) ...[
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: skin.red,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Text(
                                  'LIVE STREAM',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ] else
                                InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () => setState(
                                      () => _showRemaining = !_showRemaining),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4, vertical: 2),
                                    child: Text(
                                      _showRemaining
                                          ? '-${_fmtDuration(remaining)} / ${_fmtDuration(snap.duration)}'
                                          : '${_fmtDuration(displayPos)} / ${_fmtDuration(snap.duration)}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              const Spacer(),
                              IconButton(
                                tooltip: snap.volume <= 0.01 ? 'Unmute' : 'Mute',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  snap.volume <= 0.01
                                      ? Icons.volume_off_rounded
                                      : (snap.volume < 0.5
                                          ? Icons.volume_down_rounded
                                          : Icons.volume_up_rounded),
                                  color: Colors.white,
                                  size: 20,
                                ),
                                onPressed: _toggleMute,
                              ),
                              if (!compact)
                                SizedBox(
                                  width: 84,
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      activeTrackColor: Colors.white,
                                      inactiveTrackColor: Colors.white24,
                                      thumbColor: Colors.white,
                                      trackHeight: 2.5,
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 5,
                                      ),
                                      overlayShape: const RoundSliderOverlayShape(
                                        overlayRadius: 10,
                                      ),
                                    ),
                                    child: Slider(
                                      value: snap.volume.clamp(0.0, 1.0),
                                      onChanged: (v) {
                                        widget.onSetVolume(v);
                                        _scheduleHideControls();
                                      },
                                    ),
                                  ),
                                ),
                              IconButton(
                                key: const Key('revanced_fit_button'),
                                tooltip: widget.fit == BoxFit.cover
                                    ? 'Fit to frame'
                                    : 'Zoom to fill',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  widget.fit == BoxFit.cover
                                      ? Icons.fit_screen_rounded
                                      : Icons.crop_free_rounded,
                                  color: Colors.white,
                                  size: 20,
                                ),
                                onPressed: () {
                                  widget.onToggleFit();
                                  _scheduleHideControls();
                                },
                              ),
                              IconButton(
                                key: const Key('revanced_fullscreen_button'),
                                tooltip: widget.isFullscreen
                                    ? 'Exit fullscreen'
                                    : 'Fullscreen',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  widget.isFullscreen
                                      ? Icons.fullscreen_exit_rounded
                                      : Icons.fullscreen_rounded,
                                  color: Colors.white,
                                  size: 22,
                                ),
                                onPressed: () {
                                  widget.onToggleFullscreen();
                                  _scheduleHideControls();
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  String _formatSwipeSeekLabel(Duration target, Duration start) {
    final diffSec = target.inSeconds - start.inSeconds;
    final sign = diffSec >= 0 ? '+' : '';
    return '${_fmtDuration(target)}  ($sign${diffSec}s)';
  }

  Widget _buildVerticalHudPill({
    required AppSkin skin,
    required bool isBrightness,
    required double value,
  }) {
    final pct = (value * 100).round().clamp(0, 100);
    return Container(
      width: 54,
      height: 154,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        children: [
          Icon(
            isBrightness
                ? (value < 0.45
                    ? Icons.brightness_low_rounded
                    : Icons.brightness_high_rounded)
                : (value <= 0.01
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded),
            color: Colors.white,
            size: 19,
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: RotatedBox(
                quarterTurns: 3,
                child: LinearProgressIndicator(
                  value: value.clamp(0.0, 1.0),
                  backgroundColor: Colors.white24,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    isBrightness ? skin.yellow : skin.red,
                  ),
                  minHeight: 6,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '$pct%',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _CircleControlButton extends StatelessWidget {
  const _CircleControlButton({
    required this.tooltip,
    required this.icon,
    required this.size,
    required this.iconSize,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final double size;
  final double iconSize;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white12),
      ),
      child: IconButton(
        tooltip: tooltip,
        color: Colors.white,
        iconSize: iconSize,
        padding: EdgeInsets.zero,
        onPressed: onPressed,
        icon: Icon(icon),
      ),
    );
  }
}
