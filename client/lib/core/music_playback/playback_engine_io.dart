import 'dart:async';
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
  StreamSubscription<int?>? _sessionSubA;
  StreamSubscription<int?>? _sessionSubB;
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
  void Function(
    DjIsolatorState outgoingIso,
    DjIsolatorState incomingIso,
    double gainOut,
    double gainIn,
  )? onMixerTelemetry;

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

    _bindAndroidSessionStream('A', _playerA!);
    _bindAndroidSessionStream('B', _playerB!);

    await _applyPlayerSettings(_playerA!);
    AudioDspService.instance.attachPlayer(_playerA!);
    onPlayerChanged?.call(_playerA!);
  }

  void _bindAndroidSessionStream(String deckKey, AudioPlayer p) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final sub = p.androidAudioSessionIdStream.listen((sid) {
      if (sid != null && sid > 0) {
        unawaited(AudioDspService.instance.attachAndroidSession(deckKey, sid));
      }
    });
    if (deckKey == 'A') {
      _sessionSubA?.cancel();
      _sessionSubA = sub;
    } else {
      _sessionSubB?.cancel();
      _sessionSubB = sub;
    }
    final curSid = p.androidAudioSessionId;
    if (curSid != null && curSid > 0) {
      unawaited(AudioDspService.instance.attachAndroidSession(deckKey, curSid));
    }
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
      await _recoverActiveDeckAfterFailure(p);
      rethrow;
    }
    await _applyPlayerSettings(p);
    AudioDspService.instance.reapply();
    if (autoPlay) {
      unawaited(p.play().catchError((e) => debugPrint('PlaybackEngine play error: $e')));
    }
  }

  /// Stops a failed/timed-out player with a short bound; if the native player
  /// stays wedged (e.g. ExoPlayer stuck in `prepare()`), replaces the deck
  /// instance so subsequent track taps play cleanly.
  Future<void> _recoverActiveDeckAfterFailure(AudioPlayer failed) async {
    try {
      await failed.stop().timeout(const Duration(milliseconds: 1200));
      return;
    } catch (e) {
      debugPrint('PlaybackEngine deck stop hung/failed ($e); recreating deck');
    }
    if (_disposed) return;
    final wasA = identical(failed, _playerA);
    final wasB = identical(failed, _playerB);
    if (!wasA && !wasB) return;
    final deckKey = wasA ? 'A' : 'B';
    unawaited(failed.dispose().catchError((_) {}));
    try {
      LifeOSJustAudioMediaKit.lastCreatedPlayerId = null;
      final fresh = await _createPlayer(withPipeline: true, deckKey: deckKey);
      final freshId = LifeOSJustAudioMediaKit.lastCreatedPlayerId;
      if (wasA) {
        _playerA = fresh;
        _deckAId = freshId;
      } else {
        _playerB = fresh;
        _deckBId = freshId;
      }
      _bindAndroidSessionStream(deckKey, fresh);
      if (identical(activePlayer, fresh)) {
        await _applyPlayerSettings(fresh);
        AudioDspService.instance.attachPlayer(fresh);
        onPlayerChanged?.call(fresh);
      }
    } catch (re) {
      debugPrint('PlaybackEngine recreate deck error: $re');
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

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final outSid = outgoing.androidAudioSessionId;
      final inSid = incoming.androidAudioSessionId;
      if (outSid != null && outSid > 0) {
        unawaited(AudioDspService.instance.attachAndroidSession(outgoingDeckKey, outSid));
      }
      if (inSid != null && inSid > 0) {
        unawaited(AudioDspService.instance.attachAndroidSession(incomingDeckKey, inSid));
      }
    }

    if (useBassSwap) {
      final initIso = AutomixCurves.isolatorSwap(0.0);
      AudioDspService.instance.setDeckTransitionFilter(
        incomingDeckId,
        'highpass=f=${AutomixCurves.incomingHighPassHz(0.0)}:poles=2',
      );
      AudioDspService.instance.setDeckIsolator(
        incomingDeckKey,
        lowDb: initIso.incoming.lowDb,
        midDb: initIso.incoming.midDb,
        highDb: initIso.incoming.highDb,
      );
      onMixerTelemetry?.call(initIso.outgoing, initIso.incoming, 1.0, 0.0);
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
        onMixerTelemetry?.call(DjIsolatorState.zero, DjIsolatorState.zero, 1.0, 0.0);
        onCrossfadeProgress?.call(0.0);
        onCrossfadeChanged?.call(false);
      }
      return false;
    }

    final inGainFactor = (plan?.incomingGainFactor ?? 1.0).clamp(0.63, 1.19);

    // 50ms volume automation ticks; continuous isolator/filter sweeps throttled every 100ms.
    const tickMs = 50;
    final totalSteps = (effectiveDur.inMilliseconds / tickMs).clamp(6, 320).toInt();
    int currentStep = 0;
    bool hasSwappedActive = false;
    bool tickInFlight = false;
    int lastIsoTick = -2;
    int lastSpeedTick = -10;
    DjIsolatorState lastOutIso = DjIsolatorState.zero;
    DjIsolatorState lastInIso = DjIsolatorState.zero;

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

        // Stall guard: if incoming died mid-blend, clean hard cut & restore.
        if (currentStep > 4 && incoming.processingState == ProcessingState.idle) {
          timer.cancel();
          _cancelCrossfade(silenceStandby: false);
          return;
        }

        final gains = AutomixCurves.equalPowerGains(t, sCurve: useAutomix);
        final easedInFactor = inGainFactor + (1.0 - inGainFactor) * t;
        final gainOut = gains.gainOut;
        final gainIn = (gains.gainIn * easedInFactor).clamp(0.0, 1.0);

        // Smooth continuous 3-band DJ Isolator + log-frequency HPF sweep every 100ms.
        if (useBassSwap && (currentStep - lastIsoTick >= 2 || currentStep >= totalSteps)) {
          lastIsoTick = currentStep;
          if (currentStep >= totalSteps) {
            lastOutIso = DjIsolatorState.zero;
            lastInIso = DjIsolatorState.zero;
            AudioDspService.instance.clearTransitionFilters();
          } else {
            final iso = AutomixCurves.isolatorSwap(t);
            lastOutIso = iso.outgoing;
            lastInIso = iso.incoming;
            final outHpHz = AutomixCurves.outgoingHighPassHz(t);
            final inHpHz = AutomixCurves.incomingHighPassHz(t);
            AudioDspService.instance.setDeckTransitionFilter(
              outgoingDeckId,
              outHpHz > 50 ? 'highpass=f=$outHpHz:poles=2' : '',
            );
            AudioDspService.instance.setDeckTransitionFilter(
              incomingDeckId,
              inHpHz > 40 ? 'highpass=f=$inHpHz:poles=2' : '',
            );
            AudioDspService.instance.setDeckIsolator(
              outgoingDeckKey,
              lowDb: iso.outgoing.lowDb,
              midDb: iso.outgoing.midDb,
              highDb: iso.outgoing.highDb,
            );
            AudioDspService.instance.setDeckIsolator(
              incomingDeckKey,
              lowDb: iso.incoming.lowDb,
              midDb: iso.incoming.midDb,
              highDb: iso.incoming.highDb,
            );
          }
        }
        onMixerTelemetry?.call(lastOutIso, lastInIso, gainOut, gainIn);

        // Smooth pitch-preserving tempo ramp (throttled every ~250ms = 5 ticks).
        if (useTempoMatch && (currentStep - lastSpeedTick >= 5 || currentStep >= totalSteps)) {
          lastSpeedTick = currentStep;
          final ease = AutomixCurves.raisedCosineSCurve(t);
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
          onMixerTelemetry?.call(DjIsolatorState.zero, DjIsolatorState.zero, 1.0, 0.0);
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
      onMixerTelemetry?.call(DjIsolatorState.zero, DjIsolatorState.zero, 1.0, 0.0);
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
    await _sessionSubA?.cancel();
    await _sessionSubB?.cancel();
    _sessionSubA = null;
    _sessionSubB = null;
    unawaited(AudioDspService.instance.releaseAndroidSession('A'));
    unawaited(AudioDspService.instance.releaseAndroidSession('B'));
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