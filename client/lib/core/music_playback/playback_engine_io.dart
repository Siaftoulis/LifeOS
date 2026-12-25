import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import '../../api_client.dart';
import '../../auth_service.dart';
import '../../database/preferences_service.dart';
import '../audio_dsp_service.dart';
import '../lifeos_just_audio_media_kit.dart';
import 'automix_planner.dart';
import 'playback_models.dart';

/// Native audio engine backed by just_audio with Dual-Player DJ Crossfading.
///
/// - Windows / Linux / macOS: just_audio_media_kit (mpv / AVFoundation)
/// - Android: ExoPlayer with per-deck 10-band EQ AudioPipeline + Automix bass-swap
/// - iOS: just_audio Apple platform
///
/// Supports studio-grade Equal-Power DJ crossfading, Hybrid Smart Automix
/// (S-curve overlap, intro/outro silence cues, pitch-preserving BPM tempo ramp,
/// and complementary 0.45–0.55 bass-swap layered with user EQ), and 0ms gapless.
class PlaybackEngine {
  AudioPlayer? _playerA;
  AudioPlayer? _playerB;
  String? _deckAId;
  String? _deckBId;
  bool _activeIsA = true;
  bool _disposed = false;

  double _masterVolume = 1.0;
  bool _repeatOne = false;
  bool _isCrossfading = false;
  double _crossfadeProgress = 0.0;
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
  void Function(double progress)? onCrossfadeProgress;

  bool get isAvailable => !kIsWeb && !_disposed;
  bool get isCrossfading => _isCrossfading;
  double get crossfadeProgress => _crossfadeProgress;
  double get masterVolume => _masterVolume;

  AudioPlayer? get activePlayer => _activeIsA ? _playerA : _playerB;
  AudioPlayer? get standbyPlayer => _activeIsA ? _playerB : _playerA;
  AudioPlayer? get player => activePlayer;
  String? get activeDeckId => _activeIsA ? _deckAId : _deckBId;
  String? get standbyDeckId => _activeIsA ? _deckBId : _deckAId;
  String get activeDeckKey => _activeIsA ? 'A' : 'B';
  String get standbyDeckKey => _activeIsA ? 'B' : 'A';

