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
  int _setUrlGen = 0;
  int _seekGen = 0;
  bool _seekInFlight = false;
  Duration? _queuedSeekPosition;

  String? _preloadedUrl;
  String? _preloadedTrackId;
  String? _preloadingTrackId;
  int _preloadedSeekMs = 0;
  Completer<bool>? _preloadInFlight;
  AudioPlayer? _fadingOutPlayer;

  String? get preloadedUrl => _preloadedUrl;
  String? get preloadedTrackId => _preloadedTrackId;
  bool get repeatOne => _repeatOne;

  /// True for benign load cancellations raised by `just_audio` when a newer
  /// track supersedes an in-flight `setUrl()` call on the same deck.
  static bool isInterruptedLoadError(Object error) {
    if (error is PlayerInterruptedException) return true;
    final lower = error.toString().toLowerCase();
    return lower.contains('loading interrupted') ||
        lower.contains('playerinterruptedexception');
  }

  /// True only when the standby player has confirmed a loaded, playable source
  /// matching [url] and is not actively fading out.
  bool isStandbyReadyFor(String url) {
    final sb = standbyPlayer;
    if (sb == null || _isCrossfading || identical(sb, _fadingOutPlayer)) {
      return false;
    }
    if (_preloadedUrl != url) return false;
    final ps = sb.processingState;
    return sb.audioSource != null &&
        (ps == ProcessingState.ready || ps == ProcessingState.buffering);
  }

  /// True only when the standby player has confirmed a ready source matching
  /// [trackId] (independent of signed/unsigned/loopback URL variations) and is
  /// not actively fading out.
  bool isStandbyReadyForTrack(String trackId) {
    final cleanId = trackId.trim();
    if (cleanId.isEmpty) return false;
    final sb = standbyPlayer;
    if (sb == null || _isCrossfading || identical(sb, _fadingOutPlayer)) {
      return false;
    }
    if (_preloadedTrackId != cleanId) return false;
    return sb.audioSource != null && sb.processingState == ProcessingState.ready;
  }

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
    final useProxy = defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS;
    const loadConfig = AudioLoadConfiguration(
      androidLoadControl: AndroidLoadControl(
        minBufferDuration: Duration(seconds: 30),
        maxBufferDuration: Duration(seconds: 60),
        bufferForPlaybackDuration: Duration(milliseconds: 1200),
        bufferForPlaybackAfterRebufferDuration: Duration(milliseconds: 2500),
        prioritizeTimeOverSizeThresholds: true,
      ),
    );
    AudioPlayer p;
    try {
      if (withPipeline) {
        p = AudioPlayer(
          audioPipeline:
              AudioDspService.instance.buildAudioPipeline(deckKey: deckKey),
          audioLoadConfiguration: loadConfig,
          androidApplyAudioAttributes: true,
          handleInterruptions: true,
          useProxyForRequestHeaders: useProxy,
        );
      } else {
        p = AudioPlayer(
          audioLoadConfiguration: loadConfig,
          androidApplyAudioAttributes: true,
          handleInterruptions: true,
          useProxyForRequestHeaders: useProxy,
        );
      }
    } catch (e) {
      debugPrint('PlaybackEngine _createPlayer error: $e, falling back to plain player');
      p = AudioPlayer(
        audioLoadConfiguration: loadConfig,
        androidApplyAudioAttributes: true,
        handleInterruptions: true,
        useProxyForRequestHeaders: useProxy,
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

  void _startNonBlockingPlay(AudioPlayer p, {String context = 'play'}) {
    unawaited(
      p.play().catchError(
        (Object e) => debugPrint('PlaybackEngine $context error: $e'),
      ),
    );
  }

  /// Waits briefly until [p] confirms `playing && processingState == ready`
  /// (or exits early on idle/completed/timeout) without awaiting `AudioPlayer.play()`,
  /// whose Future in `just_audio` only resolves when playback ends, pauses, or stops.
  Future<bool> _waitUntilAudioFlowing(
    AudioPlayer p, {
    Duration timeout = const Duration(milliseconds: 900),
  }) async {
    if (p.playing && p.processingState == ProcessingState.ready) {
      return true;
    }
    if (p.processingState == ProcessingState.idle ||
        p.processingState == ProcessingState.completed) {
      return false;
    }
    try {
      final state = await p.playerStateStream
          .firstWhere((s) =>
              (s.playing && s.processingState == ProcessingState.ready) ||
              s.processingState == ProcessingState.idle ||
              s.processingState == ProcessingState.completed)
          .timeout(timeout);
      return state.playing && state.processingState == ProcessingState.ready;
    } catch (_) {
      return p.processingState == ProcessingState.ready ||
          p.processingState == ProcessingState.buffering;
    }
  }

  Future<void> _loadSource(
    AudioPlayer p,
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
  }) async {
    if (url.startsWith('content://')) {
      await p.setAudioSource(
        AudioSource.uri(Uri.parse(url)),
        initialPosition: initialPosition,
      );
    } else if (url.startsWith('http://') || url.startsWith('https://')) {
      await p.setUrl(
        url,
        headers: headersForUrl(url, headers),
        initialPosition: initialPosition,
      );
    } else if (url.startsWith('file://')) {
      final filePath = Uri.parse(url).toFilePath();
      await p.setFilePath(filePath, initialPosition: initialPosition);
    } else if (url.startsWith('/') && !url.startsWith('/api/')) {
      await p.setFilePath(url, initialPosition: initialPosition);
    } else if (url.length > 2 && url[1] == ':') {
      await p.setFilePath(url, initialPosition: initialPosition);
    } else {
      final resolved = (url.startsWith('/') && ApiClient.hasInstance)
          ? '${ApiClient.instance.daemonUrl}$url'
          : url;
      await p.setUrl(
        resolved,
        headers: headersForUrl(resolved, headers),
        initialPosition: initialPosition,
      );
    }
  }

  /// Loads [url] onto [p] while capturing the lazily-initialized desktop
  /// `LifeOSJustAudioMediaKit` player ID for Deck A / Deck B.
  Future<void> _loadSourceForDeck(
    AudioPlayer p,
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
  }) async {
    String? capturedId;
    final prevCallback = LifeOSJustAudioMediaKit.onPlayerInitialized;
    LifeOSJustAudioMediaKit.onPlayerInitialized = (id) {
      capturedId = id;
      prevCallback?.call(id);
    };
    try {
      await _loadSource(
        p,
        url,
        headers: headers,
        initialPosition: initialPosition,
      );
    } finally {
      LifeOSJustAudioMediaKit.onPlayerInitialized = prevCallback;
      final candidate = capturedId ?? LifeOSJustAudioMediaKit.lastCreatedPlayerId;
      if (candidate != null && candidate.isNotEmpty) {
        if (identical(p, _playerA) && candidate != _deckBId) {
          _deckAId = candidate;
        } else if (identical(p, _playerB) && candidate != _deckAId) {
          _deckBId = candidate;
        }
      }
    }
  }

  void _clearStandbyMetadata() {
    _preloadedUrl = null;
    _preloadedTrackId = null;
    _preloadedSeekMs = 0;
  }

  /// Sets the active track URL on the active player.
  /// If [autoPlay] is true, instructs ExoPlayer / audio engine to start playback eagerly
  /// as soon as the first byte packets arrive, preventing buffering stalls on Xiaomi / MIUI.
  /// Pass [initialPosition] when recovering mid-track so the stream opens at the exact
  /// offset without playing from 00:00.
  Future<void> setUrl(
    String url, {
    bool autoPlay = false,
    Duration timeout = const Duration(seconds: 15),
    Map<String, String>? headers,
    Duration? initialPosition,
  }) async {
    if (_playerA == null) await init();
    _cancelCrossfade(silenceStandby: true);
    final p = activePlayer;
    if (p == null) return;
    final gen = ++_setUrlGen;
    _seekGen++;
    _queuedSeekPosition = null;
    _preloadGen++;
    _clearStandbyMetadata();
    await _applyPlayerSettings(p);
    if (gen != _setUrlGen || !identical(p, activePlayer) || _disposed) return;

    try {
      await _loadSourceForDeck(
        p,
        url,
        headers: headers,
        initialPosition: initialPosition,
      ).timeout(timeout);
    } catch (e) {
      if (gen != _setUrlGen ||
          !identical(p, activePlayer) ||
          _disposed ||
          isInterruptedLoadError(e)) {
        debugPrint('PlaybackEngine setUrl superseded/interrupted: $e');
        rethrow;
      }
      debugPrint('PlaybackEngine setUrl error: $e');
      await _recoverActiveDeckAfterFailure(p, expectedSetUrlGen: gen);
      rethrow;
    }
    if (gen != _setUrlGen || !identical(p, activePlayer) || _disposed) return;
    await _applyPlayerSettings(p);
    if (gen != _setUrlGen || !identical(p, activePlayer) || _disposed) return;
    AudioDspService.instance.reapply();
    if (autoPlay && (shouldAutoPlay?.call() ?? true)) {
      _startNonBlockingPlay(p, context: 'setUrl play');
    }
  }

  /// Stops a failed/timed-out player with a short bound; if the native player
  /// stays wedged (e.g. ExoPlayer stuck in `prepare()`), replaces the deck
  /// instance so subsequent track taps play cleanly.
  Future<void> _recoverActiveDeckAfterFailure(
    AudioPlayer failed, {
    int? expectedSetUrlGen,
  }) async {
    if (expectedSetUrlGen != null && expectedSetUrlGen != _setUrlGen) return;
    try {
      await failed.stop().timeout(const Duration(milliseconds: 1200));
      return;
    } catch (e) {
      debugPrint('PlaybackEngine deck stop hung/failed ($e); recreating deck');
    }
    if (_disposed) return;
    if (expectedSetUrlGen != null && expectedSetUrlGen != _setUrlGen) return;
    if (!identical(failed, activePlayer)) return;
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
  /// Returns `true` only after [_loadSourceForDeck] succeeds, any [initialSeekMs]
  /// cue is applied, and the standby player confirms a ready source.
  Future<bool> preloadStandby(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    Map<String, String>? headers,
    String? trackId,
    int initialSeekMs = 0,
  }) async {
    if (_isCrossfading) return false;
    if (_playerA == null) await init();
    final sb = standbyPlayer;
    if (sb == null || _isCrossfading || identical(sb, _fadingOutPlayer)) {
      return false;
    }

    final cleanTrackId = trackId?.trim();
    final hasTrackId = cleanTrackId != null && cleanTrackId.isNotEmpty;

    if (hasTrackId && isStandbyReadyForTrack(cleanTrackId)) {
      if (initialSeekMs > 0 && (initialSeekMs - _preloadedSeekMs).abs() > 300) {
        await updateStandbyCue(cleanTrackId, initialSeekMs);
      }
      return true;
    }
    if (!hasTrackId && isStandbyReadyFor(url)) {
      return true;
    }

    // Deduplicate concurrent preload calls targeting the same trackId.
    if (hasTrackId &&
        _preloadingTrackId == cleanTrackId &&
        _preloadInFlight != null) {
      return _preloadInFlight!.future;
    }

    final gen = ++_preloadGen;
    _clearStandbyMetadata();
    _preloadingTrackId = hasTrackId ? cleanTrackId : null;
    final completer = Completer<bool>();
    _preloadInFlight = completer;
    bool succeeded = false;

    try {
      await sb.setVolume(0.0);
      await _loadSourceForDeck(sb, url, headers: headers).timeout(timeout);
      if (gen != _preloadGen ||
          !identical(sb, standbyPlayer) ||
          _isCrossfading ||
          identical(sb, _fadingOutPlayer)) {
        return false;
      }

      int appliedSeekMs = 0;
      if (initialSeekMs > 0) {
        try {
          await sb
              .seek(Duration(milliseconds: initialSeekMs))
              .timeout(const Duration(seconds: 4));
          appliedSeekMs = initialSeekMs;
        } catch (e) {
          debugPrint('PlaybackEngine preloadStandby seek($initialSeekMs ms) note: $e');
        }
      }

      if (sb.processingState == ProcessingState.buffering) {
        try {
          await sb.processingStateStream
              .firstWhere((s) =>
                  s == ProcessingState.ready ||
                  s == ProcessingState.idle ||
                  s == ProcessingState.completed)
              .timeout(const Duration(milliseconds: 1500));
        } catch (_) {}
      }

      if (gen == _preloadGen &&
          identical(sb, standbyPlayer) &&
          !_isCrossfading &&
          !identical(sb, _fadingOutPlayer) &&
          sb.audioSource != null &&
          sb.processingState == ProcessingState.ready) {
        _preloadedUrl = url;
        _preloadedTrackId = hasTrackId ? cleanTrackId : null;
        _preloadedSeekMs = appliedSeekMs;
        // Guarantee the user's custom EQ is armed on the standby deck before blend starts
        AudioDspService.instance.reapply();
        succeeded = true;
      } else {
        if (gen == _preloadGen) {
          _clearStandbyMetadata();
        }
      }
    } catch (e) {
      if (gen == _preloadGen) {
        _clearStandbyMetadata();
      }
      if (!identical(sb, _fadingOutPlayer)) {
        unawaited(sb.stop().catchError((_) {}));
      }
      debugPrint('PlaybackEngine preloadStandby note: $e');
    } finally {
      if (identical(_preloadInFlight, completer)) {
        _preloadInFlight = null;
        _preloadingTrackId = null;
      }
      if (!completer.isCompleted) {
        completer.complete(succeeded);
      }
    }
    return succeeded;
  }

  /// Seeks an already-preloaded standby deck for [trackId] to [initialSeekMs]
  /// before the transition triggers so audio is decoded at the exact cue point.
  Future<void> updateStandbyCue(String trackId, int initialSeekMs) async {
    final cleanId = trackId.trim();
    if (cleanId.isEmpty || initialSeekMs < 0) return;
    if (_isCrossfading || !isStandbyReadyForTrack(cleanId)) return;
    if ((initialSeekMs - _preloadedSeekMs).abs() <= 300) return;
    final sb = standbyPlayer;
    if (sb == null || identical(sb, _fadingOutPlayer)) return;
    final gen = _preloadGen;
    try {
      await sb
          .seek(Duration(milliseconds: initialSeekMs))
          .timeout(const Duration(seconds: 3));
      if (gen == _preloadGen &&
          _preloadedTrackId == cleanId &&
          !_isCrossfading) {
        _preloadedSeekMs = initialSeekMs;
      }
    } catch (e) {
      debugPrint('PlaybackEngine updateStandbyCue($cleanId, $initialSeekMs ms) note: $e');
    }
  }

  /// Instantly promotes the standby player to active in 0ms if it already holds
  /// a confirmed playable source for [trackId] or [url].
  Future<bool> switchToStandbyIfPreloaded(
    String url, {
    String? trackId,
  }) async {
    final ready = (trackId != null && trackId.trim().isNotEmpty)
        ? (isStandbyReadyForTrack(trackId) || isStandbyReadyFor(url))
        : isStandbyReadyFor(url);
    if (!ready) return false;
    final outgoing = activePlayer;
    final incoming = standbyPlayer;
    if (incoming == null || identical(incoming, _fadingOutPlayer)) return false;

    _cancelCrossfade(silenceStandby: false);
    AudioDspService.instance.clearTransitionFilters();
    try {
      _setUrlGen++;
      _seekGen++;
      _queuedSeekPosition = null;
      unawaited(outgoing?.stop().catchError((_) {}));
      _activeIsA = !_activeIsA;
      _preloadGen++;
      _clearStandbyMetadata();
      final newActive = activePlayer!;
      await _applyPlayerSettings(newActive);
      _startNonBlockingPlay(newActive, context: 'switchToStandby play');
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
    String? expectedTrackId,
    AutomixPlan? plan,
    VoidCallback? onSwapped,
  }) async {
    final outgoing = activePlayer;
    final incoming = standbyPlayer;
    final outgoingDeckKey = activeDeckKey;
    final incomingDeckKey = standbyDeckKey;
    if (outgoing == null || incoming == null) return false;
    if (_isCrossfading || identical(incoming, _fadingOutPlayer)) return false;

    final standbyReady = (expectedTrackId != null && expectedTrackId.trim().isNotEmpty)
        ? (isStandbyReadyForTrack(expectedTrackId) ||
            (expectedUrl != null && isStandbyReadyFor(expectedUrl)))
        : (expectedUrl != null
            ? isStandbyReadyFor(expectedUrl)
            : (incoming.audioSource != null &&
                (incoming.processingState == ProcessingState.ready ||
                    incoming.processingState == ProcessingState.buffering)));
    if (!standbyReady) {
      return false;
    }

    int effectiveBlendMs = (plan != null && plan.blendDurationMs >= 0)
        ? plan.blendDurationMs
        : duration.inMilliseconds;
    final outDur = outgoing.duration;
    if (effectiveBlendMs > 0 && outDur != null && outDur.inMilliseconds > 0) {
      final outRemMs = outDur.inMilliseconds - outgoing.position.inMilliseconds;
      if (outRemMs > 0 && outRemMs < effectiveBlendMs + AutomixPlanner.lateTriggerSafetyMarginMs) {
        effectiveBlendMs = AutomixPlanner.clampBlendForRemainingMs(effectiveBlendMs, outRemMs);
      }
    }
    final effectiveDur = Duration(milliseconds: effectiveBlendMs);
    final incomingStartMs = plan?.incomingStartMs ?? 0;
    final prevPreloadedSeekMs = _preloadedSeekMs;

    if (effectiveDur.inMilliseconds <= 0 || mode == PlaybackTransitionMode.gapless) {
      // 0ms Gapless immediate switch (still honors dead-silence lead skip!)
      _cancelCrossfade(silenceStandby: false);
      AudioDspService.instance.clearTransitionFilters();
      try {
        await outgoing.stop().timeout(const Duration(milliseconds: 1200));
      } catch (e) {
        debugPrint('PlaybackEngine gapless stop note: $e');
      }
      _activeIsA = !_activeIsA;
      _preloadGen++;
      _clearStandbyMetadata();
      final newActive = activePlayer!;
      await _applyPlayerSettings(newActive);
      if (incomingStartMs > 0 && (incomingStartMs - prevPreloadedSeekMs).abs() > 300) {
        try {
          await newActive
              .seek(Duration(milliseconds: incomingStartMs))
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      _startNonBlockingPlay(newActive, context: 'gapless play');
      AudioDspService.instance.attachPlayer(newActive);
      onPlayerChanged?.call(newActive);
      onSwapped?.call();
      return true;
    }

    _cancelCrossfade(silenceStandby: false);
    final gen = ++_crossfadeGen;
    _isCrossfading = true;
    _fadingOutPlayer = outgoing;
    _preloadGen++;
    _clearStandbyMetadata();
    _crossfadeProgress = 0.0;
    onCrossfadeChanged?.call(true);
    onCrossfadeProgress?.call(0.0);

    final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final useAutomix = mode == PlaybackTransitionMode.automix;
    final useBassSwap = plan?.useBassSwap ?? useAutomix;
    final useTempoMatch = (plan?.useTempoMatch ?? false) && effectiveBlendMs >= 1500;
    final inStartSpeed = useTempoMatch ? (plan?.incomingStartSpeed ?? 1.0) : 1.0;
    final outEndSpeed = useTempoMatch ? (plan?.outgoingEndSpeed ?? 1.0) : 1.0;

    if (isAndroid) {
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
      if (isAndroid) {
        AudioDspService.instance.setDeckIsolator(
          incomingDeckKey,
          lowDb: initIso.incoming.lowDb,
          midDb: initIso.incoming.midDb,
          highDb: initIso.incoming.highDb,
        );
      }
      onMixerTelemetry?.call(initIso.outgoing, initIso.incoming, 1.0, 0.0);
    }

    try {
      await incoming.setVolume(0.0);
      await incoming.setLoopMode(_repeatOne ? LoopMode.one : LoopMode.off);
      if (incomingStartMs > 0 && (incomingStartMs - prevPreloadedSeekMs).abs() > 300) {
        try {
          await incoming
              .seek(Duration(milliseconds: incomingStartMs))
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      if (useTempoMatch && (inStartSpeed - 1.0).abs() > 0.005) {
        try {
          await incoming.setSpeed(inStartSpeed);
        } catch (_) {}
      }
      AudioDspService.instance.reapply();
      _startNonBlockingPlay(incoming, context: 'crossfade incoming play');
      final flowing = await _waitUntilAudioFlowing(
        incoming,
        timeout: const Duration(milliseconds: 900),
      );
      if (gen != _crossfadeGen || _disposed) {
        return false;
      }
      if (!flowing && incoming.processingState == ProcessingState.idle) {
        throw StateError('Incoming deck dropped to idle before crossfade');
      }
    } catch (e) {
      debugPrint('PlaybackEngine crossfade start incoming error: $e');
      AudioDspService.instance.clearTransitionFilters();
      unawaited(incoming.setSpeed(1.0).catchError((_) {}));
      if (gen == _crossfadeGen) {
        if (identical(_fadingOutPlayer, outgoing)) {
          _fadingOutPlayer = null;
        }
        _isCrossfading = false;
        _crossfadeProgress = 0.0;
        onMixerTelemetry?.call(DjIsolatorState.zero, DjIsolatorState.zero, 1.0, 0.0);
        onCrossfadeProgress?.call(0.0);
        onCrossfadeChanged?.call(false);
      }
      return false;
    }

    final inGainFactor = (plan?.incomingGainFactor ?? 1.0).clamp(0.63, 1.19);

    // 50ms volume automation ticks; continuous Android DynamicsProcessing isolator sweeps every 100ms.
    // On Desktop (mpv), keep crossfade on a glitch-free equal-power S-curve volume ramp without
    // rebuilding the mpv `af` filter graph every 100ms.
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

        // Stall guard: if incoming died mid-blend, abort crossfade cleanly.
        if (currentStep > 4 && incoming.processingState == ProcessingState.idle) {
          timer.cancel();
          _cancelCrossfade(silenceStandby: true);
          return;
        }

        final gains = AutomixCurves.equalPowerGains(t, sCurve: useAutomix);
        final easedInFactor = inGainFactor + (1.0 - inGainFactor) * t;
        final gainOut = gains.gainOut;
        final gainIn = (gains.gainIn * easedInFactor).clamp(0.0, 1.0);

        // Smooth continuous 3-band DJ Isolator every 100ms (hardware DynamicsProcessing on Android;
        // telemetry-only on Desktop mpv to prevent 10Hz lavfi graph teardown glitches).
        if (useBassSwap && (currentStep - lastIsoTick >= 2 || currentStep >= totalSteps)) {
          lastIsoTick = currentStep;
          if (currentStep >= totalSteps) {
            lastOutIso = DjIsolatorState.zero;
            lastInIso = DjIsolatorState.zero;
            if (isAndroid) {
              AudioDspService.instance.clearTransitionFilters();
            }
          } else {
            final iso = AutomixCurves.isolatorSwap(t);
            lastOutIso = iso.outgoing;
            lastInIso = iso.incoming;
            if (isAndroid) {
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

        // Swap active player on first tick so Now Playing displays the incoming song.
        // `_fadingOutPlayer` continues protecting `outgoing` until the blend finishes.
        if (!hasSwappedActive && currentStep >= 1) {
          hasSwappedActive = true;
          _setUrlGen++;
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
          _clearStandbyMetadata();
          try {
            await outgoing.stop().timeout(const Duration(milliseconds: 1200));
            await outgoing.setSpeed(1.0).timeout(const Duration(milliseconds: 600));
            await outgoing.setLoopMode(LoopMode.off).timeout(const Duration(milliseconds: 600));
            await outgoing.setVolume(_masterVolume).timeout(const Duration(milliseconds: 600));
            await _applyPlayerSettings(incoming).timeout(const Duration(milliseconds: 1000));
          } catch (_) {}
          if (identical(_fadingOutPlayer, outgoing)) {
            _fadingOutPlayer = null;
          }
          if (gen != _crossfadeGen) return;
          _isCrossfading = false;
          _crossfadeProgress = 0.0;
          AudioDspService.instance.clearTransitionFilters();
          onMixerTelemetry?.call(DjIsolatorState.zero, DjIsolatorState.zero, 1.0, 0.0);
          onCrossfadeProgress?.call(0.0);
          onCrossfadeChanged?.call(false);
        }
      } finally {
        tickInFlight = false;
      }
    });
    return true;
  }

  void cancelCrossfade() => _cancelCrossfade(silenceStandby: true);

  /// Immediately silences the active deck during a track switch without awaiting
  /// teardown so outgoing audio never bleeds through while the new track resolves.
  void silenceActiveForSwitch() {
    _setUrlGen++;
    _seekGen++;
    _queuedSeekPosition = null;
    _cancelCrossfade(silenceStandby: true);
    final active = activePlayer;
    if (active != null && active.playing) {
      unawaited(active.pause().catchError((_) {}));
    }
  }

  void _cancelCrossfade({bool silenceStandby = true}) {
    _crossfadeGen++;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    final wasCrossfading = _isCrossfading;
    final fadingOut = _fadingOutPlayer;
    _fadingOutPlayer = null;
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
      if (fadingOut != null && !identical(fadingOut, activePlayer)) {
        unawaited(fadingOut.stop().catchError((_) {}));
      }
      final sb = standbyPlayer;
      if (sb != null && (wasCrossfading || sb.playing)) {
        _preloadGen++;
        _clearStandbyMetadata();
        if (!identical(sb, fadingOut)) {
          unawaited(sb.stop().catchError((_) {}));
        }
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
    _startNonBlockingPlay(p, context: 'resume play');
  }

  Future<void> pause() async {
    _setUrlGen++;
    _cancelCrossfade();
    try {
      await _playerA?.pause().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
    try {
      await _playerB?.pause().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
    unawaited(_playerA?.setSpeed(1.0).catchError((_) {}));
    unawaited(_playerB?.setSpeed(1.0).catchError((_) {}));
  }

  Future<void> stop() async {
    _setUrlGen++;
    _seekGen++;
    _queuedSeekPosition = null;
    _cancelCrossfade();
    _preloadGen++;
    _clearStandbyMetadata();
    try {
      await _playerA?.stop().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
    try {
      await _playerB?.stop().timeout(const Duration(milliseconds: 1200));
    } catch (_) {}
    unawaited(_playerA?.setSpeed(1.0).catchError((_) {}));
    unawaited(_playerB?.setSpeed(1.0).catchError((_) {}));
    try {
      await _playerA?.setVolume(_masterVolume).timeout(const Duration(milliseconds: 600));
    } catch (_) {}
    try {
      await _playerB?.setVolume(_masterVolume).timeout(const Duration(milliseconds: 600));
    } catch (_) {}
  }

  Future<void> seek(Duration position) async {
    if (_disposed) return;
    if (_isCrossfading) {
      _cancelCrossfade();
      try {
        await standbyPlayer?.stop().timeout(const Duration(milliseconds: 1200));
      } catch (_) {}
      try {
        await activePlayer?.setVolume(_masterVolume).timeout(const Duration(milliseconds: 600));
      } catch (_) {}
    }
    final p = activePlayer;
    if (p == null) return;

    final myGen = ++_seekGen;
    _queuedSeekPosition = position;
    if (_seekInFlight) {
      // Another seek is already running; once it completes it will immediately
      // execute the latest _queuedSeekPosition without overlapping ExoPlayer.
      return;
    }

    _seekInFlight = true;
    try {
      while (!_disposed) {
        final next = _queuedSeekPosition;
        final targetGen = _seekGen;
        if (next == null) break;
        _queuedSeekPosition = null;
        final active = activePlayer;
        if (active == null) break;
        try {
          await active.seek(next).timeout(const Duration(seconds: 5));
        } catch (e) {
          // Only surface an error for the newest seek if it wasn't superseded.
          if (targetGen == _seekGen && !isInterruptedLoadError(e)) {
            debugPrint('PlaybackEngine seek error: $e');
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