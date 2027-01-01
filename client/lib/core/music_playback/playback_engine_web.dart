import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../audio_dsp_service.dart';
import 'automix_planner.dart';
import 'playback_models.dart';

/// Web audio engine backed by a single, ultra-responsive just_audio_web player.
///
/// Prevents concurrent HTML5 audio element buffer collisions, eliminating ghost
/// audio replay, needle-sticking, and sluggish transport controls in web browsers.
class PlaybackEngine {
  AudioPlayer? _player;
  bool _disposed = false;
  double _masterVolume = 1.0;
  bool _repeatOne = false;
  int _setUrlGen = 0;
  int _seekGen = 0;
  bool _seekInFlight = false;
  Duration? _queuedSeekPosition;

  void Function(AudioPlayer)? onPlayerChanged;
  bool Function()? shouldAutoPlay;
  void Function(bool isCrossfading)? onCrossfadeChanged;
  void Function(double progress)? onCrossfadeProgress;
  void Function(
    DjIsolatorState outgoingIso,
    DjIsolatorState incomingIso,
    double gainOut,
    double gainIn,
  )? onMixerTelemetry;

  bool get isAvailable => !_disposed;
  bool get isCrossfading => false;
  double get crossfadeProgress => 0.0;
  double get masterVolume => _masterVolume;
  bool get repeatOne => _repeatOne;
  AudioPlayer? get player => _player;

  /// True for benign load cancellations raised by `just_audio` when a newer
  /// track supersedes an in-flight `setUrl()` call.
  static bool isInterruptedLoadError(Object error) {
    if (error is PlayerInterruptedException) return true;
    final lower = error.toString().toLowerCase();
    return lower.contains('loading interrupted') ||
        lower.contains('playerinterruptedexception');
  }

  /// Lazily creates the single dedicated web player instance.
  Future<void> init({bool withPipeline = false}) async {
    if (_disposed) return;
    if (_player != null) return;
    try {
      _player = AudioPlayer();
      await _player!.setVolume(_masterVolume);
      await _player!.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off);
    } catch (e) {
      debugPrint('PlaybackEngine (web) init error: $e');
      return;
    }
    AudioDspService.instance.attachPlayer(_player!);
    onPlayerChanged?.call(_player!);
  }

  /// Immediately silences active audio during a track switch without awaiting
  /// teardown so rapid skips never bleed old audio or stall.
  void silenceActiveForSwitch() {
    _setUrlGen++;
    _seekGen++;
    _queuedSeekPosition = null;
    final p = _player;
    if (p != null && p.playing) {
      unawaited(p.pause().catchError((_) {}));
    }
  }

  /// Immediately silences any active stream and binds the new stream URL.
  Future<void> setUrl(
    String url, {
    bool autoPlay = false,
    Duration timeout = const Duration(seconds: 15),
    Map<String, String>? headers,
    Duration? initialPosition,
  }) async {
    if (_player == null) await init();
    final p = _player;
    if (p == null) return;

    final gen = ++_setUrlGen;
    _seekGen++;
    _queuedSeekPosition = null;

    // Hard stop any ongoing playback to guarantee no buffer collision in browser
    try {
      await p.stop().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
    if (gen != _setUrlGen || _disposed) return;

    debugPrint('PlaybackEngine (web) setUrl: $url');
    try {
      await p.setVolume(_masterVolume);
      await p.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off);
      if (gen != _setUrlGen || _disposed) return;
      await p.setUrl(url, initialPosition: initialPosition).timeout(timeout);
      if (gen != _setUrlGen || _disposed) return;
      if (autoPlay && (shouldAutoPlay?.call() ?? true)) {
        unawaited(p.play().catchError((e) => debugPrint('PlaybackEngine (web) play error: $e')));
      }
    } catch (e) {
      if (gen != _setUrlGen || _disposed || isInterruptedLoadError(e)) {
        debugPrint('PlaybackEngine (web) setUrl superseded/interrupted: $e');
        rethrow;
      }
      debugPrint('PlaybackEngine (web) setUrl error: $e');
      unawaited(p.stop().catchError((_) {}));
      rethrow;
    }
  }

  String? get preloadedUrl => null;
  String? get preloadedTrackId => null;
  bool isStandbyReadyFor(String url) => false;
  bool isStandbyReadyForTrack(String trackId) => false;
  Future<bool> switchToStandbyIfPreloaded(String url, {String? trackId}) async => false;

  Future<bool> preloadStandby(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    Map<String, String>? headers,
    String? trackId,
    int initialSeekMs = 0,
  }) async {
    // No-op on web to prevent dual HTML5 audio element lockups
    return false;
  }

  Future<void> updateStandbyCue(String trackId, int initialSeekMs) async {}

  void cancelCrossfade() {}

  Future<bool> startCrossfade({
    required Duration duration,
    PlaybackTransitionMode mode = PlaybackTransitionMode.smooth,
    String? expectedUrl,
    String? expectedTrackId,
    AutomixPlan? plan,
    VoidCallback? onSwapped,
  }) async {
    return false;
  }

  Future<void> setMasterVolume(double vol) async {
    _masterVolume = vol.clamp(0.0, 1.0);
    await _player?.setVolume(_masterVolume);
  }

  Future<void> play() async {
    final p = _player;
    if (p == null) return;
    unawaited(p.play().catchError((e) => debugPrint('PlaybackEngine (web) play error: $e')));
  }

  Future<void> pause() async {
    _setUrlGen++;
    final p = _player;
    if (p == null) return;
    try {
      await p.pause().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
  }

  Future<void> stop() async {
    _setUrlGen++;
    _seekGen++;
    _queuedSeekPosition = null;
    final p = _player;
    if (p == null) return;
    try {
      await p.stop().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
  }

  Future<void> seek(Duration position) async {
    if (_disposed) return;
    final p = _player;
    if (p == null) return;
    final myGen = ++_seekGen;
    _queuedSeekPosition = position;
    if (_seekInFlight) return;
    _seekInFlight = true;
    try {
      while (!_disposed) {
        final next = _queuedSeekPosition;
        final targetGen = _seekGen;
        if (next == null) break;
        _queuedSeekPosition = null;
        final active = _player;
        if (active == null) break;
        try {
          await active.seek(next).timeout(const Duration(seconds: 5));
        } catch (e) {
          if (targetGen == _seekGen && !isInterruptedLoadError(e)) {
            debugPrint('PlaybackEngine (web) seek error: $e');
            if (myGen == _seekGen) rethrow;
          }
        }
        if (_queuedSeekPosition == null && targetGen == _seekGen) break;
      }
    } finally {
      _seekInFlight = false;
    }
  }

  Future<void> setRepeatOne(bool one) async {
    _repeatOne = one;
    final p = _player;
    if (p == null) return;
    await p.setLoopMode(one ? LoopMode.one : LoopMode.off);
  }

  void dispose() async {
    _disposed = true;
    final p = _player;
    _player = null;
    if (p != null) {
      try {
        await p.stop();
      } catch (_) {}
      try {
        await p.dispose();
      } catch (_) {}
    }
  }
}