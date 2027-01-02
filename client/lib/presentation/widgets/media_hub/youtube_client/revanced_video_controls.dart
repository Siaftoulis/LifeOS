import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../core/repositories/models/youtube_models.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import 'youtube_player_controller_adapter.dart';
import 'youtube_revanced_settings.dart';

/// Full YouTube ReVanced-style interactive video overlay for [YoutubePlayerScreen].
///
/// Features:
/// - Double-tap left/right to seek (configurable step, accumulates rapid taps)
/// - Long-press hold anywhere for temporary 2x playback speed
/// - Vertical drag on left/right adjusts brightness scrim & volume (fullscreen)
/// - Horizontal drag scrubs video position with floating chapter & delta chip
/// - SponsorBlock colored segment overlay on seekbar + manual Skip pill + Auto-Skip Undo toast
/// - Chapter markers on seekbar + live current chapter indicator
/// - Live subtitle/caption rendering + CC toggle
/// - Autoplay toggle switch, Quality chip, Settings gear, Screen lock,
///   Speed picker (0.25x–3x), Loop toggle, Fit/Fill toggle, Fullscreen & Minimize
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
    this.showTitleInTopBar = true,
    this.embedded = false,
    this.onMinimize,
    this.onSwipeDownFullscreen,
    this.onMinimizeDragUpdate,
    this.onMinimizeDragEnd,
    this.onMinimizeDragCancel,
    this.sponsorSegments = const [],
    this.activeManualSkipSegment,
    this.onManualSkipSegment,
    this.skippedToastLabel,
    this.onUndoSponsorSkip,
    this.chapters = const [],
    this.onOpenChapters,
    this.activeSubtitleText,
    this.captionsEnabled = false,
    this.hasCaptions = false,
    this.onToggleCaptions,
    this.autoplayEnabled = true,
    this.onToggleAutoplay,
    this.qualityLabel = '',
    this.onOpenQualityPicker,
    this.onOpenSettings,
    this.seekStepSeconds = 10,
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
  final bool showTitleInTopBar;
  final bool embedded;
  final VoidCallback? onMinimize;
  final VoidCallback? onSwipeDownFullscreen;
  final ValueChanged<double>? onMinimizeDragUpdate;
  final ValueChanged<double>? onMinimizeDragEnd;
  final VoidCallback? onMinimizeDragCancel;
  final List<SponsorBlockSegment> sponsorSegments;
  final SponsorBlockSegment? activeManualSkipSegment;
  final VoidCallback? onManualSkipSegment;
  final String? skippedToastLabel;
  final VoidCallback? onUndoSponsorSkip;
  final List<YoutubeChapter> chapters;
  final VoidCallback? onOpenChapters;
  final String? activeSubtitleText;
  final bool captionsEnabled;
  final bool hasCaptions;
  final VoidCallback? onToggleCaptions;
  final bool autoplayEnabled;
  final ValueChanged<bool>? onToggleAutoplay;
  final String qualityLabel;
  final VoidCallback? onOpenQualityPicker;
  final VoidCallback? onOpenSettings;
  final int seekStepSeconds;

  static const List<double> speedOptions = [
    0.25,
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];

  @override
  State<RevancedVideoControls> createState() => _RevancedVideoControlsState();
}

