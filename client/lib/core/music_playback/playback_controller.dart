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
  double _crossfadeProgress = 0.0;
  double get crossfadeProgress => _crossfadeProgress;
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
    final posMs = p.position.inMilliseconds;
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
      _isLoadingTrack &&
      (player?.processingState == ProcessingState.loading ||
          player?.processingState == ProcessingState.buffering);

  bool _userWantsPlay = false;
  bool _isLoadingTrack = false;
  Timer? _watchdogTimer;

  StreamSubscription<dynamic>? _processingSub;
  StreamSubscription<dynamic>? _playerStateSub;
  StreamSubscription<dynamic>? _positionSub;
  final Set<String> _precachedTrackIds = {};
  bool _hasPrecachedMidpoint = false;
  bool _hasPrecachedEightyPercent = false;
  bool _standbyPreloadAttempted = false;
  bool _isCrossfadingTrack = false;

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

  /// Fast (~10ms on LAN, ~300–900ms on cellular/Tailscale) server-side disk-cache
  /// check that never invokes yt-dlp or newpipe-bridge. Returns the server stream
  /// URL if the track is already stored locally or cached on disk, or `null`.
  Future<({String url, String streamType})?> _checkServerDiskCache(String trackId) async {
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
          .timeout(const Duration(milliseconds: 1500));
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
            .timeout(const Duration(seconds: 22));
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
    if (kIsWeb || _standbyPreloadAttempted || _dataSaver) return;
    final nextIdx = computeNextIndex();
    if (nextIdx != null && nextIdx < _state.queue.length) {
      _standbyPreloadAttempted = true;
      final nextItem = _state.queue[nextIdx];
      precacheTrack(nextItem.id, prefetch: true);
      unawaited(_preloadStandbyHybrid(nextItem));
    }
  }

  final Map<String, TrackAudioFeatures> _audioFeaturesCache = {};
  final Set<String> _audioFeaturesRequested = {};
  AutomixPlan? _activeAutomixPlan;
  AutomixPlan? get activeAutomixPlan => _activeAutomixPlan;

  Future<void> _prefetchAudioFeaturesForPair(String? curId, String? nextId) async {
    if (kIsWeb || !ApiClient.hasInstance) return;
    final ids = <String>[];
    for (final raw in [curId, nextId]) {
      final id = raw?.trim() ?? '';
      if (id.isEmpty || id.startsWith('phone_') || id.startsWith('local_')) continue;
      if (_audioFeaturesCache.containsKey(id) || _audioFeaturesRequested.contains(id)) continue;
      ids.add(id);
      _audioFeaturesRequested.add(id);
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
            }
          }
        }
      }
    } catch (_) {
      for (final id in ids) {
        _audioFeaturesRequested.remove(id);
      }
    }
  }

  Future<void> _preloadStandbyHybrid(PlaybackItem nextItem) async {
    if (_dataSaver) return;
    unawaited(_prefetchAudioFeaturesForPair(currentItem?.id, nextItem.id));
    final fallbackUrl = _resolvePlaybackUrl(nextItem);
    if (_isDeviceLocalItem(nextItem) || _isDaemonLibraryLocal(nextItem.id)) {
      await playbackEngine.preloadStandby(fallbackUrl);
      return;
    }
    // 1. Server cache/vault first.
    final serverHit = await _checkServerDiskCache(nextItem.id);
    if (serverHit != null) {
      await playbackEngine.preloadStandby(serverHit.url);
      return;
    }
    // 2. Otherwise direct device stream through 512 KB chunked loopback proxy.
    if (DirectYouTubeStreamResolver.isYouTubeVideoId(nextItem.id)) {
      final direct = await DirectYouTubeStreamResolver.instance
          .resolve(nextItem.id, dataSaver: _dataSaver);
      if (direct != null) {
        final proxyUrl = await DirectChunkedStreamProxy.instance.register(direct);
        if (proxyUrl != null) {
          _directProxyUrlsByTrackId[nextItem.id] = proxyUrl;
          await playbackEngine.preloadStandby(proxyUrl);
          return;
        }
        await playbackEngine.preloadStandby(direct.url, headers: direct.headers);
        return;
      }
    }
    await playbackEngine.preloadStandby(fallbackUrl);
  }

  void _bindPlayerStreams() {
    _processingSub?.cancel();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    final p = player;
    if (p == null) return;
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
      if (p.playing && pos.inMilliseconds > 1000) {
        persistPlaybackPosition(force: false);
      }
      // Early lookahead (disabled in Data Saver): wait until 18s or 45% so quick skips save data.
      if (!kIsWeb && !_dataSaver && !_standbyPreloadAttempted) {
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
          if (_infiniteRadio && _state.currentIndex >= _state.queue.length - (_lookaheadWindow + 1)) {
            _fetchAndAppendRadio();
          }
        }
      }

      // Retry standby preload at 75% if earlier attempt hadn't landed (skipped in Data Saver)
      if (!_dataSaver && !_hasPrecachedEightyPercent && dur != null && dur.inSeconds > 15) {
        if (pos.inMilliseconds >= (dur.inMilliseconds * 0.75)) {
          _hasPrecachedEightyPercent = true;
          final nextIdx = computeNextIndex();
          if (nextIdx != null && nextIdx < _state.queue.length) {
            final nextItem = _state.queue[nextIdx];
            precacheTrack(nextItem.id, prefetch: true);
            if (!kIsWeb && _readyStandbyUrlFor(nextItem) == null) {
              unawaited(_preloadStandbyHybrid(nextItem));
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
          final plan = AutomixPlanner.build(
            outgoing: curItem != null ? _audioFeaturesCache[curItem.id] : null,
            incoming: _audioFeaturesCache[nextItem.id],
            outgoingDurationMs: dur.inMilliseconds,
            userDurationSec: _crossfadeDuration,
            mode: _transitionMode,
          );
          final remainingMs = dur.inMilliseconds - pos.inMilliseconds;
          if (remainingMs <= plan.triggerRemainingMs && remainingMs > 200) {
            if (_readyStandbyUrlFor(nextItem) != null) {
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
    });
  }

  /// Lazily initializes the engine (called from the music UI initState).
  Future<void> ensureInitialized() async {
    if (!isAvailable) return;
    playbackEngine.onPlayerChanged = (_) {
      _bindPlayerStreams();
      notifyListeners();
    };
    playbackEngine.onCrossfadeChanged = (active) {
      if (!active) {
        _isCrossfadingTrack = false;
        _crossfadeProgress = 0.0;
        _activeAutomixPlan = null;
        mixTelemetry.value = const MixTelemetry();
      } else {
        mixTelemetry.value = MixTelemetry(
          isMixing: true,
          progress: _crossfadeProgress,
          planLabel: _activeAutomixPlan?.label ?? 'Automix DJ · Bass-Swap',
        );
      }
      notifyListeners();
    };
    playbackEngine.onCrossfadeProgress = (progress) {
      if ((progress - _crossfadeProgress).abs() >= 0.03 || progress == 0.0 || progress >= 1.0) {
        _crossfadeProgress = progress;
        notifyListeners();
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
  }

  // ---------------------------------------------------------------- queue

  void setQueue(List<PlaybackItem> items, {int currentIndex = 0}) {
    final safeStart = items.isEmpty ? -1 : currentIndex.clamp(0, items.length - 1);
    _state = _state.copyWith(queue: List.of(items), currentIndex: safeStart);
    notifyListeners();
  }

  Future<void> playQueue(List<PlaybackItem> items, {int startIndex = 0}) async {
    if (!isAvailable || items.isEmpty) return;
    final safeStart = startIndex.clamp(0, items.length - 1);
    _state = _state.copyWith(queue: List.of(items), currentIndex: safeStart);
    notifyListeners();
    await _playAt(safeStart);
  }

  /// Plays a selected track immediately and seeds fresh YouTube Music radio
  /// recommendations into the Up Next queue, discarding stale search lists.
  Future<void> playTrackAndStartRadio(PlaybackItem item) async {
    if (!isAvailable) return;
    setQueue([item], currentIndex: 0);
    await _playAt(0);
    await _fetchAndAppendRadio();
  }

  Future<void> playAt(int i) async {
    if (!isAvailable) return;
    if (i < 0 || i >= _state.queue.length) return;
    _consecutiveFailures = 0;
    _playbackError = null;
    _isCrossfadingTrack = false;
    _state = _state.copyWith(currentIndex: i);
    _optimisticPlaying = true;
    _userWantsPlay = true;
    notifyListeners();
    await _playAt(i);
  }

  int _playToken = 0;

  bool _isRemoteStreamUrl(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  String _shortErrorReason(Object error, {bool isDirect = false}) {
    if (error is TimeoutException) {
      return isDirect ? 'Timed out (direct)' : 'Timed out (server)';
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

  Future<void> _playAt(int i, {bool isAutoSkip = false}) async {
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
    if (!isAutoSkip) {
      _playbackError = null;
      _consecutiveFailures = 0;
    }

    // Fast cancel any ongoing crossfades and silence standby track
    playbackEngine.cancelCrossfade();

    final playUrl = _resolvePlaybackUrl(item);

    // Persist last played track for cold start resume (e.g. from Android widget or after OS kill)
    final shouldResetSavedPos = _pendingResumeTrackId != item.id;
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
      if (shouldResetSavedPos) {
        p.setInt('music_last_track_position_ms', 0);
      }
    }).catchError((_) => null);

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

    notifyListeners();

    // Promote standby player immediately ONLY if confirmed ready (0ms transition!)
    final standbyUrl = _readyStandbyUrlFor(item);
    if (standbyUrl != null) {
      final swapped = await playbackEngine.switchToStandbyIfPreloaded(standbyUrl);
      if (swapped && token == _playToken) {
        final directCached = DirectYouTubeStreamResolver.instance.getCached(item.id);
        final directProxyUrl = _directProxyUrlsByTrackId[item.id];
        final usedDirect = directCached != null &&
            (standbyUrl == directCached.url || standbyUrl == directProxyUrl);
        if (usedDirect) {
          _activeStreamType = 'DIRECT';
          _activeBitrate = directCached.bitrate;
          if (!_dataSaver) {
            _directPendingServerCacheIds.add(item.id);
          }
        }
        _isLoadingTrack = false;
        _optimisticPlaying = null;
        _playbackError = null;
        _consecutiveFailures = 0;
        _flushDeferredPrecache();
        notifyListeners();
        if (!usedDirect) {
          _precacheNext(i);
          _enrichTrackMetadata(item, i, token);
        }
        return;
      }
    }

    String targetUrl = playUrl;
    Map<String, String>? targetHeaders;
    bool usingDirectStream = false;

    final isLocalOrOffline = _isDeviceLocalItem(item);
    final isDaemonLocal = _isDaemonLibraryLocal(item.id);
    if (!kIsWeb && !isLocalOrOffline && !isDaemonLocal) {
      // Step 1: Check if already cached/saved on the server (1500ms cellular-friendly timeout).
      final serverHit = await _checkServerDiskCache(item.id);
      if (token != _playToken) return;
      if (serverHit != null) {
        targetUrl = serverHit.url;
        _activeStreamType = serverHit.streamType;
        _activeBitrate = serverHit.streamType == 'VAULT' ? 320000 : 160000;
        notifyListeners();
      } else if (DirectYouTubeStreamResolver.isYouTubeVideoId(item.id)) {
        // Step 2: Not cached on server — stream directly to the device via YouTube
        // InnerTube (with visitorData) + 512 KB chunked loopback proxy (~12 Mbps
        // instead of throttled ~0.25 Mbps NO_RANGE), then cache on server in background.
        final direct = await DirectYouTubeStreamResolver.instance
            .resolve(item.id, dataSaver: _dataSaver);
        if (token != _playToken) return;
        _applyMetadataHeal(
          i,
          token,
          direct: direct,
          meta: DirectYouTubeStreamResolver.instance.getCachedMetadata(item.id),
        );
        if (direct != null) {
          final proxyUrl = await DirectChunkedStreamProxy.instance.register(direct);
          if (token != _playToken) return;
          if (proxyUrl != null) {
            _directProxyUrlsByTrackId[item.id] = proxyUrl;
            targetUrl = proxyUrl;
            targetHeaders = null;
          } else {
            targetUrl = direct.url;
            targetHeaders = direct.headers;
          }
          usingDirectStream = true;
          _activeStreamType = 'DIRECT';
          _activeBitrate = direct.bitrate;
          if (!_dataSaver) {
            _directPendingServerCacheIds.add(item.id);
          }
          notifyListeners();
        } else {
          // Step 3: Direct extraction unavailable (e.g. bot check / PoToken / CGNAT) —
          // fall back to server live proxy, which tees bytes to server disk for next time.
          final warmed = await _warmStreamForPlayback(item, forceFetchUrl: true);
          if (token != _playToken) return;
          if (warmed != null) {
            targetUrl = warmed.url;
            if (warmed.streamType.isNotEmpty) _activeStreamType = warmed.streamType;
            if (warmed.bitrate > 0) _activeBitrate = warmed.bitrate;
            notifyListeners();
          }
        }
      } else {
        final warmed = await _warmStreamForPlayback(item, forceFetchUrl: true);
        if (token != _playToken) return;
        if (warmed != null) {
          targetUrl = warmed.url;
          if (warmed.streamType.isNotEmpty) _activeStreamType = warmed.streamType;
          if (warmed.bitrate > 0) _activeBitrate = warmed.bitrate;
          notifyListeners();
        }
      }
      // If placeholder title/artist remain after stream selection, heal in background.
      final latestItem = (i >= 0 && i < _state.queue.length) ? _state.queue[i] : item;
      if (DirectYouTubeStreamResolver.isPlaceholderTitle(latestItem.title, latestItem.id) ||
          DirectYouTubeStreamResolver.isPlaceholderArtist(latestItem.artist)) {
        unawaited(_healPlaceholderMetadata(latestItem, i, token));
      }
    }

    Object? lastError;
    // Direct gets 1 fallback attempt (server live proxy). Server proxy gets 1 bounded attempt.
    final maxAttempts = _isRemoteStreamUrl(targetUrl) ? (usingDirectStream ? 2 : 1) : 1;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      final attemptTimeout =
          usingDirectStream ? loadTimeout : const Duration(seconds: 20);
      _startWatchdog(token, i, item, isAutoSkip: isAutoSkip);
      try {
        await playbackEngine
            .setUrl(
              targetUrl,
              autoPlay: _userWantsPlay,
              timeout: attemptTimeout,
              headers: targetHeaders,
            )
            .timeout(attemptTimeout);
        if (token != _playToken) return;

        lastError = null;
        if (_pendingResumeTrackId == item.id && _pendingResumePositionMs > 3000) {
          final resumeMs = _pendingResumePositionMs;
          _pendingResumeTrackId = null;
          _pendingResumePositionMs = 0;
          try {
            await playbackEngine.seek(Duration(milliseconds: resumeMs));
          } catch (e) {
            debugPrint('Music resume seek note: $e');
          }
        } else if (_pendingResumeTrackId != null) {
          _pendingResumeTrackId = null;
          _pendingResumePositionMs = 0;
        }
        if (_userWantsPlay && !usingDirectStream) {
          _precacheNext(i);
          _enrichTrackMetadata(item, i, token);
        }
        break;
      } catch (e) {
        _watchdogTimer?.cancel();
        lastError = e;
        debugPrint('Music playback setUrl attempt ${attempt + 1}/$maxAttempts (direct=$usingDirectStream) failed: $e');
        if (token != _playToken || !_userWantsPlay) return;
        if (attempt + 1 < maxAttempts) {
          if (usingDirectStream) {
            // Direct stream failed (e.g. 403/network): evict and fall back cleanly to server proxy.
            DirectYouTubeStreamResolver.instance.evict(item.id);
            _directProxyUrlsByTrackId.remove(item.id);
            _directPendingServerCacheIds.remove(item.id);
            usingDirectStream = false;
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
        !DirectYouTubeStreamResolver.isPlaceholderArtist(current.artist)) {
      return;
    }
    final meta = await DirectYouTubeStreamResolver.instance.fetchMetadata(item.id);
    if (meta != null && token == _playToken) {
      _applyMetadataHeal(i, token, meta: meta);
    }
  }

  /// Returns whichever URL (server proxy/vault, loopback chunked direct proxy,
  /// or cached direct YouTube stream) is currently confirmed ready on the
  /// standby deck, or `null`.
  String? _readyStandbyUrlFor(PlaybackItem item) {
    final proxyUrl = _resolvePlaybackUrl(item);
    if (playbackEngine.isStandbyReadyFor(proxyUrl)) return proxyUrl;
    final loopbackUrl = _directProxyUrlsByTrackId[item.id];
    if (loopbackUrl != null && playbackEngine.isStandbyReadyFor(loopbackUrl)) {
      return loopbackUrl;
    }
    final directUrl = DirectYouTubeStreamResolver.instance.getCached(item.id)?.url;
    if (directUrl != null && playbackEngine.isStandbyReadyFor(directUrl)) {
      return directUrl;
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
  }) async {
    if (token != _playToken) return;
    _watchdogTimer?.cancel();
    _isLoadingTrack = false;
    _isCrossfadingTrack = false;
    _optimisticPlaying = null;

    try {
      await playbackEngine.stop().timeout(const Duration(milliseconds: 1500));
    } catch (_) {}

    if (token != _playToken) return;

    final reason = _shortErrorReason(error, isDirect: isDirect);
    _consecutiveFailures++;
    // The cached stream URL may be stale: resolve it again on the next try.
    _warmedTrackIds.remove(item.id);
    _directPendingServerCacheIds.remove(item.id);
    _directProxyUrlsByTrackId.remove(item.id);
    DirectYouTubeStreamResolver.instance.evict(item.id);

    // Only auto-skip during background/auto-advance playback — never silently
    // jump past a track the user explicitly tapped before it ever started.
    if (isAutoSkip && _userWantsPlay && _consecutiveFailures <= maxConsecutiveAutoSkips) {
      final nextIdx = computeNextIndex();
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
    final needsCover = _isLowResCoverUrl(item.thumbnail);
    final needsAlbum = item.album.trim().isEmpty;
    final needsGenre = item.genre.trim().isEmpty;
    final needsYear = item.year <= 0;
    if (!needsCover && !needsAlbum && !needsGenre && !needsYear) return;
    if (_dataSaver && !needsAlbum && !needsGenre) return;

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
          final newQ = List<PlaybackItem>.from(_state.queue);
          newQ[i] = current.copyWith(
            thumbnail: nextThumb,
            album: nextAlbum,
            genre: nextGenre,
            year: nextYear,
          );
          _state = _state.copyWith(queue: newQ);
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
      return;
    }
    final transitionToken = ++_playToken;
    final nextItem = _state.queue[nextIdx];
    _recordCurrentTrackTelemetry(skipped: false);

    final nextUrl = _readyStandbyUrlFor(nextItem);
    if (nextUrl != null) {
      final directCached = DirectYouTubeStreamResolver.instance.getCached(nextItem.id);
      final usedDirect = directCached != null && nextUrl == directCached.url;
      bool started = false;
      try {
        started = await playbackEngine.startCrossfade(
          duration: duration,
          mode: duration.inMilliseconds <= 0
              ? PlaybackTransitionMode.gapless
              : _transitionMode,
          expectedUrl: nextUrl,
          plan: plan,
          onSwapped: () {
            if (transitionToken != _playToken) return;
            if (nextIdx < 0 || nextIdx >= _state.queue.length) return;
            _state = _state.copyWith(currentIndex: nextIdx);
            _hasPrecachedMidpoint = false;
            _hasPrecachedEightyPercent = false;
            _standbyPreloadAttempted = false;
            _playbackError = null;
            _consecutiveFailures = 0;
            if (usedDirect) {
              _activeStreamType = 'DIRECT';
              _activeBitrate = directCached.bitrate;
              if (!_dataSaver) {
                precacheTrack(nextItem.id, prefetch: true);
              }
            }
            _precacheNext(nextIdx);
            if (!usedDirect) {
              _enrichTrackMetadata(nextItem, nextIdx, transitionToken);
            }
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
    if (transitionToken == _playToken) {
      await playAt(nextIdx);
    }
  }

  bool _isFetchingRadio = false;

  Future<void> _fetchAndAppendRadio() async {
    if (_isFetchingRadio || _state.queue.isEmpty) return;
    _isFetchingRadio = true;
    try {
      final lastItem = _state.queue.last;
      final recs = await MusicRepository.instance.getRecommendations(
        seedTrackId: lastItem.id,
        artist: lastItem.artist,
        genre: lastItem.genre,
        title: lastItem.title,
        limit: 15,
      );

      final existingIds = _state.queue.map((i) => i.id).toSet();
      final existingTitles = _state.queue.map((i) => i.title.trim().toLowerCase()).toSet();
      final cleanSeedTitle = lastItem.title.toLowerCase().replaceAll(RegExp(r'[\(\[\{].*?[\)\]\}]'), '').trim();

      int addedCount = 0;
      if (recs.isNotEmpty) {
        for (final r in recs) {
          if (existingIds.contains(r.id)) continue;
          final rTitleLower = r.title.trim().toLowerCase();
          if (existingTitles.contains(rTitleLower)) continue;

          // Strictly filter out duplicates or remixes of the seed song
          if (cleanSeedTitle.isNotEmpty && cleanSeedTitle.length >= 3) {
            if (rTitleLower.contains(cleanSeedTitle) || cleanSeedTitle.contains(rTitleLower)) {
              continue;
            }
          }
          if ((rTitleLower.contains('remix') ||
                  rTitleLower.contains('vip edit') ||
                  rTitleLower.contains('cover') ||
                  rTitleLower.contains('karaoke') ||
                  rTitleLower.contains('slowed') ||
                  rTitleLower.contains('reverb')) &&
              !cleanSeedTitle.contains('remix')) {
            continue;
          }

          existingIds.add(r.id);
          existingTitles.add(rTitleLower);
          addedCount++;

          final isLocal = (r.filePath.isNotEmpty && !kIsWeb) || r.id.startsWith('local_') || r.id.startsWith('phone_');
          final streamUrl = isLocal && r.filePath.isNotEmpty
              ? r.filePath
              : '${ApiClient.instance.daemonUrl}/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(r.id)}&proxy=true';
          addToQueue(PlaybackItem(
            id: r.id,
            url: streamUrl,
            title: r.title,
            artist: r.artist,
            artistId: r.artistId,
            thumbnail: r.thumbnail.isNotEmpty ? r.thumbnail : r.thumbnailUrl,
            album: r.album,
            albumId: r.albumId,
            genre: r.genre,
            year: r.year ?? 0,
            filePath: r.filePath,
          ));
        }
      }

      // If remote recommendations are sparse or offline, fallback to user's library tracks
      if (addedCount < 5) {
        final libTracks = MusicRepository.instance.tracks.value;
        if (libTracks.isNotEmpty) {
          final candidates = libTracks.where((t) {
            if (existingIds.contains(t.id)) return false;
            final tTitle = t.title.trim().toLowerCase();
            if (existingTitles.contains(tTitle)) return false;
            if (cleanSeedTitle.isNotEmpty && tTitle.contains(cleanSeedTitle)) return false;
            return true;
          }).toList()..shuffle();

          for (final t in candidates.take(10 - addedCount)) {
            existingIds.add(t.id);
            existingTitles.add(t.title.trim().toLowerCase());
            final isLocal = (t.filePath.isNotEmpty && !kIsWeb) || t.id.startsWith('local_') || t.id.startsWith('phone_');
            final streamUrl = isLocal && t.filePath.isNotEmpty
                ? t.filePath
                : '${ApiClient.instance.daemonUrl}/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(t.id)}&proxy=true';
            addToQueue(PlaybackItem(
              id: t.id,
              url: streamUrl,
              title: t.title,
              artist: t.artist,
              thumbnail: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
              album: t.album,
              genre: t.genre,
              year: t.year ?? 0,
              filePath: t.filePath,
            ));
          }
        }
      }

      precacheUpcoming();
    } catch (e) {
      debugPrint('Error fetching infinite radio recommendations: $e');
    } finally {
      _isFetchingRadio = false;
    }
  }

  void _precacheNext(int i) {
    precacheUpcoming();
    if (_infiniteRadio && i >= _state.queue.length - (_lookaheadWindow + 1)) {
      _fetchAndAppendRadio();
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

    // Cold start / idle / previously-failed player: load and play in one tap
    if (p.audioSource == null ||
        p.processingState == ProcessingState.idle ||
        (!p.playing && _playbackError != null)) {
      _playbackError = null;
      _consecutiveFailures = 0;
      await _playAt(_state.currentIndex.clamp(0, _state.queue.length - 1));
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
      _isLoadingTrack = false;
      _isCrossfadingTrack = false;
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

  int? computeNextIndex() {
    if (_state.queue.isEmpty) return null;
    final q = _state.queue;
    final idx = _state.currentIndex;
    if (_state.shuffle && q.length > 1) {
      int target;
      do {
        target = _rng.nextInt(q.length);
      } while (target == idx);
      return target;
    } else if (idx < q.length - 1) {
      return idx + 1;
    } else if (_state.repeat == PlaybackRepeat.all) {
      return 0;
    }
    return null;
  }

  int? computePreviousIndex() {
    if (_state.queue.isEmpty) return null;
    final q = _state.queue;
    final idx = _state.currentIndex;
    if (_state.shuffle && q.length > 1) {
      return _rng.nextInt(q.length);
    } else if (idx > 0) {
      return idx - 1;
    } else if (_state.repeat == PlaybackRepeat.all) {
      return q.length - 1;
    }
    return 0;
  }

  void _recordCurrentTrackTelemetry({bool skipped = false}) {
    final cur = currentItem;
    final p = player;
    if (cur == null || p == null) return;
    final posMs = p.position.inMilliseconds;
    final durMs = (p.duration ?? Duration.zero).inMilliseconds;
    if (durMs <= 0 && posMs <= 3000) return;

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
    if (userInitiated) {
      _consecutiveFailures = 0;
      _playbackError = null;
      _recordCurrentTrackTelemetry(skipped: true);
    }
    final target = computeNextIndex();

    if (target == null) {
      _isCrossfadingTrack = false;
      playbackEngine.cancelCrossfade();
      if (_infiniteRadio) {
        unawaited(_fetchAndAppendRadio().then((_) {
          if (_state.currentIndex < _state.queue.length - 1) {
            playAt(_state.currentIndex + 1);
          }
        }));
      } else if (_state.queue.length > 1 && _state.repeat == PlaybackRepeat.all) {
        await playAt(0);
      }
      return;
    }

    // Crisp 2.2s DJ bass-swap blend on manual skip when enabled and standby deck is already primed.
    if (!kIsWeb &&
        userInitiated &&
        wasPlaying &&
        _djTransitions &&
        _transitionMode != PlaybackTransitionMode.gapless &&
        target < _state.queue.length) {
      if (_readyStandbyUrlFor(_state.queue[target]) != null) {
        final curItem = currentItem;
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
    playbackEngine.cancelCrossfade();
    // Instant switch when standby isn't primed or DJ skip blend is disabled
    await playAt(target);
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
    if (_readyStandbyUrlFor(nextItem) == null) {
      mixTelemetry.value = const MixTelemetry(
        isPreparing: true,
        planLabel: 'Buffering Deck B…',
      );
      await _preloadStandbyHybrid(nextItem);
      if (_readyStandbyUrlFor(nextItem) == null) {
        mixTelemetry.value = const MixTelemetry();
        return 'Could not buffer next track for mixing.';
      }
    }
    final durSec = _crossfadeDuration > 0 ? _crossfadeDuration.clamp(4, 10) : 6;
    final mode = _transitionMode == PlaybackTransitionMode.gapless
        ? PlaybackTransitionMode.automix
        : _transitionMode;
    final plan = AutomixPlanner.build(
      outgoing: curItem != null ? _audioFeaturesCache[curItem.id] : null,
      incoming: _audioFeaturesCache[nextItem.id],
      outgoingDurationMs: (player?.duration ?? const Duration(seconds: 180)).inMilliseconds,
      userDurationSec: durSec,
      mode: mode,
    );
    _isCrossfadingTrack = true;
    _activeAutomixPlan = plan;
    _lastSkipDirection = 1;
    await _performCrossfadeTransition(
      nextIdx,
      Duration(milliseconds: plan.blendDurationMs),
      plan: plan,
    );
    return null;
  }

  Future<void> previous() async {
    if (!isAvailable || _state.queue.isEmpty) return;
    _lastSkipDirection = -1;
    _isCrossfadingTrack = false;
    _consecutiveFailures = 0;
    _playbackError = null;
    playbackEngine.cancelCrossfade();
    final p = player;
    if (p != null && p.position > const Duration(seconds: 3)) {
      await p.seek(Duration.zero);
      return;
    }
    final target = computePreviousIndex();
    if (target != null) {
      await playAt(target);
    }
  }

  Future<void> seek(Duration position) async {
    await playbackEngine.seek(position);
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
      if (_readyStandbyUrlFor(_state.queue[target]) != null) {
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
    _standbyPreloadAttempted = false;
    notifyListeners();
    playbackEngine.setRepeatOne(mode == PlaybackRepeat.one);
  }

  void toggleShuffle() {
    _state = _state.copyWith(shuffle: !_state.shuffle);
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void setShuffle(bool enabled) {
    if (_state.shuffle == enabled) return;
    _state = _state.copyWith(shuffle: enabled);
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void removeAt(int index) {
    final q = List<PlaybackItem>.of(_state.queue);
    if (index < 0 || index >= q.length) return;
    final idx = _state.currentIndex;
    q.removeAt(index);
    if (idx == index) {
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
    _standbyPreloadAttempted = false;
    notifyListeners();
  }

  void playIndex(int i) => playAt(i);
  void reorderQueue(int oldIndex, int newIndex) => reorder(oldIndex, newIndex);

  void clearQueue() {
    _playToken++;
    _userWantsPlay = false;
    _isLoadingTrack = false;
    _isCrossfadingTrack = false;
    _activeAutomixPlan = null;
    _optimisticPlaying = null;
    _playbackError = null;
    _consecutiveFailures = 0;
    _watchdogTimer?.cancel();
    _state = const PlaybackQueueState();
    playbackEngine.stop();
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
        // Fail fast if player dropped to idle with zero progress after ~20s
        if (ticks >= 80 &&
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
      // Hard upper bound (~30s) with no audio progress
      if (ticks >= 120) {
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

  /// The current stream URL for the playing item.
  String get currentPlaybackUrl => currentItem?.url ?? '';

  @override
  void dispose() {
    _userWantsPlay = false;
    _isLoadingTrack = false;
    _watchdogTimer?.cancel();
    _processingSub?.cancel();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    playbackEngine.dispose();
    super.dispose();
  }
}