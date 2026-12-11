import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../../api_client.dart';
import '../audio_dsp_service.dart';

/// Native audio engine backed by just_audio with Dual-Player DJ Crossfading.
///
/// - Windows / Linux / macOS: just_audio_media_kit (mpv / AVFoundation)
/// - Android: ExoPlayer with a 10-band EQ AudioPipeline
/// - iOS: just_audio Apple platform
///
/// Supports studio-grade Equal-Power DJ crossfading and 0ms gapless transitions.
class PlaybackEngine {
  AudioPlayer? _playerA;
  AudioPlayer? _playerB;
  bool _activeIsA = true;
  bool _disposed = false;

  double _masterVolume = 1.0;
  bool _repeatOne = false;
  bool _isCrossfading = false;
  Timer? _crossfadeTimer;
  int _crossfadeGen = 0;
  int _preloadGen = 0;

  String? _preloadedUrl;
  String? get preloadedUrl => _preloadedUrl;
  bool get repeatOne => _repeatOne;

  /// True only when the standby player has confirmed a loaded, playable source
  /// matching [url].
  bool isStandbyReadyFor(String url) {
    final sb = standbyPlayer;
    if (sb == null || _preloadedUrl != url) return false;
    final ps = sb.processingState;
    return sb.audioSource != null &&
        (ps == ProcessingState.ready || ps == ProcessingState.buffering);
  }

  void Function(AudioPlayer)? onPlayerChanged;
  void Function(bool isCrossfading)? onCrossfadeChanged;

  bool get isAvailable => !kIsWeb && !_disposed;
  bool get isCrossfading => _isCrossfading;
  double get masterVolume => _masterVolume;

  AudioPlayer? get activePlayer => _activeIsA ? _playerA : _playerB;
  AudioPlayer? get standbyPlayer => _activeIsA ? _playerB : _playerA;
  AudioPlayer? get player => activePlayer;

  Future<AudioPlayer> _createPlayer({bool withPipeline = true}) async {
    AudioPlayer p;
    try {
      if (withPipeline) {
        p = AudioPlayer(
          audioPipeline: AudioDspService.instance.buildAudioPipeline(),
          androidApplyAudioAttributes: true,
          handleInterruptions: true,
        );
      } else {
        p = AudioPlayer(
          androidApplyAudioAttributes: true,
          handleInterruptions: true,
        );
      }
    } catch (e) {
      debugPrint('PlaybackEngine _createPlayer error: $e, falling back to plain player');
      p = AudioPlayer(
        androidApplyAudioAttributes: true,
        handleInterruptions: true,
      );
    }
    return p;
  }