enum _VerticalHudMode { none, brightness, volume, exitFullscreen, minimize }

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

  // Vertical swipe gestures (brightness / volume / swipe-down exit & minimize)
  double _brightness = 1.0; // 0.15..1.0 software dim scrim
  double _lastNonZeroVolume = 1.0;
  _VerticalHudMode _verticalHud = _VerticalHudMode.none;
  double _dragStartValue = 0.0;
  double _dragAccumDy = 0.0;
  double _dragDownDy = 0.0;
  bool _exitFullscreenTriggered = false;
  Timer? _hudTimer;

  // Horizontal swipe-to-seek / slider scrubbing
  bool _isScrubbing = false;
  bool _horizontalDragging = false;
  bool _sliderMoved = false;
  Duration _scrubStartPos = Duration.zero;
  Duration _scrubTargetPos = Duration.zero;
  double _horizontalAccumDx = 0.0;

  Timer? _hideTimer;

  YoutubeRevancedSettings get _settings => YoutubeRevancedSettings.instance;

  @override
  void initState() {
    super.initState();
    _showRemaining = _settings.showRemainingTimeDefault;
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
    final hideSec = _settings.autoHideSeconds;
    if (hideSec <= 0) return; // 0 = never auto-hide
    if (widget.snapshot.playing && !_isScrubbing && !_boostActive) {
      _hideTimer = Timer(Duration(seconds: hideSec), () {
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
    if (!_settings.enableDoubleTapSeek) {
      widget.onTogglePlay();
      _scheduleHideControls();
      return;
    }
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
    final stepAbs = widget.seekStepSeconds.clamp(5, 60);
    final step = side < 0 ? -stepAbs : stepAbs;
    widget.onSeekBy(Duration(seconds: step));
    setState(() {
      if (_seekRippleSide == side) {
        _seekRippleSeconds += stepAbs;
      } else {
        _seekRippleSide = side;
        _seekRippleSeconds = stepAbs;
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
    if (_locked ||
        widget.isLive ||
        _boostActive ||
        !_settings.enableLongPressBoost) {
      return;
    }
    _preBoostSpeed = widget.snapshot.speed;
    _hideTimer?.cancel();
    setState(() {
      _boostActive = true;
      _showControls = false;
    });
    _syncControlsNotifier();
    widget.onSetSpeed(_settings.longPressBoostSpeed);
  }

  void _handleLongPressEnd() {
    if (!_boostActive) return;
    setState(() => _boostActive = false);
    widget.onSetSpeed(_preBoostSpeed);
    _scheduleHideControls();
  }

  void _handleVerticalDragStart(DragStartDetails details, double width) {
    if (_locked && _settings.ignoreSwipesWhenLocked) return;
    final dx = details.localPosition.dx;
    final inCenter = width <= 0 || (dx >= width * 0.28 && dx <= width * 0.72);
    final allowBv = (widget.isFullscreen || _settings.enablePortraitSwipes) &&
        (_settings.enableBrightnessSwipe || _settings.enableVolumeSwipe);

    if (widget.isFullscreen) {
      if ((inCenter || !allowBv) && widget.onSwipeDownFullscreen != null) {
        _dragDownDy = 0.0;
        _exitFullscreenTriggered = false;
        _verticalHud = _VerticalHudMode.exitFullscreen;
        return;
      }
      if (!allowBv) return;
      final isLeft = dx < width * 0.5;
      if ((isLeft && !_settings.enableBrightnessSwipe) ||
          (!isLeft && !_settings.enableVolumeSwipe)) {
        if (widget.onSwipeDownFullscreen != null) {
          _dragDownDy = 0.0;
          _exitFullscreenTriggered = false;
          _verticalHud = _VerticalHudMode.exitFullscreen;
        }
        return;
      }
      _hudTimer?.cancel();
      _dragAccumDy = 0.0;
      setState(() {
        _verticalHud =
            isLeft ? _VerticalHudMode.brightness : _VerticalHudMode.volume;
        _dragStartValue = isLeft ? _brightness : widget.snapshot.volume;
      });
      return;
    }

    // Portrait mode: side edges (when portrait swipes enabled) adjust brightness/volume;
    // center zone (or everywhere when portrait swipes off) drags down to minimize.
    final canMinimize = widget.onMinimizeDragUpdate != null ||
        widget.onMinimizeDragEnd != null;
    if (allowBv && !inCenter) {
      final isLeft = dx < width * 0.5;
      final sideEnabled = isLeft
          ? _settings.enableBrightnessSwipe
          : _settings.enableVolumeSwipe;
      if (sideEnabled) {
        _hudTimer?.cancel();
        _dragAccumDy = 0.0;
        setState(() {
          _verticalHud =
              isLeft ? _VerticalHudMode.brightness : _VerticalHudMode.volume;
          _dragStartValue = isLeft ? _brightness : widget.snapshot.volume;
        });
        return;
      }
    }
    if (canMinimize) {
      _dragDownDy = 0.0;
      _verticalHud = _VerticalHudMode.minimize;
    }
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details, double height) {
    if ((_locked && _settings.ignoreSwipesWhenLocked) ||
        _verticalHud == _VerticalHudMode.none ||
        height <= 0) {
      return;
    }
    final dy = details.primaryDelta ?? 0.0;
    if (_verticalHud == _VerticalHudMode.exitFullscreen) {
      _dragDownDy += dy;
      if (!_exitFullscreenTriggered && _dragDownDy > 72) {
        _exitFullscreenTriggered = true;
        _verticalHud = _VerticalHudMode.none;
        widget.onSwipeDownFullscreen?.call();
      }
      return;
    }
    if (_verticalHud == _VerticalHudMode.minimize) {
      _dragDownDy += dy;
      widget.onMinimizeDragUpdate?.call(dy);
      return;
    }
    _dragAccumDy -= dy;
    final sens = _settings.swipeSensitivity.clamp(0.5, 2.0);
    final delta = (_dragAccumDy / (height * 0.65)) * sens;
    if (_verticalHud == _VerticalHudMode.brightness) {
      final next = (_dragStartValue + delta).clamp(0.15, 1.0);
      setState(() => _brightness = next);
    } else if (_verticalHud == _VerticalHudMode.volume) {
      final next = (_dragStartValue + delta).clamp(0.0, 1.0);
      widget.onSetVolume(next);
    }
  }

  void _handleVerticalDragEnd(DragEndDetails? details) {
    if (_verticalHud == _VerticalHudMode.exitFullscreen) {
      final vy = details?.primaryVelocity ?? 0.0;
      if (!_exitFullscreenTriggered && (vy > 480 || _dragDownDy > 56)) {
        widget.onSwipeDownFullscreen?.call();
      }
      _verticalHud = _VerticalHudMode.none;
      _dragDownDy = 0.0;
      return;
    }
    if (_verticalHud == _VerticalHudMode.minimize) {
      if (details == null) {
        widget.onMinimizeDragCancel?.call();
      } else {
        widget.onMinimizeDragEnd?.call(details.primaryVelocity ?? 0.0);
      }
      _verticalHud = _VerticalHudMode.none;
      _dragDownDy = 0.0;
      return;
    }
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _verticalHud = _VerticalHudMode.none);
    });
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (!_settings.enableHorizontalSeekSwipe) return;
    if ((_locked && _settings.ignoreSwipesWhenLocked) ||
        widget.isLive ||
        widget.snapshot.duration <= Duration.zero) {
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
    final spanMs = (totalMs * 0.6).clamp(15000.0, 180000.0);
    final sens = _settings.swipeSensitivity.clamp(0.5, 2.0);
    final deltaMs = (_horizontalAccumDx / width) * spanMs * sens;
    final nextMs =
        (_scrubStartPos.inMilliseconds + deltaMs).clamp(0.0, totalMs.toDouble());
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
    final speedChoices = _settings.availableSpeedOptions;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _settings.amoledBlack ? const Color(0xFF0E0E0E) : skin.bg1,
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
                    for (final speed in speedChoices)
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

  YoutubeChapter? _currentChapterFor(Duration pos) {
    if (widget.chapters.isEmpty) return null;
    final sec = pos.inSeconds;
    YoutubeChapter? active;
    for (final ch in widget.chapters) {
      if (ch.startSec <= sec) {
        active = ch;
      } else {
        break;
      }
    }
    return active;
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

    return ListenableBuilder(
      listenable: YoutubeRevancedSettings.instance,
      builder: (context, _) {
        final s = _settings;
        final barColor = s.seekbarColor(skin.red, skin.accent);
        final canSwipeBv = (widget.isFullscreen || s.enablePortraitSwipes) &&
            (s.enableBrightnessSwipe || s.enableVolumeSwipe);
        final canSwipeExitFs =
            widget.isFullscreen && widget.onSwipeDownFullscreen != null;
        final canDragMinimize = !widget.isFullscreen &&
            (widget.onMinimizeDragUpdate != null ||
                widget.onMinimizeDragEnd != null);
        final allowVerticalSwipes =
            canSwipeBv || canSwipeExitFs || canDragMinimize;

        return LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;
            final compact = w < 520 ||
                h < 260 ||
                (widget.isFullscreen && s.compactFullscreenControls);
            final dimAlpha = (1.0 - _brightness).clamp(0.0, 0.85);
            final displayPos = _isScrubbing ? _scrubTargetPos : snap.position;
            final maxMs = snap.duration.inMilliseconds > 0
                ? snap.duration.inMilliseconds
                : 1;
            final clampedPosMs = displayPos.inMilliseconds.clamp(0, maxMs);
            final bufferedRatio = s.hideBufferedBar
                ? 0.0
                : (snap.buffered.inMilliseconds / maxMs).clamp(0.0, 1.0);
            final remaining = snap.duration > displayPos
                ? snap.duration - displayPos
                : Duration.zero;
            final activeChapter = _currentChapterFor(displayPos);
            final subtitleText = widget.activeSubtitleText?.trim() ?? '';
            final ovAlpha = s.playerOverlayOpacity.clamp(0.2, 0.95);
            final hideBtnBg = s.hidePlayerButtonBg;

            return Stack(
              fit: StackFit.expand,
              children: [
                // Software brightness scrim (cross-platform).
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
                  onVerticalDragStart: allowVerticalSwipes
                      ? (d) => _handleVerticalDragStart(d, w)
                      : null,
                  onVerticalDragUpdate: allowVerticalSwipes
                      ? (d) => _handleVerticalDragUpdate(d, h)
                      : null,
                  onVerticalDragEnd: allowVerticalSwipes
                      ? (d) => _handleVerticalDragEnd(d)
                      : null,
                  onVerticalDragCancel: allowVerticalSwipes
                      ? () => _handleVerticalDragEnd(null)
                      : null,
                  onHorizontalDragStart: _handleHorizontalDragStart,
                  onHorizontalDragUpdate: (d) =>
                      _handleHorizontalDragUpdate(d, w),
                  onHorizontalDragEnd: (_) =>
                      _handleHorizontalDragEnd(commit: true),
                  onHorizontalDragCancel: () =>
                      _handleHorizontalDragEnd(commit: false),
                  child: const SizedBox.expand(),
                ),

                // Live Captions / Subtitles overlay
                if (widget.captionsEnabled && subtitleText.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: (_showControls && !_locked)
                        ? (compact ? 64 : 78)
                        : (compact ? 14 : 24),
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.black
                                .withValues(alpha: s.captionBgOpacity),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            subtitleText,
                            textAlign: TextAlign.center,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: s.captionColor,
                              fontSize: (compact ? 12.5 : 15.0) *
                                  s.captionFontScale.clamp(0.8, 1.6),
                              fontWeight: FontWeight.w500,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // Double-tap ripple seek badge
                if (_seekRippleSide != 0)
                  Align(
                    alignment: _seekRippleSide < 0
                        ? Alignment.centerLeft
                        : Alignment.centerRight,
                    child: IgnorePointer(
                      child: Container(
                        width: (w * 0.42).clamp(110.0, 280.0),
                        height: double.infinity,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          borderRadius: _seekRippleSide < 0
                              ? const BorderRadius.horizontal(
                                  right: Radius.circular(180))
                              : const BorderRadius.horizontal(
                                  left: Radius.circular(180)),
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
                              size: compact ? 28 : 34,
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

                // Top floating boost speed pill during long-press hold
                if (_boostActive)
                  Positioned(
                    top: 14,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${_fmtSpeed(s.longPressBoostSpeed)}x',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(Icons.fast_forward_rounded,
                                  color: Colors.white, size: 17),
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
                        isBrightness:
                            _verticalHud == _VerticalHudMode.brightness,
                        value: _verticalHud == _VerticalHudMode.brightness
                            ? _brightness
                            : snap.volume,
                      ),
                    ),
                  ),

                // Horizontal swipe-to-seek preview chip (with chapter title if present)
                if (_horizontalDragging)
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.82),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _formatSwipeSeekLabel(
                                  _scrubTargetPos, _scrubStartPos),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (activeChapter != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                activeChapter.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),

                // SponsorBlock Manual Skip floating pill
                if (widget.activeManualSkipSegment != null &&
                    widget.onManualSkipSegment != null &&
                    !_locked)
                  Positioned(
                    right: 12,
                    bottom: _showControls ? (compact ? 62 : 76) : 14,
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: const Key('revanced_sb_skip_button'),
                        borderRadius: BorderRadius.circular(20),
                        onTap: widget.onManualSkipSegment,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.84),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: YoutubeRevancedSettings.colorForCategory(
                                widget.activeManualSkipSegment!.category,
                              ),
                              width: 1.5,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.skip_next_rounded,
                                color: YoutubeRevancedSettings.colorForCategory(
                                  widget.activeManualSkipSegment!.category,
                                ),
                                size: 18,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Skip ${widget.activeManualSkipSegment!.displayName}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // SponsorBlock Auto-Skipped Toast with Undo
                if (s.sbShowSkipToast &&
                    widget.skippedToastLabel != null &&
                    widget.skippedToastLabel!.isNotEmpty &&
                    !_locked)
                  Positioned(
                    left: 12,
                    bottom: _showControls ? (compact ? 62 : 76) : 14,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.84),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0xFF00D400)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.shield_rounded,
                              color: Color(0xFF00D400), size: 15),
                          const SizedBox(width: 6),
                          Text(
                            widget.skippedToastLabel!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (widget.onUndoSponsorSkip != null) ...[
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: widget.onUndoSponsorSkip,
                              child: Text(
                                'UNDO',
                                style: TextStyle(
                                  color: skin.accent,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                // Center buffering spinner when controls are hidden
                if (snap.buffering && (!_showControls || _locked))
                  const IgnorePointer(
                    child: Center(
                      child: SizedBox(
                        width: 40,
                        height: 40,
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
                    bottom: 20,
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
                            Colors.black.withValues(alpha: ovAlpha),
                            Colors.black.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                      child: SafeArea(
                        top: !widget.embedded,
                        bottom: false,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                              4, widget.embedded ? 2 : 4, 6, compact ? 8 : 14),
                          child: Row(
                            children: [
                              if (widget.onMinimize != null &&
                                  !widget.isFullscreen &&
                                  !s.hideMinimizeButton)
                                IconButton(
                                  key: const Key('revanced_minimize_button'),
                                  tooltip: 'Minimize to mini-player',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    color: Colors.white,
                                    size: 26,
                                  ),
                                  onPressed: widget.onMinimize,
                                )
                              else
                                IconButton(
                                  tooltip: 'Back',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.arrow_back_rounded,
                                      color: Colors.white),
                                  onPressed: widget.onBack,
                                ),
                              Expanded(
                                child: widget.showTitleInTopBar
                                    ? Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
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
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 5,
                                                      vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: skin.red,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            4),
                                                  ),
                                                  child: Text(
                                                    'LIVE',
                                                    style: TextStyle(
                                                      color:
                                                          LifeTokens.contrastOn(
                                                              skin.red),
                                                      fontSize: 9,
                                                      fontWeight:
                                                          FontWeight.w800,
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
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      color: Colors.white70,
                                                      fontSize: 11.5,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ],
                                      )
                                    : const SizedBox.shrink(),
                              ),
                              // Autoplay mini pill (authentic YouTube switch!)
                              if (widget.onToggleAutoplay != null &&
                                  !widget.isLive &&
                                  !s.hideAutoplayToggle)
                                Tooltip(
                                  message: widget.autoplayEnabled
                                      ? 'Autoplay is on'
                                      : 'Autoplay is off',
                                  child: GestureDetector(
                                    onTap: () {
                                      widget.onToggleAutoplay!(
                                          !widget.autoplayEnabled);
                                      _scheduleHideControls();
                                    },
                                    child: Container(
                                      margin: const EdgeInsets.symmetric(
                                          horizontal: 4),
                                      width: 34,
                                      height: 18,
                                      padding: const EdgeInsets.all(2),
                                      decoration: BoxDecoration(
                                        color: widget.autoplayEnabled
                                            ? Colors.white
                                                .withValues(alpha: 0.35)
                                            : Colors.white
                                                .withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: AnimatedAlign(
                                        duration:
                                            const Duration(milliseconds: 160),
                                        alignment: widget.autoplayEnabled
                                            ? Alignment.centerRight
                                            : Alignment.centerLeft,
                                        child: Container(
                                          width: 14,
                                          height: 14,
                                          decoration: const BoxDecoration(
                                            color: Colors.white,
                                            shape: BoxShape.circle,
                                          ),
                                          child: Icon(
                                            widget.autoplayEnabled
                                                ? Icons.play_arrow_rounded
                                                : Icons.pause_rounded,
                                            size: 11,
                                            color: Colors.black,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              // Captions CC toggle
                              if (widget.hasCaptions &&
                                  widget.onToggleCaptions != null &&
                                  !s.hideCaptionsButton)
                                IconButton(
                                  key: const Key('revanced_captions_button'),
                                  tooltip: widget.captionsEnabled
                                      ? 'Captions on'
                                      : 'Captions off',
                                  visualDensity: VisualDensity.compact,
                                  icon: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        widget.captionsEnabled
                                            ? Icons.closed_caption_rounded
                                            : Icons.closed_caption_off_rounded,
                                        color: Colors.white,
                                        size: 20,
                                      ),
                                      if (widget.captionsEnabled)
                                        Container(
                                          width: 14,
                                          height: 2,
                                          color: barColor,
                                        ),
                                    ],
                                  ),
                                  onPressed: () {
                                    widget.onToggleCaptions!();
                                    _scheduleHideControls();
                                  },
                                ),
                              // Quality pill
                              if (widget.qualityLabel.isNotEmpty &&
                                  widget.onOpenQualityPicker != null &&
                                  !compact &&
                                  !s.hideQualityButton)
                                InkWell(
                                  key: const Key('revanced_quality_button'),
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () {
                                    _hideTimer?.cancel();
                                    widget.onOpenQualityPicker!();
                                  },
                                  child: Container(
                                    margin: const EdgeInsets.only(right: 4),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 7, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: hideBtnBg
                                          ? Colors.transparent
                                          : Colors.white
                                              .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      widget.qualityLabel,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              if (!s.hideLockButton)
                                IconButton(
                                  key: const Key('revanced_lock_button'),
                                  tooltip: 'Lock screen',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.lock_open_rounded,
                                      color: Colors.white, size: 19),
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
                                      color: hideBtnBg
                                          ? Colors.transparent
                                          : Colors.white
                                              .withValues(alpha: 0.14),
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
                              if (!compact && !s.hideLoopButton)
                                IconButton(
                                  tooltip:
                                      widget.isLooping ? 'Loop on' : 'Loop off',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    widget.isLooping
                                        ? Icons.repeat_one_rounded
                                        : Icons.repeat_rounded,
                                    color: widget.isLooping
                                        ? barColor
                                        : Colors.white,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    widget.onToggleLoop();
                                    _scheduleHideControls();
                                  },
                                ),
                              if (widget.onOpenSettings != null &&
                                  !s.hideSettingsButton)
                                IconButton(
                                  key: const Key('revanced_settings_button'),
                                  tooltip: 'Player settings',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.settings_rounded,
                                      color: Colors.white, size: 20),
                                  onPressed: () {
                                    _hideTimer?.cancel();
                                    widget.onOpenSettings!();
                                  },
                                )
                              else if (widget.onOpenSettings == null &&
                                  !compact) ...[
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
                              ],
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
                        if (!s.hidePrevNextButtons &&
                            widget.hasPrevious &&
                            widget.onPrevious != null) ...[
                          _CircleControlButton(
                            tooltip: 'Previous video',
                            icon: Icons.skip_previous_rounded,
                            size: compact ? 36 : 44,
                            iconSize: compact ? 20 : 26,
                            transparentBg: hideBtnBg,
                            onPressed: widget.onPrevious!,
                          ),
                          SizedBox(width: compact ? 10 : 18),
                        ],
                        if (!widget.isLive) ...[
                          _CircleControlButton(
                            tooltip: 'Rewind ${widget.seekStepSeconds}s',
                            icon: Icons.replay_10_rounded,
                            size: compact ? 40 : 48,
                            iconSize: compact ? 22 : 28,
                            transparentBg: hideBtnBg,
                            onPressed: () {
                              widget.onSeekBy(
                                  Duration(seconds: -widget.seekStepSeconds));
                              _scheduleHideControls();
                            },
                          ),
                          SizedBox(width: compact ? 12 : 22),
                        ],
                        Container(
                          width: compact ? 52 : 66,
                          height: compact ? 52 : 66,
                          decoration: BoxDecoration(
                            color: hideBtnBg
                                ? Colors.transparent
                                : Colors.black.withValues(alpha: 0.56),
                            shape: BoxShape.circle,
                            border: hideBtnBg
                                ? null
                                : Border.all(color: Colors.white24),
                          ),
                          child: snap.buffering
                              ? const Padding(
                                  padding: EdgeInsets.all(14),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                    color: Colors.white,
                                  ),
                                )
                              : IconButton(
                                  key: const Key('revanced_play_pause_button'),
                                  tooltip: snap.playing ? 'Pause' : 'Play',
                                  color: Colors.white,
                                  iconSize: compact ? 32 : 40,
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
                            tooltip: 'Forward ${widget.seekStepSeconds}s',
                            icon: Icons.forward_10_rounded,
                            size: compact ? 40 : 48,
                            iconSize: compact ? 22 : 28,
                            transparentBg: hideBtnBg,
                            onPressed: () {
                              widget.onSeekBy(
                                  Duration(seconds: widget.seekStepSeconds));
                              _scheduleHideControls();
                            },
                          ),
                        ],
                        if (!s.hidePrevNextButtons &&
                            widget.hasNext &&
                            widget.onNext != null) ...[
                          SizedBox(width: compact ? 10 : 18),
                          _CircleControlButton(
                            tooltip: 'Next video',
                            icon: Icons.skip_next_rounded,
                            size: compact ? 36 : 44,
                            iconSize: compact ? 20 : 26,
                            transparentBg: hideBtnBg,
                            onPressed: widget.onNext!,
                          ),
                        ],
                      ],
                    ),
                  ),

                  // Bottom seekbar + SponsorBlock colored spans + Chapters + controls row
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
                            Colors.black
                                .withValues(alpha: (ovAlpha + 0.05).clamp(0.25, 0.95)),
                            Colors.black.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                      child: SafeArea(
                        top: false,
                        bottom: !widget.embedded,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                              10, compact ? 8 : 14, 8, compact ? 2 : 6),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!widget.isLive)
                                SizedBox(
                                  height: 24,
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      // Buffered track + SponsorBlock segment markers + chapter ticks
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10),
                                        child: SizedBox(
                                          height: 4,
                                          width: double.infinity,
                                          child: CustomPaint(
                                            painter: _SeekbarDecorationsPainter(
                                              bufferedRatio: bufferedRatio,
                                              durationSec: snap
                                                      .duration.inMilliseconds /
                                                  1000.0,
                                              sponsorSegments:
                                                  s.showSponsorSegmentsOnSeekbar
                                                      ? widget.sponsorSegments
                                                      : const [],
                                              chapters: s.showChapterMarkers
                                                  ? widget.chapters
                                                  : const [],
                                            ),
                                          ),
                                        ),
                                      ),
                                      SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          activeTrackColor: barColor,
                                          inactiveTrackColor:
                                              Colors.transparent,
                                          thumbColor: barColor,
                                          overlayColor:
                                              barColor.withValues(alpha: 0.2),
                                          trackHeight: 3,
                                          thumbShape:
                                              const RoundSliderThumbShape(
                                            enabledThumbRadius: 6,
                                          ),
                                          overlayShape:
                                              const RoundSliderOverlayShape(
                                            overlayRadius: 11,
                                          ),
                                        ),
                                        child: Slider(
                                          value: clampedPosMs.toDouble(),
                                          max: maxMs.toDouble(),
                                          onChangeStart: (v) {
                                            _hideTimer?.cancel();
                                            setState(() {
                                              _isScrubbing = true;
                                              _sliderMoved = false;
                                              _scrubStartPos = snap.position;
                                              _scrubTargetPos = Duration(
                                                  milliseconds: v.round());
                                            });
                                          },
                                          onChanged: (v) {
                                            final next = Duration(
                                                milliseconds: v.round());
                                            final moved = (next - _scrubTargetPos)
                                                    .inMilliseconds
                                                    .abs() >
                                                250;
                                            setState(() {
                                              if (moved) _sliderMoved = true;
                                              _scrubTargetPos = next;
                                            });
                                          },
                                          onChangeEnd: (v) {
                                            final target = Duration(
                                                milliseconds: v.round());
                                            final shouldSeek =
                                                s.seekbarTapToSeek ||
                                                    _sliderMoved;
                                            setState(() {
                                              _isScrubbing = false;
                                              _sliderMoved = false;
                                            });
                                            if (shouldSeek) {
                                              widget.onSeekTo(target);
                                            }
                                            _scheduleHideControls();
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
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
                                      'LIVE',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ] else
                                    InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => setState(() =>
                                          _showRemaining = !_showRemaining),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 4, vertical: 2),
                                        child: Text(
                                          _showRemaining
                                              ? '-${_fmtDuration(remaining)} / ${_fmtDuration(snap.duration)}'
                                              : '${_fmtDuration(displayPos)} / ${_fmtDuration(snap.duration)}',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            fontFeatures: [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  // Current chapter chip
                                  if (s.showCurrentChapterInBar &&
                                      !(widget.isFullscreen &&
                                          s.hideFullscreenPanelsButton) &&
                                      activeChapter != null &&
                                      !widget.isLive) ...[
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(6),
                                        onTap: widget.onOpenChapters,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 4, vertical: 2),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Text('· ',
                                                  style: TextStyle(
                                                      color: Colors.white54,
                                                      fontSize: 11.5)),
                                              Flexible(
                                                child: Text(
                                                  activeChapter.title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                              const Icon(
                                                Icons.chevron_right_rounded,
                                                color: Colors.white70,
                                                size: 15,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ] else
                                    const Spacer(),
                                  IconButton(
                                    tooltip:
                                        snap.volume <= 0.01 ? 'Unmute' : 'Mute',
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(
                                      snap.volume <= 0.01
                                          ? Icons.volume_off_rounded
                                          : (snap.volume < 0.5
                                              ? Icons.volume_down_rounded
                                              : Icons.volume_up_rounded),
                                      color: Colors.white,
                                      size: 19,
                                    ),
                                    onPressed: _toggleMute,
                                  ),
                                  if (!compact)
                                    SizedBox(
                                      width: 78,
                                      child: SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          activeTrackColor: Colors.white,
                                          inactiveTrackColor: Colors.white24,
                                          thumbColor: Colors.white,
                                          trackHeight: 2.5,
                                          thumbShape:
                                              const RoundSliderThumbShape(
                                            enabledThumbRadius: 5,
                                          ),
                                          overlayShape:
                                              const RoundSliderOverlayShape(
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
                                      size: 19,
                                    ),
                                    onPressed: () {
                                      widget.onToggleFit();
                                      _scheduleHideControls();
                                    },
                                  ),
                                  IconButton(
                                    key:
                                        const Key('revanced_fullscreen_button'),
                                    tooltip: widget.isFullscreen
                                        ? 'Exit fullscreen'
                                        : 'Fullscreen',
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(
                                      widget.isFullscreen
                                          ? Icons.fullscreen_exit_rounded
                                          : Icons.fullscreen_rounded,
                                      color: Colors.white,
                                      size: 21,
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

class _SeekbarDecorationsPainter extends CustomPainter {
  const _SeekbarDecorationsPainter({
    required this.bufferedRatio,
    required this.durationSec,
    required this.sponsorSegments,
    required this.chapters,
  });

  final double bufferedRatio;
  final double durationSec;
  final List<SponsorBlockSegment> sponsorSegments;
  final List<YoutubeChapter> chapters;

  @override
  void paint(Canvas canvas, Size size) {
    final trackR = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0.5, size.width, size.height - 1),
      const Radius.circular(2),
    );
    canvas.drawRRect(trackR, Paint()..color = Colors.white24);

    if (bufferedRatio > 0) {
      final bufR = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0.5, size.width * bufferedRatio.clamp(0.0, 1.0),
            size.height - 1),
        const Radius.circular(2),
      );
      canvas.drawRRect(bufR, Paint()..color = Colors.white54);
    }

    if (durationSec > 0) {
      // SponsorBlock colored segment spans
      for (final seg in sponsorSegments) {
        final s = (seg.start / durationSec).clamp(0.0, 1.0);
        final e = (seg.end / durationSec).clamp(0.0, 1.0);
        if (e <= s) continue;
        final rect = Rect.fromLTWH(
          size.width * s,
          0,
          (size.width * (e - s)).clamp(3.0, size.width),
          size.height,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)),
          Paint()
            ..color = YoutubeRevancedSettings.colorForCategory(seg.category)
                .withValues(alpha: 0.92),
        );
      }

      // Chapter divider notches
      if (chapters.length > 1) {
        final notchPaint = Paint()..color = Colors.black.withValues(alpha: 0.85);
        for (var i = 1; i < chapters.length; i++) {
          final frac = (chapters[i].startSec / durationSec).clamp(0.0, 1.0);
          canvas.drawRect(
            Rect.fromLTWH(size.width * frac - 0.75, 0, 1.5, size.height),
            notchPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SeekbarDecorationsPainter old) {
    return old.bufferedRatio != bufferedRatio ||
        old.durationSec != durationSec ||
        old.sponsorSegments.length != sponsorSegments.length ||
        old.chapters.length != chapters.length;
  }
}

class _CircleControlButton extends StatelessWidget {
  const _CircleControlButton({
    required this.tooltip,
    required this.icon,
    required this.size,
    required this.iconSize,
    required this.onPressed,
    this.transparentBg = false,
  });

  final String tooltip;
  final IconData icon;
  final double size;
  final double iconSize;
  final VoidCallback onPressed;
  final bool transparentBg;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: transparentBg
            ? Colors.transparent
            : Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
        border: transparentBg ? null : Border.all(color: Colors.white12),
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