  Future<AudioPlayer> _createPlayer({
    bool withPipeline = true,
    String? deckKey,
  }) async {
    AudioPlayer p;
    try {
      if (withPipeline) {
        p = AudioPlayer(
          audioPipeline:
              AudioDspService.instance.buildAudioPipeline(deckKey: deckKey),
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
    try {
      if ((p.speed - 1.0).abs() > 0.005) {
        await p.setSpeed(1.0);
      }
    } catch (_) {}
  }

  /// Creates the primary and standby players once, wiring the platform audio pipeline
  /// and attaching DSP.
  Future<void> init({bool withPipeline = true}) async {
    if (!isAvailable) return;
    if (_playerA != null) return;
    LifeOSJustAudioMediaKit.lastCreatedPlayerId = null;
    _playerA = await _createPlayer(withPipeline: withPipeline, deckKey: 'A');
    _deckAId = LifeOSJustAudioMediaKit.lastCreatedPlayerId;

    LifeOSJustAudioMediaKit.lastCreatedPlayerId = null;
    _playerB = await _createPlayer(withPipeline: withPipeline, deckKey: 'B');
    _deckBId = LifeOSJustAudioMediaKit.lastCreatedPlayerId;
    _activeIsA = true;

    await _applyPlayerSettings(_playerA!);
    AudioDspService.instance.attachPlayer(_playerA!);
    onPlayerChanged?.call(_playerA!);
  }

  /// Merges the LifeOS Bearer token only when [url] targets the configured
  /// daemon's `/api/` routes. External hosts (e.g. googlevideo.com) never
  /// receive LifeOS credentials.
  @visibleForTesting
  static Map<String, String>? headersForUrl(
    String url,
    Map<String, String>? headers, {
    String? daemonUrl,
    String? authToken,
  }) {
    final liveToken = (authToken ??
            ((AuthService.instance.token?.trim().isNotEmpty == true)
                ? AuthService.instance.token!
                : PreferencesService.authToken.value))
        .trim();
    final token = liveToken;
    final isRelativeApi = url.startsWith('/api/');
    bool isDaemonApi = isRelativeApi;
    if (!isDaemonApi) {
      final base = daemonUrl ??
          (ApiClient.hasInstance ? ApiClient.instance.daemonUrl : '');
      final target = Uri.tryParse(url);
      final daemon = base.isNotEmpty ? Uri.tryParse(base) : null;
      if (target != null &&
          daemon != null &&
          target.hasScheme &&
          daemon.hasScheme &&
          target.scheme == daemon.scheme &&
          target.host.toLowerCase() == daemon.host.toLowerCase() &&
          target.port == daemon.port &&
          target.path.startsWith('/api/')) {
        isDaemonApi = true;
      }
    }

    if (!isDaemonApi || token.isEmpty) {
      return headers;
    }

    final merged = <String, String>{
      if (headers != null) ...headers,
    };
    final hasAuth =
        merged.keys.any((k) => k.toLowerCase() == 'authorization');
    if (!hasAuth) {
      merged['Authorization'] = 'Bearer $token';
    }
    return merged;
  }

  Future<void> _loadSource(
    AudioPlayer p,
    String url, {
    Map<String, String>? headers,
  }) async {
    if (url.startsWith('content://')) {
      await p.setAudioSource(AudioSource.uri(Uri.parse(url)));
    } else if (url.startsWith('http://') || url.startsWith('https://')) {
      await p.setUrl(url, headers: headersForUrl(url, headers));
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
      await p.setUrl(resolved, headers: headersForUrl(resolved, headers));
    }
  }

  /// Sets the active track URL on the active player.
  /// If [autoPlay] is true, instructs ExoPlayer / audio engine to start playback eagerly
  /// as soon as the first byte packets arrive, preventing buffering stalls on Xiaomi / MIUI.
  Future<void> setUrl(
    String url, {
    bool autoPlay = false,
    Duration timeout = const Duration(seconds: 15),
    Map<String, String>? headers,
  }) async {
    if (_playerA == null) await init();
    _cancelCrossfade(silenceStandby: true);
    final p = activePlayer;
    if (p == null) return;
    _preloadGen++;
    _preloadedUrl = null;
    await _applyPlayerSettings(p);

    try {
      await _loadSource(p, url, headers: headers).timeout(timeout);
    } catch (e) {
      debugPrint('PlaybackEngine setUrl error: $e');
      unawaited(p.stop().catchError((_) {}));
      rethrow;
    }
    await _applyPlayerSettings(p);
    AudioDspService.instance.reapply();
    if (autoPlay) {
      unawaited(p.play().catchError((e) => debugPrint('PlaybackEngine play error: $e')));
    }
  }

  /// Preloads an upcoming track on the standby player at volume 0.0
  /// so it is primed for an instant 0ms transition or DJ crossfade.
  /// [_preloadedUrl] is only published after [_loadSource] succeeds and the
  /// standby player confirms a ready/buffering source.
  Future<void> preloadStandby(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    Map<String, String>? headers,
  }) async {
    if (_playerA == null) await init();
    final sb = standbyPlayer;
    if (sb == null) return;
    if (isStandbyReadyFor(url)) return; // already confirmed ready!
    final gen = ++_preloadGen;
    _preloadedUrl = null;
    try {
      await sb.setVolume(0.0);
      await _loadSource(sb, url, headers: headers).timeout(timeout);
      if (gen == _preloadGen &&
          sb == standbyPlayer &&
          sb.audioSource != null &&
          (sb.processingState == ProcessingState.ready ||
              sb.processingState == ProcessingState.buffering)) {
        _preloadedUrl = url;
        // Guarantee the user's custom EQ is armed on the standby deck before blend starts
        AudioDspService.instance.reapply();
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
    AudioDspService.instance.clearTransitionFilters();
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

  /// Executes Equal-Power DJ Crossfade (`smooth`) or Hybrid Smart Automix
  /// (`automix`: silence-trimmed intro cue, pitch-preserving tempo ramp when
  /// BPMs are compatible, S-curve energy overlap, and complementary 0.45–0.55
  /// bass-swap layered cleanly underneath the user's custom EQ on Android & Desktop).
  Future<bool> startCrossfade({
    required Duration duration,
    PlaybackTransitionMode mode = PlaybackTransitionMode.automix,
    String? expectedUrl,
    AutomixPlan? plan,
    VoidCallback? onSwapped,
  }) async {
    final outgoing = activePlayer;
    final incoming = standbyPlayer;
    final outgoingDeckId = activeDeckId;
    final incomingDeckId = standbyDeckId;
    final outgoingDeckKey = activeDeckKey;
    final incomingDeckKey = standbyDeckKey;
    if (outgoing == null || incoming == null) return false;

    final standbyReady = expectedUrl != null
        ? isStandbyReadyFor(expectedUrl)
        : (incoming.audioSource != null &&
            (incoming.processingState == ProcessingState.ready ||
                incoming.processingState == ProcessingState.buffering));
    if (!standbyReady) {
      return false;
    }

    final effectiveDur = (plan != null && plan.blendDurationMs >= 0)
        ? Duration(milliseconds: plan.blendDurationMs)
        : duration;
    final incomingStartMs = plan?.incomingStartMs ?? 0;

    if (effectiveDur.inMilliseconds <= 0 || mode == PlaybackTransitionMode.gapless) {
      // 0ms Gapless immediate switch (still honors dead-silence lead skip!)
      _cancelCrossfade(silenceStandby: false);
      AudioDspService.instance.clearTransitionFilters();
      await outgoing.stop();
      _activeIsA = !_activeIsA;
      _preloadGen++;
      _preloadedUrl = null;
      final newActive = activePlayer!;
      await _applyPlayerSettings(newActive);
      if (incomingStartMs > 0) {
        try {
          await newActive.seek(Duration(milliseconds: incomingStartMs));
        } catch (_) {}
      }
      await newActive.play();
      AudioDspService.instance.attachPlayer(newActive);
      onPlayerChanged?.call(newActive);
      onSwapped?.call();
      return true;
    }

    _cancelCrossfade(silenceStandby: false);
    final gen = ++_crossfadeGen;
    _isCrossfading = true;
    _crossfadeProgress = 0.0;
    onCrossfadeChanged?.call(true);
    onCrossfadeProgress?.call(0.0);

    final useAutomix = mode == PlaybackTransitionMode.automix;
    final useBassSwap = plan?.useBassSwap ?? useAutomix;
    final useTempoMatch = plan?.useTempoMatch ?? false;
    final inStartSpeed = useTempoMatch ? (plan?.incomingStartSpeed ?? 1.0) : 1.0;
    final outEndSpeed = useTempoMatch ? (plan?.outgoingEndSpeed ?? 1.0) : 1.0;

    if (useBassSwap) {
      // Incoming starts bass-cut so kick drums never clash; user EQ stays intact on top.
      AudioDspService.instance.setDeckTransitionFilter(incomingDeckId, 'highpass=f=280:poles=2');
      AudioDspService.instance.setDeckBassSwapOffset(incomingDeckKey, lowCutDb: -11.0, midDipDb: -1.5);
    }

    try {
      await incoming.setVolume(0.0);
      await incoming.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off);
      if (incomingStartMs > 0) {
        try {
          await incoming.seek(Duration(milliseconds: incomingStartMs));
        } catch (_) {}
      }
      if (useTempoMatch && (inStartSpeed - 1.0).abs() > 0.005) {
        try {
          await incoming.setSpeed(inStartSpeed);
        } catch (_) {}
      }
      AudioDspService.instance.reapply();
      await incoming.play();
    } catch (e) {
      debugPrint('PlaybackEngine crossfade start incoming error: $e');
      AudioDspService.instance.clearTransitionFilters();
      unawaited(incoming.setSpeed(1.0).catchError((_) {}));
      if (gen == _crossfadeGen) {
        _isCrossfading = false;
        _crossfadeProgress = 0.0;
        onCrossfadeProgress?.call(0.0);
        onCrossfadeChanged?.call(false);
      }
      return false;
    }

    final inGainFactor = (plan?.incomingGainFactor ?? 1.0).clamp(0.70, 1.0);

    // 50ms volume automation ticks; bass-swap/speed IPC throttled to smooth musical stages.
    const tickMs = 50;
    final totalSteps = (effectiveDur.inMilliseconds / tickMs).clamp(4, 300).toInt();
    int currentStep = 0;
    bool hasSwappedActive = false;
    bool tickInFlight = false;
    int lastBassStage = -1;
    int lastSpeedTick = -10;

    _crossfadeTimer = Timer.periodic(const Duration(milliseconds: tickMs), (timer) async {
      if (gen != _crossfadeGen || _disposed) {
        timer.cancel();
        return;
      }
      if (tickInFlight) return;
      tickInFlight = true;
      try {
        currentStep++;
        final t = (currentStep / totalSteps).clamp(0.0, 1.0);
        _crossfadeProgress = t;
        onCrossfadeProgress?.call(t);

        // Stall guard (YumaPlayer pattern): if incoming died mid-blend, clean hard cut & restore.
        if (currentStep > 4 && incoming.processingState == ProcessingState.idle) {
          timer.cancel();
          _cancelCrossfade(silenceStandby: false);
          return;
        }

        // Automix uses raised-cosine S-curve energy blend; smooth uses equal-power cos/sin.
        double gainOut;
        double gainIn;
        if (useAutomix) {
          final s = 0.5 - 0.5 * math.cos(t * math.pi);
          gainOut = math.cos(s * math.pi / 2.0);
          gainIn = math.sin(s * math.pi / 2.0);
        } else {
          gainOut = math.cos(t * math.pi / 2.0);
          gainIn = math.sin(t * math.pi / 2.0);
        }
        // Ease incoming loudness attenuation back to 1.0 by the end of the blend.
        final easedInFactor = inGainFactor + (1.0 - inGainFactor) * t;
        gainIn *= easedInFactor;

        // Complementary DJ Bass-Swap focused around the 0.45–0.55 crossover window
        // (both Android per-deck AndroidEqualizer and Desktop mpv lavfi filters!).
        if (useBassSwap) {
          final stage = t < 0.28
              ? 0
              : t < 0.45
                  ? 1
                  : t < 0.56
                      ? 2 // 0.45–0.55 bass swap crossover
                      : t < 0.85
                          ? 3
                          : 4;
          if (stage != lastBassStage) {
            lastBassStage = stage;
            switch (stage) {
              case 0:
                AudioDspService.instance.setDeckTransitionFilter(outgoingDeckId, 'highpass=f=90:poles=1');
                AudioDspService.instance.setDeckTransitionFilter(incomingDeckId, 'highpass=f=280:poles=2');
                AudioDspService.instance.setDeckBassSwapOffset(outgoingDeckKey, lowCutDb: -1.5);
                AudioDspService.instance.setDeckBassSwapOffset(incomingDeckKey, lowCutDb: -11.0, midDipDb: -1.5);
                break;
              case 1:
                AudioDspService.instance.setDeckTransitionFilter(outgoingDeckId, 'highpass=f=200:poles=2');
                AudioDspService.instance.setDeckTransitionFilter(incomingDeckId, 'highpass=f=180:poles=1');
                AudioDspService.instance.setDeckBassSwapOffset(outgoingDeckKey, lowCutDb: -5.0, midDipDb: -1.0);
                AudioDspService.instance.setDeckBassSwapOffset(incomingDeckKey, lowCutDb: -6.5, midDipDb: -1.5);
                break;
              case 2:
                // Midpoint 0.45–0.55 Bass Swap: incoming drops full sub-bass while outgoing rolls off lows
                AudioDspService.instance.setDeckTransitionFilter(outgoingDeckId, 'highpass=f=360:poles=2');
                AudioDspService.instance.setDeckTransitionFilter(incomingDeckId, '');
                AudioDspService.instance.setDeckBassSwapOffset(outgoingDeckKey, lowCutDb: -10.5, midDipDb: -2.0);
                AudioDspService.instance.setDeckBassSwapOffset(incomingDeckKey, lowCutDb: 0.0, midDipDb: 0.0);
                break;
              case 3:
                AudioDspService.instance.setDeckTransitionFilter(outgoingDeckId, 'highpass=f=560:poles=2');
                AudioDspService.instance.setDeckTransitionFilter(incomingDeckId, '');
                AudioDspService.instance.setDeckBassSwapOffset(outgoingDeckKey, lowCutDb: -13.0, midDipDb: -2.5);
                AudioDspService.instance.setDeckBassSwapOffset(incomingDeckKey, lowCutDb: 0.0, midDipDb: 0.0);
                break;
              default:
                AudioDspService.instance.clearTransitionFilters();
                break;
            }
          }
        }

        // Smooth pitch-preserving tempo ramp (throttled every ~250ms = 5 ticks).
        if (useTempoMatch && (currentStep - lastSpeedTick >= 5 || currentStep >= totalSteps)) {
          lastSpeedTick = currentStep;
          final ease = 0.5 - 0.5 * math.cos(t * math.pi);
          final curInSpeed = (inStartSpeed + (1.0 - inStartSpeed) * ease).clamp(0.92, 1.08);
          final curOutSpeed = (1.0 + (outEndSpeed - 1.0) * ease).clamp(0.95, 1.05);
          unawaited(incoming.setSpeed(curInSpeed).catchError((_) {}));
          unawaited(outgoing.setSpeed(curOutSpeed).catchError((_) {}));
        }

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
          _crossfadeProgress = 0.0;
          AudioDspService.instance.clearTransitionFilters();
          onCrossfadeProgress?.call(0.0);
          onCrossfadeChanged?.call(false);
          _preloadedUrl = null;
          try {
            await outgoing.stop();
            await outgoing.setSpeed(1.0);
            await outgoing.setLoopMode(LoopMode.off);
            await outgoing.setVolume(_masterVolume);
            await _applyPlayerSettings(incoming);
          } catch (_) {}
        }
      } finally {
        tickInFlight = false;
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
    _crossfadeProgress = 0.0;
    AudioDspService.instance.clearTransitionFilters();
    if (wasCrossfading) {
      unawaited(_playerA?.setSpeed(1.0).catchError((_) {}));
      unawaited(_playerB?.setSpeed(1.0).catchError((_) {}));
      final active = activePlayer;
      if (active != null) {
        unawaited(active.setVolume(_masterVolume).catchError((_) {}));
      }
    }
    if (silenceStandby) {
      final sb = standbyPlayer;
      if (sb != null && (wasCrossfading || sb.playing)) {
        _preloadGen++;
        _preloadedUrl = null;
        unawaited(sb.stop().catchError((_) {}));
      }
    }
    if (wasCrossfading) {
      onCrossfadeProgress?.call(0.0);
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
    unawaited(_playerA?.setSpeed(1.0).catchError((_) {}));
    unawaited(_playerB?.setSpeed(1.0).catchError((_) {}));
  }

  Future<void> stop() async {
    _cancelCrossfade();
    _preloadedUrl = null;
    await _playerA?.stop();
    await _playerB?.stop();
    unawaited(_playerA?.setSpeed(1.0).catchError((_) {}));
    unawaited(_playerB?.setSpeed(1.0).catchError((_) {}));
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