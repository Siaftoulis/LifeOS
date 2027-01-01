import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' show AudioPlayer, ProcessingState;
import 'package:shared_preferences/shared_preferences.dart';
import '../../api_client.dart';
import '../domain_repositories.dart';
import 'automix_planner.dart';
import 'direct_chunked_stream_proxy.dart';
import 'direct_youtube_stream_resolver.dart';
import 'playback_engine.dart';
import 'playback_models.dart';
import 'po_token_manager.dart';

/// Action selected after a mid-track playback or seek error.
enum RecoveryAction {
  /// Invalidate cached PO Token / direct stream and re-resolve directly.
  refreshDirect,

  /// Fall back to server disk cache / live proxy at the saved offset.
  fallbackServer,

  /// Stop retrying and leave playback paused at the last valid position.
  stop,
}

/// Real-time dual-deck DJ mixer telemetry exposed to the Equalizer/Spatial UI.
class MixTelemetry {
  final bool isMixing;
  final bool isPreparing;
  final double progress;
  final String planLabel;
  final double gainOut;
  final double gainIn;
  final double outLowDb;
  final double outMidDb;
  final double outHighDb;
  final double inLowDb;
  final double inMidDb;
  final double inHighDb;

  const MixTelemetry({
    this.isMixing = false,
    this.isPreparing = false,
    this.progress = 0.0,
    this.planLabel = '',
    this.gainOut = 1.0,
    this.gainIn = 0.0,
    this.outLowDb = 0.0,
    this.outMidDb = 0.0,
    this.outHighDb = 0.0,
    this.inLowDb = 0.0,
    this.inMidDb = 0.0,
    this.inHighDb = 0.0,
  });
}

/// Central playback state coordinator managing playlist queues, smart pre-caching,
/// telemetry recording, and studio-grade Dual-Player DJ Crossfade / Gapless transitions.
class PlaybackController extends ChangeNotifier {
  PlaybackController._() {
    _loadPreferences();
  }

  static final PlaybackController instance = PlaybackController._();

  /// High-frequency DJ mixer telemetry (updates independently of full app tree rebuilds).
  final ValueNotifier<MixTelemetry> mixTelemetry =
      ValueNotifier(const MixTelemetry());

  PlaybackQueueState _state = const PlaybackQueueState();
  PlaybackQueueState get state => _state;

  PlaybackItem? get currentItem => _state.current;
  List<PlaybackItem> get queue => _state.queue;
  int get currentIndex => _state.currentIndex;
  PlaybackRepeat get repeat => _state.repeat;
  bool get shuffle => _state.shuffle;

  bool _infiniteRadio = true;
  bool get infiniteRadio => _infiniteRadio;
  int _lookaheadWindow = 1;
  int get lookaheadWindow => _lookaheadWindow;
  bool _dataSaver = false;
  bool get dataSaver => _dataSaver;

  // DJ Crossfade, Automix, and Gapless Transition settings
  bool _crossfadeEnabled = true;
  bool get crossfadeEnabled => _crossfadeEnabled;
  PlaybackTransitionMode _transitionMode = PlaybackTransitionMode.automix;
  PlaybackTransitionMode get transitionMode => _transitionMode;
  int _crossfadeDuration = 5; // seconds (0 = 0ms gapless, 1..12 = crossfade / Automix)
  int get crossfadeDuration => _crossfadeDuration;
  bool _djTransitions = true; // snappy DJ blend on manual skip when standby ready
  bool get djTransitions => _djTransitions;
  bool get isCrossfading => playbackEngine.isCrossfading;

  /// High-frequency crossfade progress [0.0..1.0] exposed via ValueNotifier so
  /// 30fps blend ticks never trigger full-app ChangeNotifier rebuilds.
  final ValueNotifier<double> crossfadeProgressNotifier = ValueNotifier(0.0);
  double get crossfadeProgress => crossfadeProgressNotifier.value;
  int _lastSkipDirection = 1; // 1 = next/forward, -1 = previous/back
  int get lastSkipDirection => _lastSkipDirection;

  String? _pendingResumeTrackId;
  int _pendingResumePositionMs = 0;
  int _lastPositionPersistMs = 0;