  Future<void> _applyPlayerSettings(AudioPlayer p) async {
    await p.setVolume(_masterVolume);
    await p.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off);
  }

  /// Creates the primary and standby players once, wiring the platform audio pipeline
  /// and attaching DSP.
  Future<void> init({bool withPipeline = true}) async {
    if (!isAvailable) return;
    if (_playerA != null) return;
    _playerA = await _createPlayer(withPipeline: withPipeline);
    _playerB = await _createPlayer(withPipeline: withPipeline);
    _activeIsA = true;

    await _applyPlayerSettings(_playerA!);
    AudioDspService.instance.attachPlayer(_playerA!);
    onPlayerChanged?.call(_playerA!);
  }

  Future<void> _loadSource(AudioPlayer p, String url) async {
    if (url.startsWith('content://')) {
      await p.setAudioSource(AudioSource.uri(Uri.parse(url)));
    } else if (url.startsWith('http://') || url.startsWith('https://')) {
      await p.setUrl(url);
    } else if (url.startsWith('file://')) {
      final filePath = Uri.parse(url).toFilePath();
      await p.setFilePath(filePath);
    } else if (url.startsWith('/') && !url.startsWith('/api/')) {
      await p.setFilePath(url);
    } else if (url.length > 2 && url[1] == ':') {
      await p.setFilePath(url);
    } else {
      final resolved = (url.startsWith('/') && ApiClient.hasInstance)
          ? '${ApiClient.instance.daemonUrl}$url'
          : url;
      await p.setUrl(resolved);
    }
  }

  /// Sets the active track URL on the active player.
  /// If [autoPlay] is true, instructs ExoPlayer / audio engine to start playback eagerly
  /// as soon as the first byte packets arrive, preventing buffering stalls on Xiaomi / MIUI.
  Future<void> setUrl(
    String url, {
    bool autoPlay = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_playerA == null) await init();
    _cancelCrossfade(silenceStandby: true);
    final p = activePlayer;
    if (p == null) return;
    _preloadGen++;
    _preloadedUrl = null;
    await _applyPlayerSettings(p);

    if (autoPlay) {
      unawaited(p.play().catchError((e) => debugPrint('PlaybackEngine eager play error: $e')));
    }

    try {
      await _loadSource(p, url).timeout(timeout);
    } catch (e) {
      debugPrint('PlaybackEngine setUrl error: $e');
      unawaited(p.stop().catchError((_) {}));
      rethrow;
    }
    await _applyPlayerSettings(p);
    AudioDspService.instance.reapply();
    if (autoPlay) {
      unawaited(p.play().catchError((e) => null));
    }
  }

  /// Preloads an upcoming track on the standby player at volume 0.0
  /// so it is primed for an instant 0ms transition or DJ crossfade.
  /// [_preloadedUrl] is only published after [_loadSource] succeeds and the
  /// standby player confirms a ready/buffering source.
  Future<void> preloadStandby(
    String url, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_playerA == null) await init();
    final sb = standbyPlayer;
    if (sb == null) return;
    if (isStandbyReadyFor(url)) return; // already confirmed ready!
    final gen = ++_preloadGen;
    _preloadedUrl = null;
    try {
      await sb.setVolume(0.0);
      await _loadSource(sb, url).timeout(timeout);
      if (gen == _preloadGen &&
          sb == standbyPlayer &&
          sb.audioSource != null &&
          (sb.processingState == ProcessingState.ready ||
              sb.processingState == ProcessingState.buffering)) {
        _preloadedUrl = url;
      } else {
        _preloadedUrl = null;
      }
    } catch (e) {
      if (gen == _preloadGen) {
        _preloadedUrl = null;
      }
      unawaited(sb.stop().catchError((_) {}));
      debugPrint('PlaybackEngine preloadStandby note: $e');
    }
  }

  /// Instantly promotes the standby player to active in 0ms if it already holds
  /// a confirmed playable source for [url].
  Future<bool> switchToStandbyIfPreloaded(String url) async {
    if (!isStandbyReadyFor(url)) return false;
    final outgoing = activePlayer;
    final incoming = standbyPlayer;
    if (incoming == null) return false;

    _cancelCrossfade(silenceStandby: false);
    try {
      unawaited(outgoing?.stop().catchError((_) {}));
      _activeIsA = !_activeIsA;
      _preloadGen++;
      _preloadedUrl = null;
      final newActive = activePlayer!;
      await _applyPlayerSettings(newActive);
      await newActive.play();
      AudioDspService.instance.attachPlayer(newActive);
      onPlayerChanged?.call(newActive);
      return true;
    } catch (e) {
      debugPrint('switchToStandbyIfPreloaded error: $e');
      return false;
    }
  }

  /// Executes studio-grade Equal-Power DJ Crossfade:
  /// gainOut = cos(t * pi / 2)
  /// gainIn  = sin(t * pi / 2)
  /// Preserves constant acoustic energy without halfway volume dips.
  /// Returns `false` (without stopping the current track) if the standby player
  /// does not hold a confirmed playable source.
  Future<bool> startCrossfade({
    required Duration duration,
    String? expectedUrl,
    VoidCallback? onSwapped,
  }) async {
    final outgoing = activePlayer;
    final incoming = standbyPlayer;
    if (outgoing == null || incoming == null) return false;

    final standbyReady = expectedUrl != null
        ? isStandbyReadyFor(expectedUrl)
        : (incoming.audioSource != null &&
            (incoming.processingState == ProcessingState.ready ||
                incoming.processingState == ProcessingState.buffering));
    if (!standbyReady) {
      return false;
    }

    if (duration.inMilliseconds <= 0) {
      // 0ms Gapless immediate switch
      _cancelCrossfade(silenceStandby: false);
      await outgoing.stop();
      _activeIsA = !_activeIsA;
      _preloadGen++;
      _preloadedUrl = null;
      final newActive = activePlayer!;
      await _applyPlayerSettings(newActive);
      await newActive.play();
      AudioDspService.instance.attachPlayer(newActive);
      onPlayerChanged?.call(newActive);
      onSwapped?.call();
      return true;
    }

    _cancelCrossfade(silenceStandby: false);
    final gen = ++_crossfadeGen;
    _isCrossfading = true;
    onCrossfadeChanged?.call(true);

    try {
      await incoming.setVolume(0.0);
      await incoming.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off);
      await incoming.play();
    } catch (e) {
      debugPrint('PlaybackEngine crossfade start incoming error: $e');
      if (gen == _crossfadeGen) {
        _isCrossfading = false;
        onCrossfadeChanged?.call(false);
      }
      return false;
    }

    // Step calculations: 50ms intervals
    const tickMs = 50;
    final totalSteps = (duration.inMilliseconds / tickMs).clamp(4, 300).toInt();
    int currentStep = 0;
    bool hasSwappedActive = false;

    _crossfadeTimer = Timer.periodic(const Duration(milliseconds: tickMs), (timer) async {
      if (gen != _crossfadeGen || _disposed) {
        timer.cancel();
        return;
      }
      currentStep++;
      final t = (currentStep / totalSteps).clamp(0.0, 1.0);

      // Equal-power curve
      final gainOut = math.cos(t * math.pi / 2.0);
      final gainIn = math.sin(t * math.pi / 2.0);

      try {
        await outgoing.setVolume((gainOut * _masterVolume).clamp(0.0, 1.0));
        await incoming.setVolume((gainIn * _masterVolume).clamp(0.0, 1.0));
      } catch (_) {}

      if (gen != _crossfadeGen || _disposed) {
        timer.cancel();
        return;
      }

      // Swap active player on first tick so Now Playing displays the incoming song
      if (!hasSwappedActive && currentStep >= 1) {
        hasSwappedActive = true;
        _activeIsA = !_activeIsA;
        final newActive = activePlayer!;
        unawaited(newActive.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off).catchError((_) {}));
        AudioDspService.instance.attachPlayer(newActive);
        onPlayerChanged?.call(newActive);
        onSwapped?.call();
      }

      if (currentStep >= totalSteps) {
        timer.cancel();
        if (gen != _crossfadeGen) return;
        _crossfadeTimer = null;
        _isCrossfading = false;
        onCrossfadeChanged?.call(false);
        _preloadedUrl = null;
        try {
          await outgoing.stop();
          await outgoing.setLoopMode(LoopMode.off);
          await outgoing.setVolume(_masterVolume);
          await _applyPlayerSettings(incoming);
        } catch (_) {}
      }
    });
    return true;
  }

  void cancelCrossfade() => _cancelCrossfade(silenceStandby: true);

  void _cancelCrossfade({bool silenceStandby = true}) {
    _crossfadeGen++;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    final wasCrossfading = _isCrossfading;
    _isCrossfading = false;
    if (silenceStandby) {
      final sb = standbyPlayer;
      if (sb != null && (wasCrossfading || sb.playing)) {
        _preloadGen++;
        _preloadedUrl = null;
        unawaited(sb.stop().catchError((_) {}));
      }
      final active = activePlayer;
      if (active != null && wasCrossfading) {
        unawaited(active.setVolume(_masterVolume).catchError((_) {}));
      }
    }
    if (wasCrossfading) {
      onCrossfadeChanged?.call(false);
    }
  }

  Future<void> setMasterVolume(double vol) async {
    _masterVolume = vol.clamp(0.0, 1.0);
    if (!_isCrossfading) {
      await activePlayer?.setVolume(_masterVolume);
    }
  }

  Future<void> play() async {
    final p = activePlayer;
    if (p == null) return;
    try {
      await p.play();
    } catch (e) {
      debugPrint('PlaybackEngine play() error: $e');
      rethrow;
    }
  }

  Future<void> pause() async {
    _cancelCrossfade();
    await _playerA?.pause();
    await _playerB?.pause();
  }

  Future<void> stop() async {
    _cancelCrossfade();
    _preloadedUrl = null;
    await _playerA?.stop();
    await _playerB?.stop();
    await _playerA?.setVolume(_masterVolume);
    await _playerB?.setVolume(_masterVolume);
  }

  Future<void> seek(Duration position) async {
    if (_isCrossfading) {
      _cancelCrossfade();
      await standbyPlayer?.stop();
      await activePlayer?.setVolume(_masterVolume);
    }
    await activePlayer?.seek(position);
  }

  Future<void> setRepeatOne(bool one) async {
    _repeatOne = one;
    final p = activePlayer;
    if (p == null) return;
    await p.setLoopMode(one ? LoopMode.one : LoopMode.off);
  }

  void dispose() async {
    _disposed = true;
    _cancelCrossfade();
    final pA = _playerA;
    final pB = _playerB;
    _playerA = null;
    _playerB = null;
    for (final p in [pA, pB]) {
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
}