  /// Persists the current track position so playback resumes where it left off
  /// if the OS kills the process in the background.
  void persistPlaybackPosition({bool force = true}) {
    final item = currentItem;
    final p = player;
    if (item == null || p == null) return;
    final posMs = (_lastKnownPositionTrackId == item.id &&
            _lastKnownPosition > Duration.zero)
        ? _lastKnownPosition.inMilliseconds
        : p.position.inMilliseconds;
    if (!force && (posMs - _lastPositionPersistMs).abs() < 5000) return;
    _lastPositionPersistMs = posMs;
    SharedPreferences.getInstance().then((prefs) {
      prefs.setString('music_last_track_id', item.id);
      prefs.setInt('music_last_track_position_ms', posMs > 0 ? posMs : 0);
    }).catchError((_) => null);
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _infiniteRadio = prefs.getBool('music_infinite_radio') ?? true;
      _lookaheadWindow = prefs.getInt('music_lookahead_window') ?? 1;
      _dataSaver = prefs.getBool('music_data_saver') ?? false;
      _crossfadeEnabled = prefs.getBool('music_crossfade_enabled') ?? true;
      _crossfadeDuration = prefs.getInt('music_crossfade_duration') ?? 5;
      _djTransitions = prefs.getBool('music_dj_transitions') ?? true;
      final savedMode = prefs.getString('music_transition_mode');
      if (savedMode == 'gapless') {
        _transitionMode = PlaybackTransitionMode.gapless;
      } else if (savedMode == 'smooth') {
        _transitionMode = PlaybackTransitionMode.smooth;
      } else {
        _transitionMode = PlaybackTransitionMode.automix;
      }

      // Restore last played track for cold start resume (e.g. from Android widget)
      final lastId = prefs.getString('music_last_track_id');
      final lastTitle = prefs.getString('music_last_track_title');
      final lastPosMs = prefs.getInt('music_last_track_position_ms') ?? 0;
      if (lastId != null && lastTitle != null && _state.queue.isEmpty) {
        final restoredItem = PlaybackItem(
          id: lastId,
          url: prefs.getString('music_last_track_url') ?? '',
          title: lastTitle,
          artist: prefs.getString('music_last_track_artist') ?? '',
          artistId: prefs.getString('music_last_track_artist_id') ?? '',
          thumbnail: prefs.getString('music_last_track_thumbnail') ?? '',
          album: prefs.getString('music_last_track_album') ?? '',
          albumId: prefs.getString('music_last_track_album_id') ?? '',
          genre: prefs.getString('music_last_track_genre') ?? '',
          filePath: prefs.getString('music_last_track_filepath') ?? '',
        );
        _state = _state.copyWith(queue: [restoredItem], currentIndex: 0);
        if (lastPosMs > 3000) {
          _pendingResumeTrackId = lastId;
          _pendingResumePositionMs = lastPosMs;
        }
        if (DirectYouTubeStreamResolver.isYouTubeVideoId(lastId) &&
            (DirectYouTubeStreamResolver.isPlaceholderTitle(lastTitle, lastId) ||
                DirectYouTubeStreamResolver.isPlaceholderArtist(restoredItem.artist))) {
          unawaited(_healPlaceholderMetadata(restoredItem, 0, _playToken));
        }
      }

      notifyListeners();
    } catch (_) {}
  }

  void setInfiniteRadio(bool enabled) {
    _infiniteRadio = enabled;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.setBool('music_infinite_radio', enabled))
        .catchError((_) => false);
  }

  void toggleInfiniteRadio() {
    setInfiniteRadio(!_infiniteRadio);
  }

  void setDataSaver(bool enabled) {
    if (_dataSaver == enabled) return;
    _dataSaver = enabled;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.setBool('music_data_saver', enabled))
        .catchError((_) => false);
  }

  void toggleDataSaver() {
    setDataSaver(!_dataSaver);
  }

  void setLookaheadWindow(int count) {
    _lookaheadWindow = count.clamp(1, 5);
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.setInt('music_lookahead_window', _lookaheadWindow))
        .catchError((_) => false);
  }

  void setCrossfadeEnabled(bool enabled) {
    _crossfadeEnabled = enabled;
    if (!enabled) {
      _transitionMode = PlaybackTransitionMode.gapless;
    } else if (_transitionMode == PlaybackTransitionMode.gapless) {
      _transitionMode = PlaybackTransitionMode.automix;
    }
    notifyListeners();
    SharedPreferences.getInstance().then((p) {
      p.setBool('music_crossfade_enabled', enabled);
      p.setString('music_transition_mode', _transitionMode.name);
    }).catchError((_) => null);
  }

  void setTransitionMode(PlaybackTransitionMode mode) {
    _transitionMode = mode;
    _crossfadeEnabled = mode != PlaybackTransitionMode.gapless;
    if (mode != PlaybackTransitionMode.gapless && _crossfadeDuration <= 0) {
      _crossfadeDuration = mode == PlaybackTransitionMode.automix ? 5 : 4;
    }
    if (mode == PlaybackTransitionMode.gapless &&
        (_isCrossfadingTrack || playbackEngine.isCrossfading)) {
      _isCrossfadingTrack = false;
      _activeAutomixPlan = null;
      playbackEngine.cancelCrossfade();
      mixTelemetry.value = const MixTelemetry();
    }
    notifyListeners();
    SharedPreferences.getInstance().then((p) {
      p.setString('music_transition_mode', mode.name);
      p.setBool('music_crossfade_enabled', _crossfadeEnabled);
      p.setInt('music_crossfade_duration', _crossfadeDuration);
    }).catchError((_) => null);
  }

  void toggleCrossfade() {
    setCrossfadeEnabled(!_crossfadeEnabled);
  }

  void setCrossfadeDuration(int seconds) {
    _crossfadeDuration = seconds.clamp(0, 15);
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.setInt('music_crossfade_duration', _crossfadeDuration))
        .catchError((_) => false);
  }

  void setDjTransitions(bool enabled) {
    _djTransitions = enabled;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) => p.setBool('music_dj_transitions', enabled))
        .catchError((_) => false);
  }

  /// True only on platforms with playback support.
  bool get isAvailable => playbackEngine.isAvailable;

  /// The underlying active just_audio player.
  AudioPlayer? get player => playbackEngine.player;

  String? _playbackError;
  /// Last user-visible playback failure message, or `null` when healthy.
  String? get playbackError => _playbackError;

  int _consecutiveFailures = 0;
  static const int maxConsecutiveAutoSkips = 2;
  static const Duration loadTimeout = Duration(seconds: 15);

  void clearPlaybackError() {
    if (_playbackError != null) {
      _playbackError = null;
      notifyListeners();
    }
  }

  bool? _optimisticPlaying;
  bool get isPlaying {
    final p = player;
    if (!_isLoadingTrack &&
        _playbackError != null &&
        (p == null || p.processingState == ProcessingState.idle)) {
      return false;
    }
    return _optimisticPlaying ?? (p?.playing ?? false);
  }

  bool get isLoading =>
      _isLoadingTrack ||
      (player?.processingState == ProcessingState.loading ||
          player?.processingState == ProcessingState.buffering);

  bool _userWantsPlay = false;
  bool _isLoadingTrack = false;
  Timer? _watchdogTimer;
  Timer? _rapidSkipTimer;
  Timer? _persistMetaTimer;
  DateTime? _lastTrackSwitchAt;
  Completer<void>? _coalescedLoadCompleter;
  final List<String> _playHistoryIds = [];
  static const int _maxPlayHistory = 64;

  void _recordPlayHistory(String? trackId) {
    final id = trackId?.trim() ?? '';
    if (id.isEmpty) return;
    if (_playHistoryIds.isNotEmpty && _playHistoryIds.last == id) return;
    _playHistoryIds.add(id);
    if (_playHistoryIds.length > _maxPlayHistory) {
      _playHistoryIds.removeAt(0);
    }
  }

  void _cancelPendingRapidSkip() {
    _rapidSkipTimer?.cancel();
    _rapidSkipTimer = null;
    final pending = _coalescedLoadCompleter;
    _coalescedLoadCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  StreamSubscription<dynamic>? _processingSub;
  StreamSubscription<dynamic>? _playerStateSub;
  StreamSubscription<dynamic>? _positionSub;
  StreamSubscription<dynamic>? _playbackEventSub;
  StreamSubscription<dynamic>? _errorSub;
  final Set<String> _precachedTrackIds = {};
  bool _hasPrecachedMidpoint = false;
  bool _hasPrecachedEightyPercent = false;
  bool _standbyPreloadAttempted = false;
  bool _isCrossfadingTrack = false;
  int? _crossfadeTargetIndex;

  // Deterministic shuffle lookahead + singleflight radio + seek-error recovery
  int? _peekedShuffleNextIndex;
  int _queueSessionToken = 0;
  int _skipToken = 0;
  Future<int>? _radioFetchInFlight;
  int _radioFetchSessionToken = -1;
  bool get isFetchingRadio => _radioFetchInFlight != null;

  Duration? _pendingSeekTarget;
  DateTime? _pendingSeekAt;
  Duration? _seekGuardTarget;
  DateTime? _seekGuardUntil;
  int _seekGen = 0;
  int _activeRecoveryId = 0;
  Duration _lastKnownPosition = Duration.zero;
  String? _lastKnownPositionTrackId;
  int _seekRecoveryCountForTrack = 0;
  bool _isRecoveringSeek = false;
  String? _activeDirectClientName;
  final Set<String> _rejectedDirectClientsForTrack = {};
  final Set<String> _serverPreferredTrackIds = {};
  String? _lastErrorSignature;
  DateTime? _lastErrorHandledAt;

  String _activeStreamType = 'OPUS';
  String get activeStreamType => _activeStreamType;
  int _activeBitrate = 160000;
  int get activeBitrate => _activeBitrate;
  final Random _rng = Random();

  /// Resolves the stream or file URL for a playback item across environments.
  String _resolvePlaybackUrl(PlaybackItem item) {
    final offline = MusicRepository.instance.offlineFilePath(item.id);
    if (offline != null && offline.isNotEmpty && !kIsWeb) {
      return offline;
    }
    String url = item.url.trim();

    // Check if the item is already a direct local file path or device URI
    final isLocal = url.startsWith('file://') ||
        url.startsWith('content://') ||
        (url.length > 2 && url[1] == ':') || // Windows drive e.g. C:\
        (!kIsWeb && url.startsWith('/') && !url.startsWith('/api/')); // Unix/Android absolute path

    if (isLocal) {
      return url;
    }

    if (ApiClient.hasInstance) {
      final daemon = ApiClient.instance.daemonUrl;
      if (_isDaemonLibraryLocal(item.id) &&
          (url.isEmpty || url.contains('/ytstream/stream'))) {
        return '$daemon/api/v1/music/stream/?id=${Uri.encodeComponent(item.id)}';
      }
      if (url.startsWith('/')) {
        url = '$daemon$url';
      } else if (!url.startsWith('http://') && !url.startsWith('https://')) {
        url = '$daemon/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(item.id)}';
      }
      if (url.contains('/api/v1/music/ytstream/') && !url.contains('proxy=true')) {
        url = url.contains('?') ? '$url&proxy=true' : '$url?proxy=true';
      }
      return url;
    }
    return url;
  }

  /// True for tracks already stored on the daemon's local disk in `music_tracks`.
  bool _isDaemonLibraryLocal(String trackId) {
    if (trackId.isEmpty) return false;
    try {
      for (final t in MusicRepository.instance.tracks.value) {
        if (t.id == trackId && t.filePath.isNotEmpty) return true;
      }
    } catch (_) {}
    return false;
  }

  final Set<String> _deferredPrecacheIds = {};
  final Set<String> _deferredPrefetchIds = {};
  final Set<String> _directPendingServerCacheIds = {};
  final Map<String, String> _directProxyUrlsByTrackId = {};

  void _flushDeferredPrecache() {
    if (_isLoadingTrack) return;
    if (_infiniteRadio &&
        _state.queue.isNotEmpty &&
        _state.currentIndex >= _state.queue.length - (_lookaheadWindow + 1)) {
      unawaited(_fetchAndAppendRadio());
    }
    if (_dataSaver) {
      _directPendingServerCacheIds.clear();
      _deferredPrecacheIds.clear();
      _deferredPrefetchIds.clear();
      return;
    }
    if (_directPendingServerCacheIds.isNotEmpty) {
      final directIds = _directPendingServerCacheIds.toList();
      _directPendingServerCacheIds.clear();
      for (final id in directIds) {
        // Tell the server to cache this new song in the background now that
        // direct playback on the device has already started.
        precacheTrack(id, prefetch: true);
      }
      // Also begin caching the next song in the queue right away.
      precacheUpcoming();
    }
    if (_deferredPrecacheIds.isEmpty) return;
    final ids = _deferredPrecacheIds.take(3).toList();
    for (final id in ids) {
      final shouldPrefetch = _deferredPrefetchIds.remove(id);
      _deferredPrecacheIds.remove(id);
      precacheTrack(id, prefetch: shouldPrefetch);
    }
  }

  /// Fast (~10ms on LAN, capped at 350ms so cellular/Tailscale never stalls)
  /// server-side disk-cache check that never invokes yt-dlp or newpipe-bridge.
  /// Returns the server stream URL if the track is already stored locally or
  /// cached on disk, or `null`.
  Future<({String url, String streamType})?> _checkServerDiskCache(
    String trackId, {
    Duration timeout = const Duration(milliseconds: 350),
  }) async {
    if (kIsWeb || !ApiClient.hasInstance || trackId.isEmpty) return null;
    if (_isDaemonLibraryLocal(trackId)) {
      return (
        url: '${ApiClient.instance.daemonUrl}/api/v1/music/stream/?id=${Uri.encodeComponent(trackId)}',
        streamType: 'VAULT',
      );
    }
    if (_diskCachedTrackIds.contains(trackId)) {
      return (
        url: '${ApiClient.instance.daemonUrl}/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(trackId)}&proxy=true',
        streamType: 'CACHE',
      );
    }
    try {
      final res = await ApiClient.instance
          .getDaemonSlow(
              '/api/v1/music/resolve?cache_only=1&id=${Uri.encodeComponent(trackId)}')
          .timeout(timeout);
      if (res is Map) {
        final isLocal = res['local_library'] == true;
        final isDiskCached = res['disk_cached'] == true;
        if (isLocal || isDiskCached) {
          _diskCachedTrackIds.add(trackId);
          _warmedTrackIds.add(trackId);
          final rawUrl = res['url']?.toString() ?? '';
          final resolved = rawUrl.startsWith('/')
              ? '${ApiClient.instance.daemonUrl}$rawUrl'
              : (rawUrl.isNotEmpty
                  ? rawUrl
                  : '${ApiClient.instance.daemonUrl}/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(trackId)}&proxy=true');
          return (
            url: resolved,
            streamType: isLocal ? 'VAULT' : 'CACHE',
          );
        }
      }
    } catch (e) {
      debugPrint('Server cache_only check note: $e');
    }
    return null;
  }

  /// Eagerly pre-caches a single track on the server host daemon.
  /// When [prefetch] is true, the daemon also warms the on-disk cache in the background;
  /// browse/hover callers leave [prefetch] false so foreground playback is never starved.
  void precacheTrack(String trackId, {bool prefetch = false}) {
    if (_dataSaver) return;
    if (trackId.isEmpty || _precachedTrackIds.contains(trackId)) return;
    // Don't attempt to remote-precache local device or daemon-library items.
    if (trackId.startsWith('local_') ||
        trackId.startsWith('phone_') ||
        trackId.startsWith('content://') ||
        trackId.startsWith('file://') ||
        (trackId.length > 2 && trackId[1] == ':') ||
        (!kIsWeb && trackId.startsWith('/'))) {
      _precachedTrackIds.add(trackId);
      return;
    }
    if (_isDaemonLibraryLocal(trackId)) {
      _precachedTrackIds.add(trackId);
      return;
    }
    try {
      final offline = MusicRepository.instance.offlineFilePath(trackId);
      if (offline != null && offline.isNotEmpty) {
        _precachedTrackIds.add(trackId);
        return;
      }
    } catch (_) {}
    if (_isLoadingTrack) {
      if (_deferredPrecacheIds.length < 3 || prefetch) {
        _deferredPrecacheIds.add(trackId);
      }
      if (prefetch) {
        _deferredPrefetchIds.add(trackId);
      }
      return;
    }
    _precachedTrackIds.add(trackId);
    try {
      if (ApiClient.hasInstance) {
        final prefetchQuery = prefetch ? '&prefetch=1' : '';
        ApiClient.instance
            .getDaemonSlow(
                '/api/v1/music/resolve?warm=1$prefetchQuery&id=${Uri.encodeComponent(trackId)}')
            .then((res) {
          if (res is Map && res['disk_cached'] == true) {
            _diskCachedTrackIds.add(trackId);
          }
          _warmedTrackIds.add(trackId);
        }).catchError((_) => null);
      }
    } catch (_) {}
  }

  /// Track ids the daemon already has a fresh stream URL or disk cache copy for.
  final Set<String> _warmedTrackIds = {};
  final Set<String> _diskCachedTrackIds = {};

  /// True for items that play from this device, not from the daemon.
  bool _isDeviceLocalItem(PlaybackItem item) {
    final url = item.url.trim();
    if (url.startsWith('file://') || url.startsWith('content://')) return true;
    if (url.length > 2 && url[1] == ':') return true;
    if (!kIsWeb && url.startsWith('/') && !url.startsWith('/api/')) return true;
    if (item.id.startsWith('local_') || item.id.startsWith('phone_')) return true;
    try {
      final offline = MusicRepository.instance.offlineFilePath(item.id);
      return offline != null && offline.isNotEmpty && !kIsWeb;
    } catch (_) {
      return false;
    }
  }

  bool _shouldSkipWarm(PlaybackItem item) {
    if (item.id.isEmpty) return true;
    if (_isDeviceLocalItem(item)) return true;
    if (_isDaemonLibraryLocal(item.id)) return true;
    if (_diskCachedTrackIds.contains(item.id) || _warmedTrackIds.contains(item.id)) {
      return true;
    }
    return false;
  }

  final Map<String, Future<({String url, String streamType, int bitrate})?>> _warmInFlightTyped = {};

  /// Asks the daemon to prepare the stream URL before the player opens it,
  /// returning the signed proxy URL and stream metadata when available.
  /// Pass [forceFetchUrl] when playback needs a fresh signed proxy URL even if
  /// the track was previously warmed in the background.
  Future<({String url, String streamType, int bitrate})?> _warmStreamForPlayback(
    PlaybackItem item, {
    bool forceFetchUrl = false,
  }) async {
    if (kIsWeb || !ApiClient.hasInstance) return null;
    if (item.id.isEmpty || _isDeviceLocalItem(item) || _isDaemonLibraryLocal(item.id)) {
      return null;
    }
    if (!forceFetchUrl && _shouldSkipWarm(item) && !_diskCachedTrackIds.contains(item.id)) {
      return null;
    }
    final running = _warmInFlightTyped[item.id];
    if (running != null) {
      return running;
    }
    final future = () async {
      try {
        final prefetchParam = _dataSaver ? '' : '&prefetch=1';
        final res = await ApiClient.instance
            .getDaemonSlow(
                '/api/v1/music/resolve?warm=1$prefetchParam&id=${Uri.encodeComponent(item.id)}')
            .timeout(const Duration(seconds: 10));
        _warmedTrackIds.add(item.id);
        if (res is Map) {
          if (res['disk_cached'] == true) {
            _diskCachedTrackIds.add(item.id);
          }
          final rawUrl = res['url']?.toString() ?? '';
          if (rawUrl.isNotEmpty) {
            final fullUrl = rawUrl.startsWith('/')
                ? '${ApiClient.instance.daemonUrl}$rawUrl'
                : rawUrl;
            final st = (res['stream_type']?.toString() ?? '').toUpperCase();
            final br = (res['bitrate'] as num?)?.toInt() ?? 0;
            return (url: fullUrl, streamType: st, bitrate: br);
          }
        }
      } catch (e) {
        debugPrint('Music stream warm-up note: $e');
      } finally {
        _warmInFlightTyped.remove(item.id);
      }
      return null;
    }();
    _warmInFlightTyped[item.id] = future;
    return future;
  }

  /// Pre-caches upcoming items in the queue ahead of the current track.
  void precacheUpcoming({int? lookahead}) {
    if (_dataSaver) return;
    final effectiveLookahead = lookahead ?? _lookaheadWindow;
    final q = _state.queue;
    final cur = _state.currentIndex;
    if (cur < 0) return;
    for (int step = 1; step <= effectiveLookahead; step++) {
      final targetIdx = cur + step;
      if (targetIdx < q.length) {
        precacheTrack(q[targetIdx].id, prefetch: true);
      }
    }
  }

  void _triggerEarlyStandbyPreload() {
    if (kIsWeb || _standbyPreloadAttempted) return;
    final nextIdx = computeNextIndex();
    if (nextIdx != null && nextIdx < _state.queue.length) {
      final nextItem = _state.queue[nextIdx];
      final isLocalOrVault =
          _isDeviceLocalItem(nextItem) || _isDaemonLibraryLocal(nextItem.id);
      if (_dataSaver && !isLocalOrVault) return;
      _standbyPreloadAttempted = true;
      if (!_dataSaver) {
        precacheTrack(nextItem.id, prefetch: true);
      }
      unawaited(_preloadStandbyHybrid(nextItem));
    }
  }

  final Map<String, TrackAudioFeatures> _audioFeaturesCache = {};
  final Map<String, DateTime> _audioFeaturesRetryAfter = {};
  AutomixPlan? _activeAutomixPlan;
  AutomixPlan? get activeAutomixPlan => _activeAutomixPlan;

  int _plannedIncomingCueMs(String? curId, String nextId) {
    final incomingFeat = _audioFeaturesCache[nextId];
    if (incomingFeat == null) return 0;
    final outDurMs = (player?.duration ?? const Duration(seconds: 180)).inMilliseconds;
    return AutomixPlanner.build(
      outgoing: curId != null ? _audioFeaturesCache[curId] : null,
      incoming: incomingFeat,
      outgoingDurationMs: outDurMs,
      userDurationSec: _crossfadeDuration,
      mode: _transitionMode,
    ).incomingStartMs;
  }

  Future<void> _prefetchAudioFeaturesForPair(String? curId, String? nextId) async {
    if (kIsWeb || !ApiClient.hasInstance) return;
    final now = DateTime.now();
    final ids = <String>[];
    for (final raw in [curId, nextId]) {
      final id = raw?.trim() ?? '';
      if (id.isEmpty || id.startsWith('phone_') || id.startsWith('local_')) continue;
      if (_audioFeaturesCache.containsKey(id)) continue;
      final retryAfter = _audioFeaturesRetryAfter[id];
      if (retryAfter != null && now.isBefore(retryAfter)) continue;
      ids.add(id);
      _audioFeaturesRetryAfter[id] = now.add(const Duration(seconds: 9));
    }
    if (ids.isEmpty) return;
    try {
      final res = await ApiClient.instance
          .postDaemon('/api/v1/music/analysis/batch', {'ids': ids})
          .timeout(const Duration(seconds: 4));
      if (res is Map && res['features'] is Map) {
        final feats = res['features'] as Map;
        for (final entry in feats.entries) {
          if (entry.value is Map) {
            final parsed = TrackAudioFeatures.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            );
            if (parsed.trackId.isNotEmpty) {
              if (_audioFeaturesCache.length >= 160) {
                _audioFeaturesCache.remove(_audioFeaturesCache.keys.first);
              }
              _audioFeaturesCache[parsed.trackId] = parsed;
              _audioFeaturesRetryAfter.remove(parsed.trackId);
            }
          }
        }
        // If incoming features arrived after Deck B already preloaded, pre-seek Deck B now.
        final cleanNext = nextId?.trim() ?? '';
        if (cleanNext.isNotEmpty &&
            _audioFeaturesCache.containsKey(cleanNext) &&
            playbackEngine.isStandbyReadyForTrack(cleanNext)) {
          final updatedCueMs = _plannedIncomingCueMs(currentItem?.id, cleanNext);
          if (updatedCueMs > 0) {
            unawaited(playbackEngine.updateStandbyCue(cleanNext, updatedCueMs));
          }
        }
      }
    } catch (_) {
      // Keep short retry cooldown on transient errors rather than hammering immediately.
      final retryAt = DateTime.now().add(const Duration(seconds: 6));
      for (final id in ids) {
        if (!_audioFeaturesCache.containsKey(id)) {
          _audioFeaturesRetryAfter[id] = retryAt;
        }
      }
    }
  }

  Future<void> _preloadStandbyHybrid(
    PlaybackItem nextItem, {
    bool allowUnderDataSaver = false,
  }) async {
    final isLocalOrVault =
        _isDeviceLocalItem(nextItem) || _isDaemonLibraryLocal(nextItem.id);
    if (_dataSaver && !allowUnderDataSaver && !isLocalOrVault) return;
    unawaited(_prefetchAudioFeaturesForPair(currentItem?.id, nextItem.id));
    final cueMs = _plannedIncomingCueMs(currentItem?.id, nextItem.id);
    final fallbackUrl = _resolvePlaybackUrl(nextItem);
    if (isLocalOrVault) {
      await playbackEngine.preloadStandby(
        fallbackUrl,
        trackId: nextItem.id,
        initialSeekMs: cueMs,
      );
      return;
    }
    // 1. Server cache/vault first (fast 350ms check).
    final serverHit = await _checkServerDiskCache(nextItem.id);
    if (serverHit != null) {
      await playbackEngine.preloadStandby(
        serverHit.url,
        trackId: nextItem.id,
        initialSeekMs: cueMs,
      );
      return;
    }
    // 2. Otherwise true direct device stream (DASH MPD / HLS / hardened proxy).
    if (DirectYouTubeStreamResolver.isYouTubeVideoId(nextItem.id)) {
      DirectAudioStream? direct;
      try {
        direct = await DirectYouTubeStreamResolver.instance
            .resolve(nextItem.id, dataSaver: _dataSaver)
            .timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('Standby preload resolve note: $e');
      }
      if (direct != null) {
        final prepared = await _prepareDirectStream(nextItem, direct);
        final ok = await playbackEngine.preloadStandby(
          prepared.url,
          headers: prepared.headers,
          trackId: nextItem.id,
          initialSeekMs: cueMs,
        );
        if (!ok && prepared.usedDashMpd) {
          final fallbackDirect = await _prepareDirectStream(
            nextItem,
            direct,
            allowDashMpd: false,
          );
          await playbackEngine.preloadStandby(
            fallbackDirect.url,
            headers: fallbackDirect.headers,
            trackId: nextItem.id,
            initialSeekMs: cueMs,
          );
        }
        return;
      }
    }
    await playbackEngine.preloadStandby(
      fallbackUrl,
      trackId: nextItem.id,
      initialSeekMs: cueMs,
    );
  }

  /// Pure helper selecting the resume offset (ms) after a mid-track or seek error.
  /// Subtracts a small rewind guard so playback resumes cleanly without skipping words.
  @visibleForTesting
  static int computeRecoveryTargetMs({
    required Duration lastKnownPosition,
    Duration? pendingSeekTarget,
    required bool hasRecentSeek,
    int rewindGuardMs = 300,
  }) {
    final rawMs = hasRecentSeek && pendingSeekTarget != null
        ? pendingSeekTarget.inMilliseconds
        : lastKnownPosition.inMilliseconds;
    if (rawMs <= 0) return 0;
    final guarded = rawMs - rewindGuardMs;
    return guarded < 0 ? 0 : guarded;
  }

  /// Pure helper deciding whether tapping Play on an idle/failed player should
  /// resume from [_lastKnownPosition] instead of restarting from 00:00.
  @visibleForTesting
  static bool shouldResumeOnIdlePlay({
    required String currentTrackId,
    required String? lastKnownTrackId,
    required Duration lastKnownPosition,
    int minResumeMs = 1500,
  }) {
    if (currentTrackId.isEmpty || lastKnownTrackId != currentTrackId) {
      return false;
    }
    return lastKnownPosition.inMilliseconds > minResumeMs;
  }

  /// Pure helper deciding the recovery tier for attempt [attemptCount] (0-indexed).
  @visibleForTesting
  static RecoveryAction chooseMidTrackRecoveryAction({
    required int attemptCount,
    required bool hasServerAccess,
  }) {
    if (attemptCount <= 0) return RecoveryAction.refreshDirect;
    if (attemptCount == 1 && hasServerAccess) return RecoveryAction.fallbackServer;
    return RecoveryAction.stop;
  }

  /// Pure helper deciding whether an incoming stream position tick is fresh or a
  /// stale pre-seek echo (e.g. a 38s tick arriving right after seeking to 4s).
  /// Returns `(accepted: false, clearGuard: false)` when the tick should be ignored,
  /// `(accepted: true, clearGuard: true)` once the player arrives near [guardTarget]
  /// or the guard expires, and `(accepted: true, clearGuard: false)` when unguarded.
  @visibleForTesting
  static ({bool accepted, bool clearGuard}) resolveSeekGuardPosition({
    required Duration incomingPosition,
    required Duration? guardTarget,
    required DateTime? guardUntil,
    required DateTime now,
    int toleranceMs = 1500,
  }) {
    if (guardTarget == null || guardUntil == null) {
      return (accepted: true, clearGuard: false);
    }
    if (!now.isBefore(guardUntil)) {
      return (accepted: true, clearGuard: true);
    }
    final diffMs = (incomingPosition.inMilliseconds - guardTarget.inMilliseconds).abs();
    if (diffMs <= toleranceMs) {
      return (accepted: true, clearGuard: true);
    }
    return (accepted: false, clearGuard: false);
  }

  Future<bool> _handleMidTrackPlaybackError(Object error) async {
    if (kIsWeb || !_userWantsPlay || _isLoadingTrack || _isRecoveringSeek || _isCrossfadingTrack) {
      return false;
    }
    final item = currentItem;
    final idx = _state.currentIndex;
    if (item == null || idx < 0 || idx >= _state.queue.length) return false;

    final now = DateTime.now();
    // Deduplicate identical exceptions emitted simultaneously by errorStream and
    // playbackEventStream within a short window.
    final sig = '$_playToken:${item.id}:$error';
    if (_lastErrorSignature == sig &&
        _lastErrorHandledAt != null &&
        now.difference(_lastErrorHandledAt!) < const Duration(milliseconds: 1500)) {
      return false;
    }

    final action = chooseMidTrackRecoveryAction(
      attemptCount: _seekRecoveryCountForTrack,
      hasServerAccess: ApiClient.hasInstance,
    );
    if (action == RecoveryAction.stop) return false;

    final hasRecentSeek = _pendingSeekTarget != null &&
        _pendingSeekAt != null &&
        now.difference(_pendingSeekAt!) <= const Duration(seconds: 10);
    final isRemoteDirect = _activeStreamType == 'DIRECT' ||
        DirectYouTubeStreamResolver.isYouTubeVideoId(item.id);
    if (!hasRecentSeek && !isRemoteDirect) return false;

    final rawTargetMs = hasRecentSeek
        ? _pendingSeekTarget!.inMilliseconds
        : _lastKnownPosition.inMilliseconds;
    if (!hasRecentSeek && rawTargetMs <= 1000) return false;

    final targetMs = computeRecoveryTargetMs(
      lastKnownPosition: _lastKnownPosition,
      pendingSeekTarget: _pendingSeekTarget,
      hasRecentSeek: hasRecentSeek,
    );

    final token = _playToken;
    final session = _queueSessionToken;
    final myRecoveryId = ++_activeRecoveryId;
    _lastErrorSignature = sig;
    _lastErrorHandledAt = now;
    _isRecoveringSeek = true;
    _seekRecoveryCountForTrack++;
    debugPrint(
        'Music mid-track/seek recovery ($action, attempt=$_seekRecoveryCountForTrack) for "${item.title}" at ${targetMs}ms (err: $error)');
    try {
      if (action == RecoveryAction.refreshDirect) {
        PoTokenManager.instance.invalidate(
          videoId: item.id,
          reason: 'mid_track_error',
        );
        final failedClient = _activeDirectClientName;
        if (failedClient != null && failedClient.isNotEmpty) {
          _rejectedDirectClientsForTrack.add(failedClient);
        }
        DirectYouTubeStreamResolver.instance.evict(item.id);
        _directProxyUrlsByTrackId.remove(item.id);
      } else if (action == RecoveryAction.fallbackServer) {
        _serverPreferredTrackIds.add(item.id);
        _directProxyUrlsByTrackId.remove(item.id);
      }

      if (token != _playToken ||
          session != _queueSessionToken ||
          !_userWantsPlay ||
          idx >= _state.queue.length ||
          _state.queue[idx].id != item.id) {
        return false;
      }
      _pendingResumeTrackId = item.id;
      _pendingResumePositionMs = targetMs;
      await _playAt(
        idx,
        isSeekRecovery: true,
        forceDirectRefresh: action == RecoveryAction.refreshDirect,
        preferServer: action == RecoveryAction.fallbackServer,
      );
      return true;
    } catch (e) {
      debugPrint('Music seek recovery failed: $e');
      return false;
    } finally {
      if (_activeRecoveryId == myRecoveryId) {
        _isRecoveringSeek = false;
      }
    }
  }

  void _bindPlayerStreams() {
    _processingSub?.cancel();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _playbackEventSub?.cancel();
    _errorSub?.cancel();
    final p = player;
    if (p == null) return;
    // just_audio 0.10.x emits platform playback errors strictly on errorStream
    // (playbackEventStream silently swallows them). Keep both listeners defensive.
    _errorSub = p.errorStream.listen(
      (error) {
        unawaited(_handleMidTrackPlaybackError(error));
      },
      onError: (Object error, StackTrace st) {
        unawaited(_handleMidTrackPlaybackError(error));
      },
    );
    _playbackEventSub = p.playbackEventStream.listen(
      (_) {},
      onError: (Object error, StackTrace st) {
        unawaited(_handleMidTrackPlaybackError(error));
      },
    );
    _processingSub = p.processingStateStream.listen((state) {
      if (state == ProcessingState.completed) {
        _onTrackCompleted();
      }
    });
    _playerStateSub = p.playerStateStream.listen((state) {
      if (_userWantsPlay == state.playing) {
        _optimisticPlaying = null;
      }
      if (state.playing && state.processingState == ProcessingState.ready) {
        _isLoadingTrack = false;
        _playbackError = null;
        _consecutiveFailures = 0;
        _watchdogTimer?.cancel();
        _flushDeferredPrecache();
      }
      notifyListeners();
    });
    _positionSub = p.positionStream.listen((pos) {
      final dur = p.duration;
      final guard = resolveSeekGuardPosition(
        incomingPosition: pos,
        guardTarget: _seekGuardTarget,
        guardUntil: _seekGuardUntil,
        now: DateTime.now(),
      );
      if (guard.clearGuard) {
        _seekGuardTarget = null;
        _seekGuardUntil = null;
      }
      if (guard.accepted && pos >= Duration.zero) {
        if (pos > Duration.zero || _seekGuardTarget == null && _lastKnownPosition == Duration.zero) {
          _lastKnownPosition = pos;
          _lastKnownPositionTrackId = currentItem?.id;
        }
      }
      if (p.playing && guard.accepted && pos.inMilliseconds > 1000) {
        persistPlaybackPosition(force: false);
      }
      // Early lookahead: wait until 18s or 45% so quick skips save data
      // (local/vault tracks still preload even in Data Saver).
      if (!kIsWeb && !_standbyPreloadAttempted) {
        final earlyByTime = pos.inSeconds >= 18;
        final earlyByPct = dur != null &&
            dur.inMilliseconds > 16000 &&
            pos.inMilliseconds >= (dur.inMilliseconds * 0.45);
        if (earlyByTime || earlyByPct) {
          _triggerEarlyStandbyPreload();
        }
      }

      // Mid-song lookahead: expand infinite radio before queue runs dry
      if (!_hasPrecachedMidpoint && pos.inSeconds >= 18) {
        if (dur == null || pos.inMilliseconds >= dur.inMilliseconds * 0.45) {
          _hasPrecachedMidpoint = true;
          if (!_dataSaver) {
            precacheUpcoming();
          }
          if (_infiniteRadio &&
              _state.currentIndex >= _state.queue.length - (_lookaheadWindow + 1)) {
            unawaited(_fetchAndAppendRadio());
          }
        }
      }

      // Retry standby preload & analysis fetch at 75% if earlier attempt hadn't landed
      if (!_hasPrecachedEightyPercent && dur != null && dur.inSeconds > 15) {
        if (pos.inMilliseconds >= (dur.inMilliseconds * 0.75)) {
          _hasPrecachedEightyPercent = true;
          final nextIdx = computeNextIndex();
          if (nextIdx != null && nextIdx < _state.queue.length) {
            final nextItem = _state.queue[nextIdx];
            final isLocalOrVault =
                _isDeviceLocalItem(nextItem) || _isDaemonLibraryLocal(nextItem.id);
            if (!_dataSaver) {
              precacheTrack(nextItem.id, prefetch: true);
            }
            if (!kIsWeb) {
              unawaited(_prefetchAudioFeaturesForPair(currentItem?.id, nextItem.id));
              if ((!_dataSaver || isLocalOrVault) && !_isStandbyReadyFor(nextItem)) {
                unawaited(_preloadStandbyHybrid(nextItem));
              }
            }
          }
        }
      }

      // Hybrid Smart Automix / Crossfade auto-trigger (YumaPlayer + BitChord + pyCrossfade)
      if (!kIsWeb &&
          !_isCrossfadingTrack &&
          _crossfadeEnabled &&
          _transitionMode != PlaybackTransitionMode.gapless &&
          _crossfadeDuration > 0 &&
          _state.repeat != PlaybackRepeat.one &&
          dur != null &&
          dur.inMilliseconds > ((_crossfadeDuration + 3) * 1000)) {
        final nextIdx = computeNextIndex();
        if (nextIdx != null && nextIdx < _state.queue.length) {
          final curItem = currentItem;
          final nextItem = _state.queue[nextIdx];
          final remainingMs = dur.inMilliseconds - pos.inMilliseconds;
          if (remainingMs > 200) {
            final plan = AutomixPlanner.build(
              outgoing: curItem != null ? _audioFeaturesCache[curItem.id] : null,
              incoming: _audioFeaturesCache[nextItem.id],
              outgoingDurationMs: dur.inMilliseconds,
              userDurationSec: _crossfadeDuration,
              mode: _transitionMode,
              remainingMs: remainingMs,
            );
            if (remainingMs <= plan.triggerRemainingMs) {
              if (_isStandbyReadyFor(nextItem)) {
                _isCrossfadingTrack = true;
                _activeAutomixPlan = plan;
                _lastSkipDirection = 1;
                unawaited(_performCrossfadeTransition(
                  nextIdx,
                  Duration(milliseconds: plan.blendDurationMs),
                  plan: plan,
                ));
              }
            }
          }
        }
      }
    });
  }

  bool _engineInitialized = false;

  /// Lazily initializes the engine (called from the music UI initState).
  Future<void> ensureInitialized() async {
    if (!isAvailable || loadTrackOverrideForTest != null) return;
    if (_engineInitialized && player != null) return;
    playbackEngine.onPlayerChanged = (_) {
      _bindPlayerStreams();
      notifyListeners();
    };
    playbackEngine.shouldAutoPlay = () => _userWantsPlay;
    playbackEngine.onCrossfadeChanged = (active) {
      if (!active) {
        _isCrossfadingTrack = false;
        _crossfadeTargetIndex = null;
        crossfadeProgressNotifier.value = 0.0;
        _activeAutomixPlan = null;
        mixTelemetry.value = const MixTelemetry();
      } else {
        mixTelemetry.value = MixTelemetry(
          isMixing: true,
          progress: crossfadeProgressNotifier.value,
          planLabel: _activeAutomixPlan?.label ?? 'Automix DJ · Bass-Swap',
        );
      }
      notifyListeners();
    };
    playbackEngine.onCrossfadeProgress = (progress) {
      if ((progress - crossfadeProgressNotifier.value).abs() >= 0.03 ||
          progress == 0.0 ||
          progress >= 1.0) {
        crossfadeProgressNotifier.value = progress;
      }
    };
    playbackEngine.onMixerTelemetry = (outIso, inIso, gainOut, gainIn) {
      if (playbackEngine.isCrossfading) {
        mixTelemetry.value = MixTelemetry(
          isMixing: true,
          progress: playbackEngine.crossfadeProgress,
          planLabel: _activeAutomixPlan?.label ?? 'Automix DJ · Bass-Swap',
          gainOut: gainOut,
          gainIn: gainIn,
          outLowDb: outIso.lowDb,
          outMidDb: outIso.midDb,
          outHighDb: outIso.highDb,
          inLowDb: inIso.lowDb,
          inMidDb: inIso.midDb,
          inHighDb: inIso.highDb,
        );
      } else if (mixTelemetry.value.isMixing) {
        mixTelemetry.value = const MixTelemetry();
      }
    };
    await playbackEngine.init();
    _bindPlayerStreams();
    _engineInitialized = true;
  }

  // ---------------------------------------------------------------- queue

  void setQueue(List<PlaybackItem> items, {int currentIndex = 0}) {
    final safeStart = items.isEmpty ? -1 : currentIndex.clamp(0, items.length - 1);
    _cancelPendingRapidSkip();
    _queueSessionToken++;
    _skipToken++;
    _peekedShuffleNextIndex = null;
    _playHistoryIds.clear();
    _state = _state.copyWith(queue: List.of(items), currentIndex: safeStart);
    notifyListeners();
  }

  Future<void> playQueue(List<PlaybackItem> items, {int startIndex = 0}) async {
    if (!isAvailable || items.isEmpty) return;
    if (!_engineInitialized && loadTrackOverrideForTest == null) {
      await ensureInitialized();
    }
    final safeStart = startIndex.clamp(0, items.length - 1);
    _cancelPendingRapidSkip();
    _queueSessionToken++;
    _skipToken++;
    _peekedShuffleNextIndex = null;
    _playHistoryIds.clear();
    _lastTrackSwitchAt = null;
    _state = _state.copyWith(queue: List.of(items), currentIndex: safeStart);
    notifyListeners();
    if (_infiniteRadio && safeStart >= _state.queue.length - (_lookaheadWindow + 1)) {
      unawaited(_fetchAndAppendRadio());
    }
    await _playAt(safeStart);
  }

  /// Plays a selected track immediately and seeds fresh YouTube Music radio
  /// recommendations into the Up Next queue in parallel so radio finishes
  /// while the first song loads.
  Future<void> playTrackAndStartRadio(PlaybackItem item) async {
    if (!isAvailable) return;
    if (!_engineInitialized && loadTrackOverrideForTest == null) {
      await ensureInitialized();
    }
    setQueue([item], currentIndex: 0);
    unawaited(_fetchAndAppendRadio());
    await _playAt(0);
  }

  /// Invoked when the user swipes the album cover carousel left/right to index [i].
  /// Updates skip direction, records shuffle play history, silences outgoing audio,
  /// and coalesces rapid flick bursts so intermediate tracks never stall playback.
  Future<void> playFromCoverSwipe(int i) async {
    if (!isAvailable) return;
    if (i < 0 || i >= _state.queue.length) return;
    final prevIdx = _state.currentIndex;
    if (i == prevIdx && (isPlaying || _isLoadingTrack) && _playbackError == null) {
      return;
    }
    final dir = i >= prevIdx ? 1 : -1;
    _lastSkipDirection = dir;
    _recordCurrentTrackTelemetry(skipped: true);
    if (prevIdx >= 0 && prevIdx < _state.queue.length && prevIdx != i) {
      _recordPlayHistory(_state.queue[prevIdx].id);
    }
    await playAt(
      i,
      fromCoverSwipe: true,
      skipDirection: dir,
      recordHistory: false,
    );
  }

  Future<void> playAt(
    int i, {
    bool isAutoSkip = false,
    bool fromCoverSwipe = false,
    int? skipDirection,
    bool recordHistory = true,
  }) async {
    if (!isAvailable) return;
    if (i < 0 || i >= _state.queue.length) return;
    if (!_engineInitialized && loadTrackOverrideForTest == null) {
      await ensureInitialized();
      if (i < 0 || i >= _state.queue.length) return;
    }

    final prevIdx = _state.currentIndex;
    if (recordHistory &&
        !isAutoSkip &&
        prevIdx >= 0 &&
        prevIdx < _state.queue.length &&
        prevIdx != i) {
      _recordPlayHistory(_state.queue[prevIdx].id);
    }
    if (skipDirection != null) {
      _lastSkipDirection = skipDirection;
    } else if (prevIdx >= 0 && prevIdx != i) {
      _lastSkipDirection = i > prevIdx ? 1 : -1;
    }

    final now = DateTime.now();
    final burstWindow =
        rapidSkipBurstWindowForTest ?? const Duration(milliseconds: 280);
    final coalesceDelay =
        rapidSkipCoalesceDelayForTest ?? const Duration(milliseconds: 160);
    final isRapidBurst = !isAutoSkip &&
        _lastTrackSwitchAt != null &&
        now.difference(_lastTrackSwitchAt!) < burstWindow;
    _lastTrackSwitchAt = now;

    _cancelPendingRapidSkip();
    _skipToken++;
    _peekedShuffleNextIndex = null;
    if (!isAutoSkip) {
      _consecutiveFailures = 0;
      _playbackError = null;
    }
    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    _state = _state.copyWith(currentIndex: i);
    _optimisticPlaying = true;
    _userWantsPlay = true;
    _isLoadingTrack = true;

    // Immediately silence outgoing audio when switching to a track that isn't
    // already primed on standby so the previous song never bleeds underneath.
    final targetItem = _state.queue[i];
    if (loadTrackOverrideForTest == null) {
      playbackEngine.cancelCrossfade();
      if (!_isStandbyReadyFor(targetItem)) {
        playbackEngine.silenceActiveForSwitch();
      }
    }

    // Invalidate any in-flight load of a previous track right away on frame 0.
    final pendingToken = ++_playToken;
    notifyListeners();

    if (isRapidBurst && coalesceDelay > Duration.zero) {
      final completer = Completer<void>();
      _coalescedLoadCompleter = completer;
      _rapidSkipTimer = Timer(coalesceDelay, () {
        _rapidSkipTimer = null;
        if (pendingToken != _playToken ||
            !_userWantsPlay ||
            i < 0 ||
            i >= _state.queue.length) {
          if (!completer.isCompleted) completer.complete();
          return;
        }
        _playAt(i, isAutoSkip: isAutoSkip).whenComplete(() {
          if (!completer.isCompleted) completer.complete();
        });
      });
      await completer.future;
      return;
    }

    await _playAt(i, isAutoSkip: isAutoSkip);
  }

  void _persistLastTrackMeta(PlaybackItem item, {required bool resetPosition}) {
    _persistMetaTimer?.cancel();
    _persistMetaTimer = Timer(const Duration(milliseconds: 350), () {
      _persistMetaTimer = null;
      SharedPreferences.getInstance().then((p) {
        p.setString('music_last_track_id', item.id);
        p.setString('music_last_track_url', item.url);
        p.setString('music_last_track_title', item.title);
        p.setString('music_last_track_artist', item.artist);
        p.setString('music_last_track_artist_id', item.artistId);
        p.setString('music_last_track_thumbnail', item.thumbnail);
        p.setString('music_last_track_album', item.album);
        p.setString('music_last_track_album_id', item.albumId);
        p.setString('music_last_track_genre', item.genre);
        p.setString('music_last_track_filepath', item.filePath);
        if (resetPosition) {
          p.setInt('music_last_track_position_ms', 0);
        }
      }).catchError((_) => null);
    });
  }

  void _updateActiveStreamMetadataForItem(PlaybackItem item) {
    if (item.id.startsWith('phone_') || item.id.startsWith('local_')) {
      _activeStreamType = 'LOCAL';
      _activeBitrate = 320000;
    } else if (item.url.contains('/offline/') || MusicRepository.instance.isOffline(item.id)) {
      _activeStreamType = 'OFFLINE';
      _activeBitrate = 320000;
    } else if (_isDaemonLibraryLocal(item.id)) {
      _activeStreamType = 'VAULT';
      _activeBitrate = 320000;
    } else {
      _activeStreamType = 'OPUS';
      _activeBitrate = 160000;
    }
  }

  /// Prepares the optimal direct playback target for a resolved YouTube stream:
  /// 1. True direct DASH `.mpd` manifest (zero audio bytes proxied) when
  ///    `initRange`/`indexRange` are available and [allowDashMpd] is true.
  /// 2. Direct HLS manifest URL when available.
  /// 3. Hardened `&range=` loopback chunked proxy with automatic `onRefresh`.
  Future<({String url, Map<String, String>? headers, bool usedDashMpd})>
      _prepareDirectStream(
    PlaybackItem item,
    DirectAudioStream direct, {
    bool allowDashMpd = true,
  }) async {
    if (allowDashMpd && direct.hasDashRanges) {
      final mpdUrl = await DirectChunkedStreamProxy.instance
          .registerDashMpd(direct, videoId: item.id);
      if (mpdUrl != null) {
        _directProxyUrlsByTrackId[item.id] = mpdUrl;
        return (url: mpdUrl, headers: direct.headers, usedDashMpd: true);
      }
    }
    if (direct.hlsManifestUrl.isNotEmpty) {
      _directProxyUrlsByTrackId[item.id] = direct.hlsManifestUrl;
      return (
        url: direct.hlsManifestUrl,
        headers: direct.headers,
        usedDashMpd: false,
      );
    }
    final proxyUrl = await DirectChunkedStreamProxy.instance.register(
      direct,
      videoId: item.id,
      onRefresh: () => DirectYouTubeStreamResolver.instance
          .invalidateAndResolve(item.id, dataSaver: _dataSaver),
    );
    if (proxyUrl != null) {
      _directProxyUrlsByTrackId[item.id] = proxyUrl;
      return (url: proxyUrl, headers: null, usedDashMpd: false);
    }
    _directProxyUrlsByTrackId[item.id] = direct.url;
    return (url: direct.url, headers: direct.headers, usedDashMpd: false);
  }

  int _playToken = 0;

  bool _isRemoteStreamUrl(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  String _shortErrorReason(Object error, {bool isDirect = false}) {
    if (error is TimeoutException) {
      return isDirect ? 'Timed out (direct)' : 'Timed out (server)';
    }
    if (error is StateError && error.message.trim().isNotEmpty) {
      return error.message.trim();
    }
    final msg = error.toString();
    final lower = msg.toLowerCase();
    if (msg.contains('401') || lower.contains('unauthorized')) {
      return 'Session expired (401)';
    }
    if (msg.contains('403')) {
      return isDirect ? 'Direct stream blocked (403)' : 'Stream expired (403)';
    }
    if (msg.contains('502') || msg.contains('503')) return 'Stream unavailable';
    if (msg.contains('404')) return 'Track not found';
    if (msg.contains('SocketException') || msg.contains('Connection refused')) {
      return isDirect ? 'Direct connection failed' : 'Server unreachable';
    }
    return isDirect ? 'Direct playback failed' : 'Playback failed';
  }

  /// Explicitly retries the current track after a failure, clearing any cached
  /// negative unplayable entry so the user can force a fresh resolution.
  Future<void> retryCurrentTrack() async {
    final idx = _state.currentIndex;
    if (idx < 0 || idx >= _state.queue.length) return;
    final item = _state.queue[idx];
    DirectYouTubeStreamResolver.instance.evict(item.id);
    _warmedTrackIds.remove(item.id);
    _directProxyUrlsByTrackId.remove(item.id);
    _serverPreferredTrackIds.remove(item.id);
    await playAt(idx, recordHistory: false);
  }

  Future<void> _playAt(
    int i, {
    bool isAutoSkip = false,
    bool isSeekRecovery = false,
    bool forceDirectRefresh = false,
    bool preferServer = false,
  }) async {
    if (i < 0 || i >= _state.queue.length) return;
    final token = ++_playToken;
    final item = _state.queue[i];
    _userWantsPlay = true;
    _isLoadingTrack = true;
    _optimisticPlaying = true;
    _hasPrecachedMidpoint = false;
    _hasPrecachedEightyPercent = false;
    _standbyPreloadAttempted = false;
    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    if (!isSeekRecovery) {
      _peekedShuffleNextIndex = null;
      _pendingSeekTarget = null;
      _pendingSeekAt = null;
      _seekGuardTarget = null;
      _seekGuardUntil = null;
      _seekGen++;
      _lastKnownPosition = Duration.zero;
      _lastKnownPositionTrackId = item.id;
      _seekRecoveryCountForTrack = 0;
      _rejectedDirectClientsForTrack.clear();
      _activeDirectClientName = null;
      _lastErrorSignature = null;
      _lastErrorHandledAt = null;
    }
    if (!isAutoSkip) {
      _playbackError = null;
      _consecutiveFailures = 0;
    }

    if (loadTrackOverrideForTest != null) {
      notifyListeners();
      try {
        await loadTrackOverrideForTest!(i, item, token, isAutoSkip: isAutoSkip);
        if (token != _playToken) return;
        _isLoadingTrack = false;
        _optimisticPlaying = true;
        _playbackError = null;
        _consecutiveFailures = 0;
        notifyListeners();
      } catch (e) {
        if (token == _playToken) {
          await _handlePlaybackFailure(
            token,
            i,
            item,
            e,
            isAutoSkip: isAutoSkip,
          );
        }
      }
      return;
    }

    // Fast cancel any ongoing crossfades and immediately silence outgoing audio
    // if standby is not primed for this target so the previous song never bleeds.
    playbackEngine.cancelCrossfade();
    if (!isSeekRecovery && !_isStandbyReadyFor(item)) {
      playbackEngine.silenceActiveForSwitch();
    }

    final playUrl = _resolvePlaybackUrl(item);

    // Persist last played track for cold start resume (debounced to avoid disk thrash during rapid skips)
    final shouldResetSavedPos = _pendingResumeTrackId != item.id;
    _persistLastTrackMeta(item, resetPosition: shouldResetSavedPos);
    _updateActiveStreamMetadataForItem(item);

    // Apply any already-cached metadata/cover immediately on frame 0
    _applyMetadataHeal(
      i,
      token,
      meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(item.id),
    );
    notifyListeners();

    // Ensure infinite radio expands immediately on any single-track or near-end playback
    // regardless of whether the track streams directly or via the daemon.
    if (_infiniteRadio && i >= _state.queue.length - (_lookaheadWindow + 1)) {
      unawaited(_fetchAndAppendRadio());
    }

    // Promote standby player immediately ONLY if confirmed ready (0ms transition!)
    if (!isSeekRecovery) {
      final standbyUrl = _readyStandbyUrlFor(item);
      if (standbyUrl != null) {
        final swapped = await playbackEngine.switchToStandbyIfPreloaded(
          standbyUrl,
          trackId: item.id,
        );
        if (swapped && token == _playToken) {
          final directCached = DirectYouTubeStreamResolver.instance.getCached(item.id);
          final directProxyUrl = _directProxyUrlsByTrackId[item.id];
          final usedDirect = (directCached != null &&
                  (standbyUrl == directCached.url ||
                      (directCached.hlsManifestUrl.isNotEmpty &&
                          standbyUrl == directCached.hlsManifestUrl))) ||
              (directProxyUrl != null && standbyUrl == directProxyUrl);
          if (usedDirect) {
            _activeStreamType = 'DIRECT';
            _activeDirectClientName = directCached?.clientName;
            _activeBitrate = directCached?.bitrate ?? 160000;
            if (!_dataSaver) {
              _directPendingServerCacheIds.add(item.id);
            }
          }
          _applyMetadataHeal(
            i,
            token,
            direct: directCached,
            meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(item.id),
          );
          _isLoadingTrack = false;
          _optimisticPlaying = null;
          _playbackError = null;
          _consecutiveFailures = 0;
          _flushDeferredPrecache();
          notifyListeners();
          _precacheNext(i);
          final latest = (i >= 0 && i < _state.queue.length) ? _state.queue[i] : item;
          _enrichTrackMetadata(latest, i, token);
          return;
        }
      }
    }

    String targetUrl = playUrl;
    Map<String, String>? targetHeaders;
    bool usingDirectStream = false;
    bool usedDirectMpd = false;
    DirectAudioStream? activeDirectStream;

    final isLocalOrOffline = _isDeviceLocalItem(item);
    final isDaemonLocal = _isDaemonLibraryLocal(item.id);
    bool streamResolved = kIsWeb || isLocalOrOffline || isDaemonLocal;
    final useServerFirst =
        preferServer || (!forceDirectRefresh && _serverPreferredTrackIds.contains(item.id));

    // Start watchdog before network resolution so stuck resolvers can never hang the UI.
    _startWatchdog(token, i, item, isAutoSkip: isAutoSkip);

    if (!kIsWeb && !isLocalOrOffline && !isDaemonLocal) {
      // Step 1: Fast disk-cache check (skipped when explicitly forcing a fresh
      // direct PO-token retry after a mid-track 403).
      final serverHit = forceDirectRefresh
          ? null
          : await _checkServerDiskCache(
              item.id,
              timeout: useServerFirst
                  ? const Duration(milliseconds: 1500)
                  : const Duration(milliseconds: 350),
            );
      if (token != _playToken) return;
      if (serverHit != null) {
        targetUrl = serverHit.url;
        streamResolved = true;
        _activeStreamType = serverHit.streamType;
        _activeDirectClientName = null;
        _activeBitrate = serverHit.streamType == 'VAULT' ? 320000 : 160000;
        notifyListeners();
      } else if (useServerFirst) {
        // Recovery tier 2: server live proxy first when direct retries exhausted.
        final warmed = await _warmStreamForPlayback(item, forceFetchUrl: true)
            .timeout(const Duration(seconds: 8), onTimeout: () => null);
        if (token != _playToken) return;
        if (warmed != null) {
          targetUrl = warmed.url;
          streamResolved = true;
          _activeDirectClientName = null;
          if (warmed.streamType.isNotEmpty) _activeStreamType = warmed.streamType;
          if (warmed.bitrate > 0) _activeBitrate = warmed.bitrate;
          notifyListeners();
        } else if (DirectYouTubeStreamResolver.isYouTubeVideoId(item.id)) {
          final direct = await DirectYouTubeStreamResolver.instance.resolve(
            item.id,
            dataSaver: _dataSaver,
            forcePoRefresh: true,
          );
          if (token != _playToken) return;
          _applyMetadataHeal(
            i,
            token,
            direct: direct,
            meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(item.id),
          );
          if (direct != null) {
            activeDirectStream = direct;
            final prepared = await _prepareDirectStream(item, direct);
            if (token != _playToken) return;
            targetUrl = prepared.url;
            targetHeaders = prepared.headers;
            usedDirectMpd = prepared.usedDashMpd;
            usingDirectStream = true;
            streamResolved = true;
            _activeStreamType = 'DIRECT';
            _activeDirectClientName = direct.clientName;
            _activeBitrate = direct.bitrate;
            notifyListeners();
          }
        }
      } else if (DirectYouTubeStreamResolver.isYouTubeVideoId(item.id)) {
        // Step 2: True direct YouTube stream (VISIONOS zero-PO fast path, then
        // BotGuard PO-attested WEB_REMIX / MWEB, WEB_SAFARI HLS, or server
        // yt-dlp direct-url JSON with zero audio bytes proxied).
        final direct = forceDirectRefresh
            ? await DirectYouTubeStreamResolver.instance.invalidateAndResolve(
                item.id,
                dataSaver: _dataSaver,
                excludeClients: _rejectedDirectClientsForTrack,
                forcePoRefresh: true,
              )
            : await DirectYouTubeStreamResolver.instance
                .resolve(item.id, dataSaver: _dataSaver);
        if (token != _playToken) return;
        _applyMetadataHeal(
          i,
          token,
          direct: direct,
          meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(item.id),
        );
        if (direct != null) {
          activeDirectStream = direct;
          final prepared = await _prepareDirectStream(item, direct);
          if (token != _playToken) return;
          targetUrl = prepared.url;
          targetHeaders = prepared.headers;
          usedDirectMpd = prepared.usedDashMpd;
          usingDirectStream = true;
          streamResolved = true;
          _activeStreamType = 'DIRECT';
          _activeDirectClientName = direct.clientName;
          _activeBitrate = direct.bitrate;
          if (!_dataSaver) {
            _directPendingServerCacheIds.add(item.id);
          }
          notifyListeners();
        } else {
          // Fast-fail immediately if YouTube confirmed the video is permanently
          // unplayable (private, removed, copyright/region blocked) — never burn
          // another 10-20s retrying the server proxy.
          final terminalReason =
              DirectYouTubeStreamResolver.instance.getUnplayableReason(item.id);
          if (terminalReason != null && !forceDirectRefresh) {
            await _handlePlaybackFailure(
              token,
              i,
              item,
              StateError(terminalReason),
              isAutoSkip: isAutoSkip,
              isDirect: true,
              keepUnplayableCache: true,
            );
            return;
          }
          // Step 3: Direct extraction unavailable — fall back to server disk cache / live proxy.
          final lateCache = forceDirectRefresh
              ? await _checkServerDiskCache(
                  item.id,
                  timeout: const Duration(milliseconds: 1200),
                )
              : null;
          if (token != _playToken) return;
          if (lateCache != null) {
            targetUrl = lateCache.url;
            streamResolved = true;
            _activeStreamType = lateCache.streamType;
            _activeDirectClientName = null;
            _activeBitrate = lateCache.streamType == 'VAULT' ? 320000 : 160000;
            notifyListeners();
          } else {
            final warmed = await _warmStreamForPlayback(item, forceFetchUrl: true);
            if (token != _playToken) return;
            if (warmed != null) {
              targetUrl = warmed.url;
              streamResolved = true;
              _activeDirectClientName = null;
              if (warmed.streamType.isNotEmpty) _activeStreamType = warmed.streamType;
              if (warmed.bitrate > 0) _activeBitrate = warmed.bitrate;
              notifyListeners();
            }
          }
        }
      } else {
        final warmed = await _warmStreamForPlayback(item, forceFetchUrl: true);
        if (token != _playToken) return;
        if (warmed != null) {
          targetUrl = warmed.url;
          streamResolved = true;
          _activeDirectClientName = null;
          if (warmed.streamType.isNotEmpty) _activeStreamType = warmed.streamType;
          if (warmed.bitrate > 0) _activeBitrate = warmed.bitrate;
          notifyListeners();
        }
      }

      if (token != _playToken) return;

      // If direct resolution AND server warm-up both failed to locate a stream,
      // fail fast here instead of stalling another 15s inside playbackEngine.setUrl.
      if (!streamResolved) {
        final terminalReason =
            DirectYouTubeStreamResolver.instance.getUnplayableReason(item.id);
        await _handlePlaybackFailure(
          token,
          i,
          item,
          StateError(terminalReason ?? 'Stream unavailable'),
          isAutoSkip: isAutoSkip,
          isDirect: false,
          keepUnplayableCache: terminalReason != null,
        );
        return;
      }

      // If placeholder title/artist OR empty cover remain after stream selection, heal in background.
      final latestItem = (i >= 0 && i < _state.queue.length) ? _state.queue[i] : item;
      if (DirectYouTubeStreamResolver.isPlaceholderTitle(latestItem.title, latestItem.id) ||
          DirectYouTubeStreamResolver.isPlaceholderArtist(latestItem.artist) ||
          latestItem.thumbnail.trim().isEmpty) {
        unawaited(_healPlaceholderMetadata(latestItem, i, token));
      }
    }

    final seekGenAtLoad = _seekGen;
    final resumeTarget =
        (_pendingResumeTrackId == item.id && _pendingResumePositionMs > 500)
            ? Duration(milliseconds: _pendingResumePositionMs)
            : null;

    Object? lastError;
    // Direct MPD gets: MPD -> hardened chunked proxy -> server proxy (3 attempts).
    // Direct non-MPD gets: direct -> server proxy (2 attempts). Server gets 1 bounded attempt.
    final maxAttempts = _isRemoteStreamUrl(targetUrl)
        ? (usingDirectStream ? (usedDirectMpd ? 3 : 2) : 1)
        : 1;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      final attemptTimeout = loadTimeout;
      _startWatchdog(token, i, item, isAutoSkip: isAutoSkip);
      try {
        await playbackEngine
            .setUrl(
              targetUrl,
              autoPlay: _userWantsPlay,
              timeout: attemptTimeout,
              headers: targetHeaders,
              initialPosition: resumeTarget,
            )
            .timeout(attemptTimeout);
        if (token != _playToken) return;

        lastError = null;
        if (resumeTarget != null) {
          _pendingResumeTrackId = null;
          _pendingResumePositionMs = 0;
          final curPos = player?.position ?? Duration.zero;
          if (seekGenAtLoad == _seekGen &&
              (curPos - resumeTarget).abs() > const Duration(seconds: 2)) {
            try {
              await playbackEngine.seek(resumeTarget);
            } catch (e) {
              debugPrint('Music resume seek note: $e');
            }
          }
        } else if (_pendingResumeTrackId != null) {
          _pendingResumeTrackId = null;
          _pendingResumePositionMs = 0;
        }
        if (_userWantsPlay) {
          final latestItem =
              (i >= 0 && i < _state.queue.length) ? _state.queue[i] : item;
          _enrichTrackMetadata(latestItem, i, token);
          if (!usingDirectStream) {
            _precacheNext(i);
          } else if (_infiniteRadio &&
              i >= _state.queue.length - (_lookaheadWindow + 1)) {
            unawaited(_fetchAndAppendRadio());
          }
        }
        break;
      } catch (e) {
        _watchdogTimer?.cancel();
        if (token != _playToken ||
            !_userWantsPlay ||
            PlaybackEngine.isInterruptedLoadError(e)) {
          return;
        }
        lastError = e;
        debugPrint(
            'Music playback setUrl attempt ${attempt + 1}/$maxAttempts (direct=$usingDirectStream, mpd=$usedDirectMpd) failed: $e');
        if (token != _playToken || !_userWantsPlay) return;
        if (attempt + 1 < maxAttempts) {
          if (usingDirectStream && usedDirectMpd && activeDirectStream != null) {
            // DASH MPD wasn't accepted by this platform player — fall back cleanly
            // to the hardened `&range=` loopback chunked proxy before server proxy.
            usedDirectMpd = false;
            final fallbackDirect = await _prepareDirectStream(
              item,
              activeDirectStream,
              allowDashMpd: false,
            );
            if (token != _playToken || !_userWantsPlay) return;
            targetUrl = fallbackDirect.url;
            targetHeaders = fallbackDirect.headers;
            continue;
          }
          if (usingDirectStream) {
            // Direct stream failed (e.g. 403/network): evict and fall back cleanly to server proxy.
            DirectYouTubeStreamResolver.instance.evict(item.id);
            _directProxyUrlsByTrackId.remove(item.id);
            _directPendingServerCacheIds.remove(item.id);
            usingDirectStream = false;
            usedDirectMpd = false;
            targetHeaders = null;
            targetUrl = playUrl;
            _activeStreamType = 'OPUS';
            notifyListeners();
            final warmed = await _warmStreamForPlayback(item, forceFetchUrl: true);
            if (token != _playToken || !_userWantsPlay) return;
            if (warmed != null) {
              targetUrl = warmed.url;
              if (warmed.streamType.isNotEmpty) _activeStreamType = warmed.streamType;
              if (warmed.bitrate > 0) _activeBitrate = warmed.bitrate;
              notifyListeners();
            } else {
              // Server could not resolve a fallback stream either — stop immediately.
              break;
            }
          }
        }
      }
    }

    if (lastError != null && token == _playToken) {
      await _handlePlaybackFailure(
        token,
        i,
        item,
        lastError,
        isAutoSkip: isAutoSkip,
        isDirect: usingDirectStream,
      );
    }
  }

  /// Replaces placeholder `Track <id>` / `Unknown Artist` metadata in the queue,
  /// repository cache, and persisted resume preferences when real details arrive.
  void _applyMetadataHeal(
    int i,
    int token, {
    DirectAudioStream? direct,
    DirectVideoMetadata? meta,
  }) {
    if (token != _playToken || i < 0 || i >= _state.queue.length) return;
    final current = _state.queue[i];
    final known = MusicRepository.instance.getTrackMetadata(current.id);

    final candidateTitle = (direct?.title.trim().isNotEmpty == true)
        ? direct!.title.trim()
        : (meta?.title.trim().isNotEmpty == true)
            ? meta!.title.trim()
            : (known != null && !DirectYouTubeStreamResolver.isPlaceholderTitle(known.title, known.id)
                ? known.title.trim()
                : '');
    final candidateArtist = (direct?.artist.trim().isNotEmpty == true)
        ? direct!.artist.trim()
        : (meta?.artist.trim().isNotEmpty == true)
            ? meta!.artist.trim()
            : (known != null && !DirectYouTubeStreamResolver.isPlaceholderArtist(known.artist)
                ? known.artist.trim()
                : '');
    final candidateThumb = (direct?.thumbnailUrl.trim().isNotEmpty == true)
        ? direct!.thumbnailUrl.trim()
        : (meta?.thumbnailUrl.trim().isNotEmpty == true)
            ? meta!.thumbnailUrl.trim()
            : (known?.thumbnail.trim().isNotEmpty == true ? known!.thumbnail.trim() : '');
    final candidateDuration = (direct?.durationSec ?? 0) > 0
        ? direct!.durationSec
        : ((meta?.durationSec ?? 0) > 0 ? meta!.durationSec : (known?.duration.round() ?? 0));

    final nextTitle = (DirectYouTubeStreamResolver.isPlaceholderTitle(current.title, current.id) &&
            candidateTitle.isNotEmpty)
        ? candidateTitle
        : current.title;
    final nextArtist = (DirectYouTubeStreamResolver.isPlaceholderArtist(current.artist) &&
            candidateArtist.isNotEmpty)
        ? candidateArtist
        : current.artist;
    final nextThumb = (_isLowResCoverUrl(current.thumbnail) && candidateThumb.isNotEmpty)
        ? candidateThumb
        : current.thumbnail;

    if (nextTitle == current.title &&
        nextArtist == current.artist &&
        nextThumb == current.thumbnail) {
      return;
    }

    final healed = current.copyWith(
      title: nextTitle,
      artist: nextArtist,
      thumbnail: nextThumb,
    );
    final newQ = List<PlaybackItem>.from(_state.queue);
    newQ[i] = healed;
    _state = _state.copyWith(queue: newQ);

    MusicRepository.instance.rememberTrack(
      MusicTrack(
        id: healed.id,
        title: healed.title,
        artist: healed.artist,
        album: healed.album,
        thumbnail: healed.thumbnail,
        thumbnailUrl: healed.thumbnail,
        duration: candidateDuration.toDouble(),
      ),
    );

    if (i == _state.currentIndex) {
      SharedPreferences.getInstance().then((p) {
        p.setString('music_last_track_title', healed.title);
        p.setString('music_last_track_artist', healed.artist);
        p.setString('music_last_track_thumbnail', healed.thumbnail);
      }).catchError((_) => null);
    }
    notifyListeners();
  }

  Future<void> _healPlaceholderMetadata(PlaybackItem item, int i, int token) async {
    if (kIsWeb || !DirectYouTubeStreamResolver.isYouTubeVideoId(item.id)) return;
    _applyMetadataHeal(
      i,
      token,
      meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(item.id),
    );
    final current = (i >= 0 && i < _state.queue.length) ? _state.queue[i] : item;
    if (!DirectYouTubeStreamResolver.isPlaceholderTitle(current.title, current.id) &&
        !DirectYouTubeStreamResolver.isPlaceholderArtist(current.artist) &&
        current.thumbnail.trim().isNotEmpty) {
      return;
    }
    final meta = await DirectYouTubeStreamResolver.instance.fetchMetadata(item.id);
    if (meta != null && token == _playToken) {
      _applyMetadataHeal(i, token, meta: meta);
    }
  }

  /// True when the standby deck is confirmed ready for [item] (by track ID first,
  /// avoiding signed vs unsigned URL mismatches, then URL fallback).
  bool _isStandbyReadyFor(PlaybackItem item) => _readyStandbyUrlFor(item) != null;

  /// Returns whichever URL (trackId-matched preloaded URL, server proxy/vault,
  /// loopback DASH/chunked direct proxy, or cached direct YouTube stream) is
  /// currently confirmed ready on the standby deck, or `null`.
  String? _readyStandbyUrlFor(PlaybackItem item) {
    if (item.id.isNotEmpty && playbackEngine.isStandbyReadyForTrack(item.id)) {
      return playbackEngine.preloadedUrl ?? _resolvePlaybackUrl(item);
    }
    final proxyUrl = _resolvePlaybackUrl(item);
    if (playbackEngine.isStandbyReadyFor(proxyUrl)) return proxyUrl;
    final loopbackUrl = _directProxyUrlsByTrackId[item.id];
    if (loopbackUrl != null && playbackEngine.isStandbyReadyFor(loopbackUrl)) {
      return loopbackUrl;
    }
    final directCached = DirectYouTubeStreamResolver.instance.getCached(item.id);
    if (directCached != null) {
      if (directCached.hlsManifestUrl.isNotEmpty &&
          playbackEngine.isStandbyReadyFor(directCached.hlsManifestUrl)) {
        return directCached.hlsManifestUrl;
      }
      if (playbackEngine.isStandbyReadyFor(directCached.url)) {
        return directCached.url;
      }
    }
    return null;
  }

  Future<void> _handlePlaybackFailure(
    int token,
    int failedIndex,
    PlaybackItem item,
    Object error, {
    bool isAutoSkip = false,
    bool isDirect = false,
    bool keepUnplayableCache = false,
  }) async {
    if (token != _playToken) return;
    _watchdogTimer?.cancel();
    _isLoadingTrack = false;
    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    _optimisticPlaying = null;

    if (loadTrackOverrideForTest == null) {
      try {
        await playbackEngine.stop().timeout(const Duration(milliseconds: 1500));
      } catch (_) {}
    }

    if (token != _playToken) return;

    final reason = _shortErrorReason(error, isDirect: isDirect);
    _consecutiveFailures++;
    // The cached stream URL may be stale: resolve it again on the next try,
    // unless YouTube already reported a terminal unplayable reason.
    _warmedTrackIds.remove(item.id);
    _directPendingServerCacheIds.remove(item.id);
    _directProxyUrlsByTrackId.remove(item.id);
    if (!keepUnplayableCache) {
      DirectYouTubeStreamResolver.instance.evict(item.id);
    }

    // Only auto-skip during background/auto-advance playback — never silently
    // jump past a track the user explicitly tapped before it ever started.
    if (isAutoSkip && _userWantsPlay && _consecutiveFailures <= maxConsecutiveAutoSkips) {
      final nextIdx = computeNextIndex(fromIndex: failedIndex);
      if (nextIdx != null && nextIdx != failedIndex && nextIdx < _state.queue.length) {
        debugPrint('Music auto-skipping "${item.title}" ($reason) -> index $nextIdx');
        _playbackError = 'Skipped "${item.title}" ($reason)';
        _state = _state.copyWith(currentIndex: nextIdx);
        notifyListeners();
        await _playAt(nextIdx, isAutoSkip: true);
        return;
      }
    }

    _userWantsPlay = false;
    _playbackError = 'Could not play "${item.title}": $reason';
    notifyListeners();
  }

  /// Returns a guaranteed display thumbnail for [item], synthesizing YouTube's
  /// `hqdefault.jpg` URL whenever a YouTube track arrives with an empty thumbnail.
  static String fallbackThumbnailForItem(PlaybackItem item) {
    final trimmed = item.thumbnail.trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (DirectYouTubeStreamResolver.isYouTubeVideoId(item.id)) {
      return 'https://i.ytimg.com/vi/${item.id.trim()}/hqdefault.jpg';
    }
    return '';
  }

  static bool _isLowResCoverUrl(String url) {
    final trimmed = url.trim().toLowerCase();
    if (trimmed.isEmpty) return true;
    if (trimmed.contains('maxresdefault')) return false;
    return trimmed.contains('hqdefault') ||
        trimmed.contains('sddefault') ||
        trimmed.contains('mqdefault') ||
        trimmed.contains('/default.');
  }

  /// Concurrently enriches missing metadata and low-res artwork in the background
  /// via the daemon's `metadata_only=1` fast path without resolving audio streams.
  Future<void> _enrichTrackMetadata(PlaybackItem item, int i, int token) async {
    if (kIsWeb || !ApiClient.hasInstance) return;
    if (_isDeviceLocalItem(item)) return;
    final missingCover = item.thumbnail.trim().isEmpty;
    final needsCover = _isLowResCoverUrl(item.thumbnail);
    final needsAlbum = item.album.trim().isEmpty;
    final needsGenre = item.genre.trim().isEmpty;
    final needsYear = item.year <= 0;
    if (!needsCover && !needsAlbum && !needsGenre && !needsYear) return;
    if (_dataSaver && !missingCover && !needsAlbum && !needsGenre) return;

    try {
      final albumParam = item.album.trim().isNotEmpty
          ? '&album=${Uri.encodeComponent(item.album.trim())}'
          : '';
      final resolveUri =
          '/api/v1/music/resolve?metadata_only=1&id=${Uri.encodeComponent(item.id)}&title=${Uri.encodeComponent(item.title)}&artist=${Uri.encodeComponent(item.artist)}$albumParam';
      final res = await ApiClient.instance
          .getDaemon(resolveUri)
          .timeout(const Duration(milliseconds: 3500));
      if (token != _playToken ||
          i < 0 ||
          i >= _state.queue.length ||
          _state.queue[i].id != item.id) {
        return;
      }
      if (res is Map) {
        final enrichedCover = res['cover_art_url']?.toString().trim() ?? '';
        final enrichedAlbum = res['album']?.toString().trim() ?? '';
        final enrichedGenre = res['genre']?.toString().trim() ?? '';
        final enrichedYear = (res['year'] as num?)?.toInt() ?? 0;

        final current = _state.queue[i];
        final nextThumb = (_isLowResCoverUrl(current.thumbnail) &&
                enrichedCover.isNotEmpty)
            ? enrichedCover
            : current.thumbnail;
        final nextAlbum =
            (current.album.trim().isEmpty && enrichedAlbum.isNotEmpty)
                ? enrichedAlbum
                : current.album;
        final nextGenre =
            (current.genre.trim().isEmpty && enrichedGenre.isNotEmpty)
                ? enrichedGenre
                : current.genre;
        final nextYear = (current.year <= 0 && enrichedYear > 0)
            ? enrichedYear
            : current.year;

        if (nextThumb != current.thumbnail ||
            nextAlbum != current.album ||
            nextGenre != current.genre ||
            nextYear != current.year) {
          final updated = current.copyWith(
            thumbnail: nextThumb,
            album: nextAlbum,
            genre: nextGenre,
            year: nextYear,
          );
          final newQ = List<PlaybackItem>.from(_state.queue);
          newQ[i] = updated;
          _state = _state.copyWith(queue: newQ);
          MusicRepository.instance.rememberTrack(
            MusicTrack(
              id: updated.id,
              title: updated.title,
              artist: updated.artist,
              album: updated.album,
              thumbnail: updated.thumbnail,
              thumbnailUrl: updated.thumbnail,
              genre: updated.genre,
              year: updated.year > 0 ? updated.year : null,
              duration: (player?.duration?.inSeconds ?? 0).toDouble(),
            ),
          );
          if (i == _state.currentIndex) {
            _persistLastTrackMeta(updated, resetPosition: false);
          }
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('Music metadata enrich note: $e');
    }
  }

  /// Executes an Equal-Power DJ Crossfade or Hybrid Smart Automix transition.
  Future<void> _performCrossfadeTransition(
    int nextIdx,
    Duration duration, {
    AutomixPlan? plan,
  }) async {
    if (nextIdx < 0 || nextIdx >= _state.queue.length) {
      _isCrossfadingTrack = false;
      _crossfadeTargetIndex = null;
      return;
    }
    final transitionToken = ++_playToken;
    _crossfadeTargetIndex = nextIdx;
    final nextItem = _state.queue[nextIdx];
    _recordCurrentTrackTelemetry(skipped: false);

    final nextUrl = _readyStandbyUrlFor(nextItem);
    if (nextUrl != null) {
      final directCached = DirectYouTubeStreamResolver.instance.getCached(nextItem.id);
      final directProxyUrl = _directProxyUrlsByTrackId[nextItem.id];
      final usedDirect = (directCached != null &&
              (nextUrl == directCached.url ||
                  (directCached.hlsManifestUrl.isNotEmpty &&
                      nextUrl == directCached.hlsManifestUrl))) ||
          (directProxyUrl != null && nextUrl == directProxyUrl);
      bool started = false;
      try {
        started = await playbackEngine.startCrossfade(
          duration: duration,
          mode: duration.inMilliseconds <= 0
              ? PlaybackTransitionMode.gapless
              : _transitionMode,
          expectedUrl: nextUrl,
          expectedTrackId: nextItem.id,
          plan: plan,
          onSwapped: () {
            if (transitionToken != _playToken) return;
            if (nextIdx < 0 || nextIdx >= _state.queue.length) return;
            _crossfadeTargetIndex = null;
            _state = _state.copyWith(currentIndex: nextIdx);
            _peekedShuffleNextIndex = null;
            _pendingSeekTarget = null;
            _pendingSeekAt = null;
            _seekGuardTarget = null;
            _seekGuardUntil = null;
            _seekGen++;
            _lastKnownPosition = Duration.zero;
            _lastKnownPositionTrackId = nextItem.id;
            _seekRecoveryCountForTrack = 0;
            _rejectedDirectClientsForTrack.clear();
            _lastErrorSignature = null;
            _lastErrorHandledAt = null;
            _hasPrecachedMidpoint = false;
            _hasPrecachedEightyPercent = false;
            _standbyPreloadAttempted = false;
            _playbackError = null;
            _consecutiveFailures = 0;
            if (usedDirect) {
              _activeStreamType = 'DIRECT';
              _activeDirectClientName = directCached?.clientName;
              _activeBitrate = directCached?.bitrate ?? 160000;
              if (!_dataSaver) {
                precacheTrack(nextItem.id, prefetch: true);
              }
            } else {
              _activeDirectClientName = null;
              _updateActiveStreamMetadataForItem(nextItem);
            }
            _applyMetadataHeal(
              nextIdx,
              transitionToken,
              direct: directCached,
              meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(nextItem.id),
            );
            final latest = (nextIdx >= 0 && nextIdx < _state.queue.length)
                ? _state.queue[nextIdx]
                : nextItem;
            _persistLastTrackMeta(latest, resetPosition: true);
            _precacheNext(nextIdx);
            _enrichTrackMetadata(latest, nextIdx, transitionToken);
            notifyListeners();
          },
        );
      } catch (e) {
        debugPrint('Crossfade transition failed: $e');
        started = false;
      }
      if (started) return;
    }

    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    if (transitionToken == _playToken) {
      await playAt(nextIdx);
    }
  }

  /// Fetches recommended tracks for the tail of the queue using singleflight
  /// deduplication per queue session so concurrent callers (e.g. `next()` taps)
  /// await the active fetch instead of returning early.
  Future<int> _fetchAndAppendRadio() {
    if (_state.queue.isEmpty) return Future<int>.value(0);
    final session = _queueSessionToken;
    final inFlight = _radioFetchInFlight;
    if (inFlight != null && _radioFetchSessionToken == session) {
      return inFlight;
    }

    final lastItem = _state.queue.last;
    _radioFetchSessionToken = session;
    late final Future<int> fut;
    fut = () async {
      try {
        final List<MusicTrack> recs;
        if (radioFetcherForTest != null) {
          recs = await radioFetcherForTest!(
            seedTrackId: lastItem.id,
            artist: lastItem.artist,
            genre: lastItem.genre,
            title: lastItem.title,
            limit: 15,
          );
        } else {
          recs = await MusicRepository.instance.getRecommendations(
            seedTrackId: lastItem.id,
            artist: lastItem.artist,
            genre: lastItem.genre,
            title: lastItem.title,
            limit: 15,
          );
        }

        // Discard stale results if the user switched queues while awaiting.
        if (session != _queueSessionToken || _state.queue.isEmpty) return 0;

        final existingIds = _state.queue.map((i) => i.id).toSet();
        final existingTitles =
            _state.queue.map((i) => i.title.trim().toLowerCase()).toSet();
        final cleanSeedTitle = lastItem.title
            .toLowerCase()
            .replaceAll(RegExp(r'[\(\[\{].*?[\)\]\}]'), '')
            .trim();

        final toAppend = <PlaybackItem>[];
        final daemonBase = ApiClient.hasInstance ? ApiClient.instance.daemonUrl : '';

        void considerCandidate(MusicTrack r, {bool strictRemixFilter = true}) {
          if (r.id.isEmpty || existingIds.contains(r.id)) return;
          final rTitleLower = r.title.trim().toLowerCase();
          if (rTitleLower.isEmpty || existingTitles.contains(rTitleLower)) return;

          if (cleanSeedTitle.isNotEmpty && cleanSeedTitle.length >= 3) {
            if (rTitleLower.contains(cleanSeedTitle) ||
                (rTitleLower.length >= 4 && cleanSeedTitle.contains(rTitleLower))) {
              return;
            }
          }
          if (strictRemixFilter &&
              (rTitleLower.contains('remix') ||
                  rTitleLower.contains('vip edit') ||
                  rTitleLower.contains('cover') ||
                  rTitleLower.contains('karaoke') ||
                  rTitleLower.contains('slowed') ||
                  rTitleLower.contains('reverb')) &&
              !cleanSeedTitle.contains('remix')) {
            return;
          }

          existingIds.add(r.id);
          existingTitles.add(rTitleLower);

          final isLocal = (r.filePath.isNotEmpty && !kIsWeb) ||
              r.id.startsWith('local_') ||
              r.id.startsWith('phone_');
          final streamUrl = isLocal && r.filePath.isNotEmpty
              ? r.filePath
              : (daemonBase.isNotEmpty
                  ? '$daemonBase/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(r.id)}&proxy=true'
                  : '/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(r.id)}&proxy=true');
          final rawThumb = r.thumbnail.trim().isNotEmpty ? r.thumbnail.trim() : r.thumbnailUrl.trim();
          final thumbUrl = rawThumb.isNotEmpty
              ? rawThumb
              : (DirectYouTubeStreamResolver.isYouTubeVideoId(r.id)
                  ? 'https://i.ytimg.com/vi/${r.id.trim()}/hqdefault.jpg'
                  : '');
          toAppend.add(PlaybackItem(
            id: r.id,
            url: streamUrl,
            title: r.title,
            artist: r.artist,
            artistId: r.artistId,
            thumbnail: thumbUrl,
            album: r.album,
            albumId: r.albumId,
            genre: r.genre,
            year: r.year ?? 0,
            filePath: r.filePath,
          ));
        }

        for (final r in recs) {
          considerCandidate(r, strictRemixFilter: true);
        }

        // If remote/local-DAO recommendations are sparse or offline, draw from
        // every in-memory track pool (library, liked, offline, YTM home shelves,
        // and remembered search/history metadata) so Next always has tracks.
        if (toAppend.length < 5) {
          final fallbackPool = <MusicTrack>[
            ...MusicRepository.instance.tracks.value,
            ...MusicRepository.instance.likedTracks.value,
            ...MusicRepository.instance.offlineTracks.value.map(
              (o) => MusicTrack(
                id: o.id,
                title: o.title,
                artist: o.artist ?? '',
                album: o.album ?? '',
                thumbnail: o.thumbnail ?? '',
                thumbnailUrl: o.thumbnail ?? '',
                filePath: o.filePath,
                duration: o.duration.toDouble(),
              ),
            ),
            for (final shelf in MusicRepository.instance.ytmHomeShelves.value)
              ...shelf.tracks,
            ...MusicRepository.instance.knownTrackMetadata.values,
          ];
          if (fallbackPool.isNotEmpty) {
            final shuffled = List<MusicTrack>.from(fallbackPool)..shuffle(_rng);
            for (final t in shuffled) {
              if (toAppend.length >= 10) break;
              considerCandidate(t, strictRemixFilter: false);
            }
          }
        }

        if (session != _queueSessionToken || _state.queue.isEmpty) return 0;

        if (toAppend.isNotEmpty) {
          final merged = List<PlaybackItem>.of(_state.queue)..addAll(toAppend);
          _state = _state.copyWith(queue: merged);
          _peekedShuffleNextIndex = null;
          notifyListeners();
          precacheUpcoming();
          if (!_dataSaver && !kIsWeb) {
            unawaited(_warmUpcomingDirectStream());
          }
        }

        return toAppend.length;
      } catch (e) {
        debugPrint('Error fetching infinite radio recommendations: $e');
        return 0;
      } finally {
        if (identical(_radioFetchInFlight, fut)) {
          _radioFetchInFlight = null;
          notifyListeners();
        }
      }
    }();
    _radioFetchInFlight = fut;
    notifyListeners();
    return fut;
  }

  /// Warms the direct YouTube stream URL for the next queued track in the
  /// background so early Next taps resolve near-instantly.
  Future<void> _warmUpcomingDirectStream() async {
    if (kIsWeb || _dataSaver || _state.queue.isEmpty) return;
    final nextIdx = computeNextIndex();
    if (nextIdx == null || nextIdx < 0 || nextIdx >= _state.queue.length) return;
    final nextItem = _state.queue[nextIdx];
    if (_isDeviceLocalItem(nextItem) || _isDaemonLibraryLocal(nextItem.id)) return;
    if (!DirectYouTubeStreamResolver.isYouTubeVideoId(nextItem.id)) return;
    if (DirectYouTubeStreamResolver.instance.getCached(nextItem.id, dataSaver: _dataSaver) != null) {
      return;
    }
    try {
      await DirectYouTubeStreamResolver.instance
          .resolve(nextItem.id, dataSaver: _dataSaver);
    } catch (_) {}
  }

  void _precacheNext(int i) {
    precacheUpcoming();
    if (_infiniteRadio && i >= _state.queue.length - (_lookaheadWindow + 1)) {
      unawaited(_fetchAndAppendRadio());
    }
  }

  Future<void> togglePlayPause() async {
    if (!isAvailable) return;
    await ensureInitialized();

    // Auto-restore queue if empty from prefs, offline tracks, or vault tracks
    if (_state.queue.isEmpty || currentItem == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final lastId = prefs.getString('music_last_track_id');
        final lastTitle = prefs.getString('music_last_track_title');
        final lastPosMs = prefs.getInt('music_last_track_position_ms') ?? 0;
        if (lastId != null && lastTitle != null && lastId.isNotEmpty) {
          final restoredItem = PlaybackItem(
            id: lastId,
            url: prefs.getString('music_last_track_url') ?? '',
            title: lastTitle,
            artist: prefs.getString('music_last_track_artist') ?? '',
            artistId: prefs.getString('music_last_track_artist_id') ?? '',
            thumbnail: prefs.getString('music_last_track_thumbnail') ?? '',
            album: prefs.getString('music_last_track_album') ?? '',
            albumId: prefs.getString('music_last_track_album_id') ?? '',
            genre: prefs.getString('music_last_track_genre') ?? '',
            filePath: prefs.getString('music_last_track_filepath') ?? '',
          );
          if (lastPosMs > 3000) {
            _pendingResumeTrackId = lastId;
            _pendingResumePositionMs = lastPosMs;
          }
          setQueue([restoredItem], currentIndex: 0);
          if (_infiniteRadio) {
            unawaited(_fetchAndAppendRadio());
          }
          await _playAt(0);
          return;
        }
      } catch (_) {}

      var offline = MusicRepository.instance.offlineTracks.value;
      if (offline.isEmpty) {
        try {
          await MusicRepository.instance.loadOffline();
          offline = MusicRepository.instance.offlineTracks.value;
        } catch (_) {}
      }
      if (offline.isNotEmpty) {
        final seed = offline.first;
        final item = PlaybackItem(
          id: seed.id,
          url: seed.filePath,
          title: seed.title,
          artist: seed.artist ?? 'Unknown',
          thumbnail: seed.thumbnail ?? '',
          album: seed.album ?? '',
          filePath: seed.filePath,
        );
        await playTrackAndStartRadio(item);
        return;
      }

      final vault = MusicRepository.instance.tracks.value;
      if (vault.isNotEmpty) {
        final seed = vault.first;
        final isLocal = (seed.filePath.isNotEmpty && !kIsWeb);
        final streamUrl = isLocal
            ? seed.filePath
            : '${ApiClient.instance.daemonUrl}/api/v1/music/stream/?id=${Uri.encodeComponent(seed.id)}';
        final item = PlaybackItem(
          id: seed.id,
          url: streamUrl,
          title: seed.title,
          artist: seed.artist,
          thumbnail: seed.thumbnail,
          album: seed.album,
          filePath: seed.filePath,
        );
        await playTrackAndStartRadio(item);
        return;
      }
      return;
    }

    final p = player;
    if (p == null) return;

    // Cold start / idle / previously-failed player: load and play in one tap,
    // resuming from the last valid position of the same track (never restarting at 00:00).
    if (p.audioSource == null ||
        p.processingState == ProcessingState.idle ||
        (!p.playing && _playbackError != null)) {
      final hadError = _playbackError != null;
      _playbackError = null;
      _consecutiveFailures = 0;
      final idx = _state.currentIndex.clamp(0, _state.queue.length - 1);
      final cur = _state.queue[idx];
      if (hadError) {
        DirectYouTubeStreamResolver.instance.evict(cur.id);
      }
      if (shouldResumeOnIdlePlay(
        currentTrackId: cur.id,
        lastKnownTrackId: _lastKnownPositionTrackId,
        lastKnownPosition: _lastKnownPosition,
      )) {
        _pendingResumeTrackId = cur.id;
        _pendingResumePositionMs = _lastKnownPosition.inMilliseconds;
      }
      if (_infiniteRadio && idx >= _state.queue.length - (_lookaheadWindow + 1)) {
        unawaited(_fetchAndAppendRadio());
      }
      await _playAt(
        idx,
        preferServer: _serverPreferredTrackIds.contains(cur.id),
      );
      return;
    }

    final currentlyPlaying = isPlaying;
    final target = !currentlyPlaying;
    _userWantsPlay = target;
    _optimisticPlaying = target;
    if (target) {
      _playbackError = null;
      _consecutiveFailures = 0;
    }
    notifyListeners(); // Immediate 0ms UI reaction!

    if (!target) {
      _cancelPendingRapidSkip();
      if (_isLoadingTrack) {
        _playToken++;
      }
      _isLoadingTrack = false;
      _isCrossfadingTrack = false;
      _crossfadeTargetIndex = null;
      _watchdogTimer?.cancel();
      persistPlaybackPosition();
      try {
        await playbackEngine.pause();
      } catch (e) {
        debugPrint('Music playback pause note: $e');
      }
    } else {
      try {
        await playbackEngine.play();
      } catch (e) {
        debugPrint('Music playback resume note: $e');
      }
      final idx = _state.currentIndex.clamp(0, _state.queue.length - 1);
      _startWatchdog(_playToken, idx, _state.queue[idx]);
    }
  }

  Future<void> play() async {
    if (!isPlaying) {
      await togglePlayPause();
    }
  }

  Future<void> pause() async {
    if (isPlaying) {
      await togglePlayPause();
    }
  }

  int? computeNextIndex({int? fromIndex}) {
    if (_state.queue.isEmpty) return null;
    final q = _state.queue;
    final idx = fromIndex ?? _state.currentIndex;
    if (_state.shuffle && q.length > 1) {
      final peeked = _peekedShuffleNextIndex;
      if (peeked != null && peeked >= 0 && peeked < q.length && peeked != idx) {
        return peeked;
      }
      int target;
      do {
        target = _rng.nextInt(q.length);
      } while (target == idx);
      _peekedShuffleNextIndex = target;
      return target;
    } else if (idx < q.length - 1) {
      return idx + 1;
    } else if (_state.repeat == PlaybackRepeat.all) {
      // On a single-track queue with Infinite Radio enabled, expand radio
      // instead of endlessly replaying track 0.
      if (q.length == 1 && _infiniteRadio) return null;
      return 0;
    }
    return null;
  }

  int? computePreviousIndex({int? fromIndex, bool consumeHistory = false}) {
    if (_state.queue.isEmpty) return null;
    final q = _state.queue;
    final idx = fromIndex ?? _state.currentIndex;
    if (_state.shuffle && q.length > 1) {
      // Walk backward through play history so Shuffle Previous returns to the
      // actual previously played songs before falling back to a non-self random pick.
      for (int h = _playHistoryIds.length - 1; h >= 0; h--) {
        final histId = _playHistoryIds[h];
        final foundIdx = q.indexWhere((item) => item.id == histId);
        if (foundIdx >= 0 && foundIdx != idx) {
          if (consumeHistory) {
            _playHistoryIds.removeRange(h, _playHistoryIds.length);
          }
          return foundIdx;
        }
      }
      if (consumeHistory) {
        _playHistoryIds.clear();
      }
      int target;
      do {
        target = _rng.nextInt(q.length);
      } while (target == idx);
      return target;
    } else if (idx > 0) {
      return idx - 1;
    } else if (_state.repeat == PlaybackRepeat.all) {
      return q.length - 1;
    }
    return 0;
  }

  /// Pure helper deciding whether pressing Previous should restart the current
  /// track at 0:00 instead of jumping to the previous track.
  @visibleForTesting
  static bool shouldRestartCurrentTrackOnPrevious({
    required bool forcePreviousTrack,
    required bool isLoadingTrack,
    required bool hadError,
    required bool playerIdle,
    required Duration currentPosition,
    required Duration? seekGuardTarget,
    required DateTime? seekGuardUntil,
    required DateTime now,
  }) {
    if (forcePreviousTrack || isLoadingTrack || hadError || playerIdle) {
      return false;
    }
    // A second quick Previous tap right after seeking to 0:00 must immediately
    // jump back even if ExoPlayer hasn't emitted a 0:00 position tick yet.
    if (seekGuardTarget != null &&
        seekGuardUntil != null &&
        now.isBefore(seekGuardUntil) &&
        seekGuardTarget <= const Duration(seconds: 3)) {
      return false;
    }
    return currentPosition > const Duration(seconds: 3);
  }

  void _recordCurrentTrackTelemetry({bool skipped = false}) {
    final cur = currentItem;
    final p = player;
    if (cur == null || p == null) return;
    final posMs = p.position.inMilliseconds;
    final durMs = (p.duration ?? Duration.zero).inMilliseconds;
    // Skip logging telemetry for tracks flipped past in under 3 seconds.
    if (posMs < 3000) return;

    final compRate = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0) : 1.0;
    MusicRepository.instance.recordListening(
      ListeningEvent(
        id: '',
        trackId: cur.id,
        playedAt: DateTime.now().millisecondsSinceEpoch,
        positionMs: posMs,
        durationMs: durMs > 0 ? durMs : null,
        completionRate: compRate,
        skipped: skipped,
        source: 'player',
      ),
      artist: cur.artist,
      genre: cur.genre,
    );
  }

  Future<void> next({bool userInitiated = true}) async {
    if (!isAvailable || _state.queue.isEmpty) return;
    _lastSkipDirection = 1;
    final wasPlaying = isPlaying;
    final wasCrossfading = _isCrossfadingTrack || playbackEngine.isCrossfading;
    final baseIdx = _crossfadeTargetIndex ?? _state.currentIndex;
    final isAutoSkip = !userInitiated;
    if (userInitiated) {
      _consecutiveFailures = 0;
      _playbackError = null;
      _recordCurrentTrackTelemetry(skipped: true);
    }
    final target = computeNextIndex(fromIndex: baseIdx);

    if (target == null) {
      _cancelPendingRapidSkip();
      _isCrossfadingTrack = false;
      _crossfadeTargetIndex = null;
      if (loadTrackOverrideForTest == null) {
        playbackEngine.cancelCrossfade();
      }
      if (_infiniteRadio) {
        final mySkip = ++_skipToken;
        final mySession = _queueSessionToken;
        await _fetchAndAppendRadio();
        if (mySkip != _skipToken || mySession != _queueSessionToken) return;
        final nextIdx =
            computeNextIndex(fromIndex: _crossfadeTargetIndex ?? _state.currentIndex);
        if (nextIdx != null &&
            nextIdx < _state.queue.length &&
            nextIdx != _state.currentIndex) {
          await playAt(nextIdx, isAutoSkip: isAutoSkip, skipDirection: 1);
        }
      } else if (_state.queue.length > 1 && _state.repeat == PlaybackRepeat.all) {
        await playAt(0, isAutoSkip: isAutoSkip, skipDirection: 1);
      }
      return;
    }

    // Crisp 2.2s DJ bass-swap blend on manual skip only when NOT already
    // crossfading/rapid-skipping and standby deck is already primed.
    if (!kIsWeb &&
        loadTrackOverrideForTest == null &&
        userInitiated &&
        wasPlaying &&
        !wasCrossfading &&
        _djTransitions &&
        _transitionMode != PlaybackTransitionMode.gapless &&
        target < _state.queue.length) {
      if (_isStandbyReadyFor(_state.queue[target])) {
        _skipToken++;
        final curItem = currentItem;
        if (curItem != null) _recordPlayHistory(curItem.id);
        final skipPlan = AutomixPlanner.build(
          outgoing: curItem != null ? _audioFeaturesCache[curItem.id] : null,
          incoming: _audioFeaturesCache[_state.queue[target].id],
          outgoingDurationMs: (player?.duration ?? const Duration(seconds: 180)).inMilliseconds,
          userDurationSec: 2,
          mode: _transitionMode,
        );
        final planned = AutomixPlan(
          triggerRemainingMs: skipPlan.triggerRemainingMs,
          incomingStartMs: skipPlan.incomingStartMs,
          blendDurationMs: 2200,
          useTempoMatch: false,
          incomingGainFactor: skipPlan.incomingGainFactor,
          useBassSwap: _transitionMode == PlaybackTransitionMode.automix,
          harmonicScore: skipPlan.harmonicScore,
          label: 'Quick DJ Mix · 2.2s',
        );
        _isCrossfadingTrack = true;
        _crossfadeTargetIndex = target;
        _activeAutomixPlan = planned;
        await _performCrossfadeTransition(
          target,
          const Duration(milliseconds: 2200),
          plan: planned,
        );
        return;
      }
    }

    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    if (loadTrackOverrideForTest == null) {
      playbackEngine.cancelCrossfade();
    }
    // Instant switch when standby isn't primed, rapid-skipping, or DJ skip blend is disabled
    await playAt(target, isAutoSkip: isAutoSkip, skipDirection: 1);
  }

  /// Immediately buffers the next track (if not yet primed) and executes a full
  /// live DJ Automix transition so users can test and hear Deck A -> Deck B anytime.
  Future<String?> mixNextNow() async {
    if (kIsWeb || !isAvailable) return 'DJ Automix requires Android/Desktop app.';
    if (_isCrossfadingTrack || playbackEngine.isCrossfading) return null;
    if (_state.queue.isEmpty) return 'Play a song first to mix.';
    final nextIdx = computeNextIndex();
    if (nextIdx == null || nextIdx >= _state.queue.length) {
      if (_infiniteRadio) {
        await _fetchAndAppendRadio();
      }
      final retryIdx = computeNextIndex();
      if (retryIdx == null || retryIdx >= _state.queue.length) {
        return 'Add another song to the queue to mix.';
      }
      return _executeManualMix(retryIdx);
    }
    return _executeManualMix(nextIdx);
  }

  Future<String?> _executeManualMix(int nextIdx) async {
    final nextItem = _state.queue[nextIdx];
    final curItem = currentItem;
    if (!_isStandbyReadyFor(nextItem)) {
      mixTelemetry.value = const MixTelemetry(
        isPreparing: true,
        planLabel: 'Buffering Deck B…',
      );
      try {
        await _preloadStandbyHybrid(nextItem, allowUnderDataSaver: true)
            .timeout(const Duration(seconds: 20));
      } catch (e) {
        debugPrint('Manual mix preload note: $e');
        if (!_isCrossfadingTrack) {
          mixTelemetry.value = const MixTelemetry();
        }
        return 'Timed out buffering next track for mixing.';
      }
      if (!_isStandbyReadyFor(nextItem)) {
        if (!_isCrossfadingTrack) {
          mixTelemetry.value = const MixTelemetry();
        }
        return 'Could not buffer next track for mixing.';
      }
    }
    final durSec = _crossfadeDuration > 0 ? _crossfadeDuration.clamp(4, 10) : 6;
    final mode = _transitionMode == PlaybackTransitionMode.gapless
        ? PlaybackTransitionMode.automix
        : _transitionMode;
    final p = player;
    final outDurMs = (p?.duration ?? const Duration(seconds: 180)).inMilliseconds;
    int? remMs;
    if (p?.duration != null && outDurMs > 0) {
      final candidateRem = outDurMs - p!.position.inMilliseconds;
      if (candidateRem > 0) {
        remMs = candidateRem;
      }
    }
    final plan = AutomixPlanner.build(
      outgoing: curItem != null ? _audioFeaturesCache[curItem.id] : null,
      incoming: _audioFeaturesCache[nextItem.id],
      outgoingDurationMs: outDurMs,
      userDurationSec: durSec,
      mode: mode,
      remainingMs: remMs,
    );
    _isCrossfadingTrack = true;
    _activeAutomixPlan = plan;
    _lastSkipDirection = 1;
    try {
      await _performCrossfadeTransition(
        nextIdx,
        Duration(milliseconds: plan.blendDurationMs),
        plan: plan,
      );
    } catch (e) {
      _isCrossfadingTrack = false;
      mixTelemetry.value = const MixTelemetry();
      debugPrint('Manual mix crossfade error: $e');
      return 'Could not start DJ transition.';
    }
    return null;
  }

  /// Steps backward in the queue (or restarts the current song if >3s elapsed,
  /// unless [forcePreviousTrack] is true, the track is still loading, failed,
  /// or the user double-tapped Previous within the seek-guard window).
  Future<void> previous({bool forcePreviousTrack = false}) async {
    if (!isAvailable || _state.queue.isEmpty) return;
    _lastSkipDirection = -1;
    final baseIdx = _crossfadeTargetIndex ?? _state.currentIndex;
    final wasLoading = _isLoadingTrack || _rapidSkipTimer != null;
    final hadError = _playbackError != null;
    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    _consecutiveFailures = 0;
    _playbackError = null;
    if (loadTrackOverrideForTest == null) {
      playbackEngine.cancelCrossfade();
    }

    final p = player;
    final playerIdle = p == null || p.processingState == ProcessingState.idle;
    final effectivePos = p != null ? p.position : _lastKnownPosition;
    if (shouldRestartCurrentTrackOnPrevious(
      forcePreviousTrack: forcePreviousTrack,
      isLoadingTrack: wasLoading,
      hadError: hadError,
      playerIdle: playerIdle,
      currentPosition: effectivePos,
      seekGuardTarget: _seekGuardTarget,
      seekGuardUntil: _seekGuardUntil,
      now: DateTime.now(),
    )) {
      _skipToken++;
      await seek(Duration.zero);
      return;
    }

    final target = computePreviousIndex(fromIndex: baseIdx, consumeHistory: true);
    if (target == null) return;

    // At track 0 with Repeat Off and Shuffle Off, restart locally via seek(0)
    // instead of tearing down and re-resolving the YouTube stream from scratch.
    if (target == baseIdx &&
        !hadError &&
        !wasLoading &&
        !playerIdle &&
        loadTrackOverrideForTest == null) {
      _skipToken++;
      await seek(Duration.zero);
      if (_userWantsPlay && !(player?.playing ?? false)) {
        try {
          await playbackEngine.play();
        } catch (_) {}
      }
      return;
    }

    _pendingResumeTrackId = null;
    _pendingResumePositionMs = 0;
    _lastKnownPosition = Duration.zero;
    await playAt(target, skipDirection: -1, recordHistory: false);
  }

  Future<void> seek(Duration position) async {
    final p = player;
    final dur = p?.duration;
    Duration clamped = position < Duration.zero ? Duration.zero : position;
    if (dur != null && dur > Duration.zero && clamped > dur) {
      clamped = dur;
    }

    final now = DateTime.now();
    final item = currentItem;
    final idx = _state.currentIndex;
    _seekGen++;
    _pendingSeekTarget = clamped;
    _pendingSeekAt = now;
    _seekGuardTarget = clamped;
    _seekGuardUntil = now.add(const Duration(milliseconds: 1600));
    if (item != null) {
      _lastKnownPosition = clamped;
      _lastKnownPositionTrackId = item.id;
      if (_pendingResumeTrackId == item.id) {
        _pendingResumePositionMs = clamped.inMilliseconds;
      }
    }

    // If a mid-track recovery is already reloading an older timestamp (e.g. 38s
    // while user just scrubbed back to 4s), cancel the stale recovery and
    // restart recovery directly at the new user target.
    if (_isRecoveringSeek && item != null && idx >= 0 && idx < _state.queue.length) {
      _playToken++;
      _activeRecoveryId++;
      _isRecoveringSeek = false;
      _pendingResumeTrackId = item.id;
      _pendingResumePositionMs = clamped.inMilliseconds;
      unawaited(_playAt(
        idx,
        isSeekRecovery: true,
        preferServer: _serverPreferredTrackIds.contains(item.id),
      ));
      return;
    }

    if (p == null || p.processingState == ProcessingState.idle) {
      if (item != null) {
        _pendingResumeTrackId = item.id;
        _pendingResumePositionMs = clamped.inMilliseconds;
        if (_userWantsPlay &&
            !_isLoadingTrack &&
            idx >= 0 &&
            idx < _state.queue.length) {
          unawaited(_playAt(
            idx,
            preferServer: _serverPreferredTrackIds.contains(item.id),
          ));
        }
      }
      return;
    }

    try {
      await playbackEngine.seek(clamped);
    } catch (e) {
      if (!PlaybackEngine.isInterruptedLoadError(e)) {
        debugPrint('Music seek note: $e');
      }
    }
  }

  Future<void> setMasterVolume(double vol) async {
    await playbackEngine.setMasterVolume(vol);
  }

  Future<void> _onTrackCompleted() async {
    if (!_userWantsPlay) return;
    if (_isCrossfadingTrack) return;
    _lastSkipDirection = 1;
    _recordCurrentTrackTelemetry(skipped: false);

    final p = player;
    if (_state.repeat == PlaybackRepeat.one && p != null) {
      await p.seek(Duration.zero);
      try {
        await p.play();
      } catch (e) {
        debugPrint('Music playback repeat-one note: $e');
      }
      return;
    }

    final target = computeNextIndex();
    if (target != null && target < _state.queue.length) {
      if (loadTrackOverrideForTest == null &&
          _isStandbyReadyFor(_state.queue[target])) {
        // Standby player is confirmed ready: 0ms gapless transition!
        await _performCrossfadeTransition(target, Duration.zero);
        return;
      }
    }
    await next(userInitiated: false);
  }

  // ------------------------------------------------------------- controls

  void setRepeat(PlaybackRepeat mode) {
    _state = _state.copyWith(repeat: mode);
    _peekedShuffleNextIndex = null;
    _standbyPreloadAttempted = false;
    notifyListeners();
    playbackEngine.setRepeatOne(mode == PlaybackRepeat.one);
  }

  void toggleShuffle() {
    _state = _state.copyWith(shuffle: !_state.shuffle);
    _peekedShuffleNextIndex = null;
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void setShuffle(bool enabled) {
    if (_state.shuffle == enabled) return;
    _state = _state.copyWith(shuffle: enabled);
    _peekedShuffleNextIndex = null;
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void removeAt(int index) {
    final q = List<PlaybackItem>.of(_state.queue);
    if (index < 0 || index >= q.length) return;
    final idx = _state.currentIndex;
    q.removeAt(index);
    if (idx == index) {
      _cancelPendingRapidSkip();
      _state = _state.copyWith(queue: q, currentIndex: -1);
      _userWantsPlay = false;
      _isLoadingTrack = false;
      _watchdogTimer?.cancel();
      playbackEngine.stop();
    } else if (idx > index) {
      _state = _state.copyWith(queue: q, currentIndex: idx - 1);
    } else {
      _state = _state.copyWith(queue: q);
    }
    _peekedShuffleNextIndex = null;
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void insertNext(PlaybackItem item) {
    final q = List<PlaybackItem>.of(_state.queue);
    final idx = _state.currentIndex;
    if (idx >= 0 && idx < q.length) {
      q.insert(idx + 1, item);
    } else {
      q.add(item);
    }
    _state = _state.copyWith(queue: q);
    _peekedShuffleNextIndex = null;
    _standbyPreloadAttempted = false;
    precacheTrack(item.id, prefetch: true);
    if (!kIsWeb && isPlaying) {
      _triggerEarlyStandbyPreload();
    }
    notifyListeners();
  }

  void addToQueue(PlaybackItem item) {
    final q = List<PlaybackItem>.of(_state.queue)..add(item);
    _state = _state.copyWith(queue: q);
    if (q.length - 1 - _state.currentIndex <= _lookaheadWindow) {
      precacheTrack(item.id, prefetch: true);
    }
    notifyListeners();
  }

  void reorder(int oldIndex, int newIndex) {
    final q = List<PlaybackItem>.of(_state.queue);
    if (newIndex > oldIndex) newIndex -= 1;
    final item = q.removeAt(oldIndex);
    q.insert(newIndex, item);
    final idx = _state.currentIndex;
    int newIdx = idx;
    if (idx == oldIndex) {
      newIdx = newIndex;
    } else if (idx > oldIndex && idx <= newIndex) {
      newIdx = idx - 1;
    } else if (idx < oldIndex && idx >= newIndex) {
      newIdx = idx + 1;
    }
    _state = _state.copyWith(queue: q, currentIndex: newIdx);
    _peekedShuffleNextIndex = null;
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void playIndex(int i) => playAt(i);
  void reorderQueue(int oldIndex, int newIndex) => reorder(oldIndex, newIndex);

  void clearQueue() {
    _cancelPendingRapidSkip();
    _persistMetaTimer?.cancel();
    _persistMetaTimer = null;
    _playToken++;
    _queueSessionToken++;
    _skipToken++;
    _peekedShuffleNextIndex = null;
    _playHistoryIds.clear();
    _lastTrackSwitchAt = null;
    _pendingSeekTarget = null;
    _pendingSeekAt = null;
    _seekGuardTarget = null;
    _seekGuardUntil = null;
    _lastKnownPosition = Duration.zero;
    _lastKnownPositionTrackId = null;
    _seekRecoveryCountForTrack = 0;
    _activeDirectClientName = null;
    _rejectedDirectClientsForTrack.clear();
    _serverPreferredTrackIds.clear();
    _lastErrorSignature = null;
    _lastErrorHandledAt = null;
    _userWantsPlay = false;
    _isLoadingTrack = false;
    _isCrossfadingTrack = false;
    _crossfadeTargetIndex = null;
    _activeAutomixPlan = null;
    _optimisticPlaying = null;
    _playbackError = null;
    _consecutiveFailures = 0;
    _watchdogTimer?.cancel();
    _state = const PlaybackQueueState();
    if (loadTrackOverrideForTest == null) {
      playbackEngine.stop();
    }
    notifyListeners();
  }

  // -------------------------------------------------------------- watchdog

  void _startWatchdog(
    int token,
    int trackIndex,
    PlaybackItem item, {
    bool isAutoSkip = false,
  }) {
    _watchdogTimer?.cancel();
    int ticks = 0;
    _watchdogTimer = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      ticks++;
      if (token != _playToken || !_userWantsPlay || !_isLoadingTrack) {
        timer.cancel();
        return;
      }
      final p = player;
      if (p != null) {
        if (!p.playing && p.processingState == ProcessingState.ready) {
          try {
            p.play();
          } catch (e) {
            debugPrint('Music watchdog play note: $e');
          }
        }
        if (p.playing && p.position > const Duration(milliseconds: 200)) {
          _isLoadingTrack = false;
          _optimisticPlaying = null;
          _playbackError = null;
          _consecutiveFailures = 0;
          _flushDeferredPrecache();
          notifyListeners();
          timer.cancel();
          return;
        }
        // Fail fast if player dropped to idle with zero progress after ~16s
        if (ticks >= 64 &&
            p.processingState == ProcessingState.idle &&
            !p.playing &&
            p.position == Duration.zero) {
          timer.cancel();
          unawaited(_handlePlaybackFailure(
            token,
            trackIndex,
            item,
            TimeoutException('Audio source failed to load'),
            isAutoSkip: isAutoSkip,
          ));
          return;
        }
      }
      // Hard upper bound (~24s) with no audio progress
      if (ticks >= 96) {
        timer.cancel();
        unawaited(_handlePlaybackFailure(
          token,
          trackIndex,
          item,
          TimeoutException('Playback timed out'),
          isAutoSkip: isAutoSkip,
        ));
      }
    });
  }

  /// Exposed for unit tests to verify stream URL resolution.
  @visibleForTesting
  String resolvePlaybackUrlForTest(PlaybackItem item) => _resolvePlaybackUrl(item);

  @visibleForTesting
  bool isDeviceLocalItemForTest(PlaybackItem item) => _isDeviceLocalItem(item);

  @visibleForTesting
  bool isDaemonLibraryLocalForTest(String trackId) => _isDaemonLibraryLocal(trackId);

  @visibleForTesting
  bool shouldSkipWarmForTest(PlaybackItem item) => _shouldSkipWarm(item);

  @visibleForTesting
  void setLoadingTrackForTest(bool loading) {
    _isLoadingTrack = loading;
  }

  @visibleForTesting
  Set<String> get deferredPrecacheIdsForTest => Set.unmodifiable(_deferredPrecacheIds);

  @visibleForTesting
  Set<String> get deferredPrefetchIdsForTest => Set.unmodifiable(_deferredPrefetchIds);

  @visibleForTesting
  Set<String> get precachedTrackIdsForTest => Set.unmodifiable(_precachedTrackIds);

  @visibleForTesting
  void clearPrecacheStateForTest() {
    _precachedTrackIds.clear();
    _deferredPrecacheIds.clear();
    _deferredPrefetchIds.clear();
    _warmedTrackIds.clear();
    _diskCachedTrackIds.clear();
    _isLoadingTrack = false;
  }

  @visibleForTesting
  void flushDeferredPrecacheForTest() => _flushDeferredPrecache();

  /// Optional test seam for injecting deterministic recommendations without
  /// touching ApiClient / Drift / network.
  @visibleForTesting
  Future<List<MusicTrack>> Function({
    String? seedTrackId,
    String? artist,
    String? genre,
    String? title,
    int limit,
  })? radioFetcherForTest;

  /// Optional test seam replacing engine/network loading inside `_playAt`
  /// so stress tests can exercise rapid skips, cover swipes, and auto-skip
  /// failure chains deterministically.
  @visibleForTesting
  Future<void> Function(
    int index,
    PlaybackItem item,
    int token, {
    required bool isAutoSkip,
  })? loadTrackOverrideForTest;

  @visibleForTesting
  Duration? rapidSkipCoalesceDelayForTest;

  @visibleForTesting
  Duration? rapidSkipBurstWindowForTest;

  @visibleForTesting
  List<String> get playHistoryIdsForTest => List.unmodifiable(_playHistoryIds);

  @visibleForTesting
  int get consecutiveFailuresForTest => _consecutiveFailures;

  @visibleForTesting
  Future<void> triggerTrackCompletedForTest() => _onTrackCompleted();

  @visibleForTesting
  Future<int> fetchAndAppendRadioForTest() => _fetchAndAppendRadio();

  @visibleForTesting
  int? get peekedShuffleNextIndexForTest => _peekedShuffleNextIndex;

  @visibleForTesting
  int get queueSessionTokenForTest => _queueSessionToken;

  @visibleForTesting
  Duration? get pendingSeekTargetForTest => _pendingSeekTarget;

  @visibleForTesting
  int get seekRecoveryCountForTest => _seekRecoveryCountForTrack;

  @visibleForTesting
  int get pendingResumePositionMsForTest => _pendingResumePositionMs;

  @visibleForTesting
  void setUserWantsPlayForTest(bool wants) {
    _userWantsPlay = wants;
  }

  @visibleForTesting
  void setLastKnownPositionForTest(Duration pos, {String? trackId}) {
    _lastKnownPosition = pos;
    if (trackId != null) {
      _lastKnownPositionTrackId = trackId;
    }
  }

  @visibleForTesting
  Future<bool> handleMidTrackErrorForTest(Object error) =>
      _handleMidTrackPlaybackError(error);

  /// The current stream URL for the playing item.
  String get currentPlaybackUrl => currentItem?.url ?? '';

  @override
  void dispose() {
    _cancelPendingRapidSkip();
    _persistMetaTimer?.cancel();
    _persistMetaTimer = null;
    _userWantsPlay = false;
    _isLoadingTrack = false;
    _watchdogTimer?.cancel();
    _processingSub?.cancel();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _playbackEventSub?.cancel();
    _errorSub?.cancel();
    crossfadeProgressNotifier.dispose();
    mixTelemetry.dispose();
    playbackEngine.dispose();
    super.dispose();
  }
}