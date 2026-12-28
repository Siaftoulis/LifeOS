import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../api_client.dart';
import 'po_token_webview_fallback.dart';

/// A BotGuard-attested Proof-of-Origin (PO) Token bundled with the matching
/// `visitorData` session identifier and expiry metadata.
///
/// NOTE: Never log [poToken] or [visitorData] verbatim.
class PoTokenResult {
  const PoTokenResult({
    required this.poToken,
    required this.visitorData,
    required this.expiresAt,
    this.clientType = 'WEB_REMIX',
    this.bindingType = 'video_id',
    this.contentBinding = '',
    this.source = 'server',
  });

  final String poToken;
  final String visitorData;
  final DateTime expiresAt;
  final String clientType;
  final String bindingType;
  final String contentBinding;
  final String source;

  bool isExpired({DateTime? now, Duration safetyMargin = const Duration(minutes: 10)}) {
    final ref = now ?? DateTime.now();
    return !expiresAt.isAfter(ref.add(safetyMargin));
  }

  /// True when the token is still usable but close enough to expiry that
  /// a foreground Activity should proactively refresh it (default `<15 min`).
  bool isExpiringSoon({
    DateTime? now,
    Duration threshold = const Duration(minutes: 15),
  }) {
    final ref = now ?? DateTime.now();
    return !expiresAt.isAfter(ref.add(threshold));
  }

  static PoTokenResult? fromJson(
    Map<String, dynamic> json, {
    String fallbackSource = 'server',
  }) {
    final token = (json['poToken'] ?? json['po_token'] ?? '').toString().trim();
    if (token.isEmpty) return null;
    final visitor = (json['visitorData'] ?? json['visitor_data'] ?? '').toString().trim();
    final rawExp = (json['expiresAt'] ?? json['expires_at'] ?? '').toString().trim();
    final parsedExp = DateTime.tryParse(rawExp)?.toUtc();
    final expiresAt = parsedExp ?? DateTime.now().toUtc().add(const Duration(hours: 4));
    final clientType = (json['clientType'] ?? json['client_type'] ?? 'WEB_REMIX')
        .toString()
        .trim();
    final bindingType = (json['bindingType'] ?? json['binding_type'] ?? 'video_id')
        .toString()
        .trim();
    final contentBinding =
        (json['contentBinding'] ?? json['content_binding'] ?? '').toString().trim();
    final source = (json['source'] ?? fallbackSource).toString().trim();
    return PoTokenResult(
      poToken: token,
      visitorData: visitor,
      expiresAt: expiresAt,
      clientType: clientType.isEmpty ? 'WEB_REMIX' : clientType,
      bindingType: bindingType.isEmpty ? 'video_id' : bindingType,
      contentBinding: contentBinding,
      source: source.isEmpty ? fallbackSource : source,
    );
  }
}

/// Callback signature for requesting a PO Token from the LifeOS Go daemon.
typedef PoTokenServerFetcher = Future<PoTokenResult?> Function({
  String? videoId,
  required bool forceRefresh,
});

/// Callback signature for the Phase 3 Android hidden WebView fallback.
typedef PoTokenWebViewFallback = Future<PoTokenWebViewResult?> Function({
  required String contentBinding,
  required String clientType,
  required Duration timeout,
  required bool isForegroundActivity,
  String? visitorData,
});

/// Manages YouTube BotGuard GVS PO Tokens from two sources:
/// 1. Server-side provider (`GET /api/v1/music/po-token`, backed by `bgutil-pot`).
/// 2. Optional Android hidden WebView fallback (Phase 3) when off-Tailnet.
///
/// Features:
/// - In-memory LRU cache keyed by `video:<id>` (content-bound) or `session`.
/// - `SharedPreferences` persistence for the reusable session entry only.
/// - Singleflight deduplication per cache key so concurrent resolves share work.
/// - Exponential cooldown backoff when the WebView fallback fails or times out.
/// - Foreground proactive pre-refresh hook (`preRefreshIfExpiring`) and shorter
///   headless timeout (`4s` vs `8s` foreground) ready for Phase 3.
class PoTokenManager {
  PoTokenManager({
    PoTokenServerFetcher? serverFetcher,
    PoTokenWebViewFallback? webViewFallback,
    DateTime Function()? clock,
    this.maxCacheEntries = 128,
    this.serverTimeout = const Duration(seconds: 3),
    this.foregroundWebViewTimeout = const Duration(seconds: 8),
    this.headlessWebViewTimeout = const Duration(seconds: 4),
    this.preRefreshThreshold = const Duration(minutes: 15),
    this.enablePersistence = true,
  })  : _serverFetcher = serverFetcher,
        _webViewFallback = webViewFallback,
        _clock = clock ?? DateTime.now;

  static final PoTokenManager instance = PoTokenManager();

  static const _prefTokenKey = 'music_pot_session_token';
  static const _prefVisitorKey = 'music_pot_session_visitor';
  static const _prefExpiresKey = 'music_pot_session_expires_ms';
  static const _prefClientKey = 'music_pot_session_client';

  static const List<Duration> _webViewBackoffSteps = [
    Duration(seconds: 60),
    Duration(seconds: 120),
    Duration(seconds: 300),
  ];

  final PoTokenServerFetcher? _serverFetcher;
  final PoTokenWebViewFallback? _webViewFallback;
  final DateTime Function() _clock;

  final int maxCacheEntries;
  final Duration serverTimeout;
  final Duration foregroundWebViewTimeout;
  final Duration headlessWebViewTimeout;
  final Duration preRefreshThreshold;
  final bool enablePersistence;

  final Map<String, PoTokenResult> _cache = {};
  final Map<String, Future<PoTokenResult?>> _inFlight = {};

  bool _sessionLoadedFromPrefs = false;
  bool _isForegroundActivity = true;
  DateTime? _webViewCooldownUntil;
  int _webViewFailureStreak = 0;

  /// Whether an Android Activity is currently in the foreground (updated by `app_lifecycle.dart`).
  bool get isForegroundActivity => _isForegroundActivity;

  /// Updates whether an Android Activity is currently live in the foreground so
  /// background playback uses the shorter headless WebView timeout (`4s`).
  void setForegroundActivity(bool active) {
    _isForegroundActivity = active;
  }

  static String _cacheKey(String? videoId) {
    final trimmed = videoId?.trim() ?? '';
    return trimmed.isEmpty ? 'session' : 'video:$trimmed';
  }

  /// Returns the effective WebView timeout based on whether an Activity is live.
  @visibleForTesting
  Duration webViewTimeoutFor({required bool isForegroundActivity}) =>
      isForegroundActivity ? foregroundWebViewTimeout : headlessWebViewTimeout;

  /// True when the WebView fallback is currently backed off after errors/timeouts.
  @visibleForTesting
  bool get isWebViewInCooldown {
    final until = _webViewCooldownUntil;
    return until != null && _clock().isBefore(until);
  }

  @visibleForTesting
  DateTime? get webViewCooldownUntil => _webViewCooldownUntil;

  /// Returns a valid PO Token (cached, server-fetched, or Phase 3 WebView fallback),
  /// or `null` when unavailable. Never throws.
  Future<PoTokenResult?> getToken({
    String? videoId,
    bool forceRefresh = false,
    bool dataSaver = false,
    bool? isForegroundActivity,
  }) async {
    if (kIsWeb) return null;

    await _ensureSessionLoaded();

    final effectiveForeground = isForegroundActivity ?? _isForegroundActivity;
    final cleanVideoId = videoId?.trim() ?? '';
    final key = _cacheKey(cleanVideoId);
    final now = _clock();

    if (!forceRefresh) {
      final cached = _cache[key];
      if (cached != null && !cached.isExpired(now: now)) {
        return cached;
      }
      if (cached != null) {
        _cache.remove(key);
      }
    } else {
      _cache.remove(key);
    }

    final existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    final future = _fetchToken(
      videoId: cleanVideoId,
      key: key,
      forceRefresh: forceRefresh,
      dataSaver: dataSaver,
      isForegroundActivity: effectiveForeground,
    );
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  /// Proactively refreshes the session/video token while a foreground Activity is
  /// active if fewer than [preRefreshThreshold] (default 15 minutes) remain.
  ///
  /// When [onlyIfCached] is `true`, returns `null` immediately if no cached token
  /// exists so idle app resumes never spin up a WebView or network call needlessly.
  Future<PoTokenResult?> preRefreshIfExpiring({
    String? videoId,
    bool? isForegroundActivity,
    bool dataSaver = false,
    bool onlyIfCached = false,
  }) async {
    final effectiveForeground = isForegroundActivity ?? _isForegroundActivity;
    if (kIsWeb || !effectiveForeground || dataSaver) return null;
    await _ensureSessionLoaded();
    final key = _cacheKey(videoId);
    final current = _cache[key] ?? _cache['session'];
    if (current == null && onlyIfCached) {
      return null;
    }
    if (current != null && !current.isExpiringSoon(now: _clock(), threshold: preRefreshThreshold)) {
      return current;
    }
    return getToken(
      videoId: videoId,
      forceRefresh: true,
      dataSaver: dataSaver,
      isForegroundActivity: true,
    );
  }

  /// Invalidates either a single video-bound entry or all cached tokens
  /// (e.g. after HTTP 403 mid-stream or seek failure).
  void invalidate({String? videoId, String? reason}) {
    final cleanVideoId = videoId?.trim() ?? '';
    if (cleanVideoId.isNotEmpty) {
      _cache.remove(_cacheKey(cleanVideoId));
      debugPrint('PoTokenManager invalidated video=$cleanVideoId (reason=${reason ?? "unspecified"})');
      return;
    }
    _cache.clear();
    if (enablePersistence) {
      unawaited(_clearPersistedSession());
    }
    debugPrint('PoTokenManager invalidated all tokens (reason=${reason ?? "unspecified"})');
  }

  @visibleForTesting
  void clearForTest() {
    _cache.clear();
    _inFlight.clear();
    _sessionLoadedFromPrefs = true;
    _isForegroundActivity = true;
    _webViewCooldownUntil = null;
    _webViewFailureStreak = 0;
  }

  Future<PoTokenResult?> _fetchToken({
    required String videoId,
    required String key,
    required bool forceRefresh,
    required bool dataSaver,
    required bool isForegroundActivity,
  }) async {
    // 1. Server-side PO Token provider (backed by local bgutil-pot on daemon).
    final serverResult = await _fetchFromServer(
      videoId: videoId,
      forceRefresh: forceRefresh,
    );
    if (serverResult != null && serverResult.poToken.isNotEmpty) {
      _webViewFailureStreak = 0;
      _webViewCooldownUntil = null;
      _storeResult(key, serverResult);
      return serverResult;
    }

    // 2. Optional Android hidden WebView fallback (Phase 3) when server is unreachable.
    //    Skipped in Data Saver mode and while exponential backoff cooldown is active.
    if (dataSaver || isWebViewInCooldown) {
      return null;
    }
    final webViewFn = _webViewFallback ?? mintPoTokenViaWebView;
    final timeout = webViewTimeoutFor(isForegroundActivity: isForegroundActivity);
    final cachedVisitor = _cache['session']?.visitorData;
    try {
      final res = await webViewFn(
        contentBinding: videoId.isNotEmpty ? videoId : (cachedVisitor ?? ''),
        clientType: 'WEB_REMIX',
        timeout: timeout,
        isForegroundActivity: isForegroundActivity,
        visitorData: (cachedVisitor != null && cachedVisitor.isNotEmpty)
            ? cachedVisitor
            : null,
      ).timeout(timeout + const Duration(seconds: 1));
      if (res != null && res.poToken.isNotEmpty) {
        _webViewFailureStreak = 0;
        _webViewCooldownUntil = null;
        final mapped = PoTokenResult(
          poToken: res.poToken,
          visitorData: res.visitorData.isNotEmpty
              ? res.visitorData
              : (cachedVisitor ?? ''),
          expiresAt: res.expiresAt,
          clientType: res.clientType,
          bindingType: videoId.isNotEmpty ? 'video_id' : 'visitor_data',
          contentBinding: res.contentBinding.isNotEmpty ? res.contentBinding : videoId,
          source: 'webview',
        );
        _storeResult(key, mapped);
        return mapped;
      }
      _recordWebViewFailure();
    } catch (e) {
      _recordWebViewFailure();
      debugPrint('PoTokenManager WebView fallback note: $e');
    }
    return null;
  }

  void _recordWebViewFailure() {
    final idx = _webViewFailureStreak.clamp(0, _webViewBackoffSteps.length - 1);
    _webViewCooldownUntil = _clock().add(_webViewBackoffSteps[idx]);
    _webViewFailureStreak++;
  }

  Future<PoTokenResult?> _fetchFromServer({
    required String videoId,
    required bool forceRefresh,
  }) async {
    final custom = _serverFetcher;
    if (custom != null) {
      try {
        return await custom(
          videoId: videoId.isEmpty ? null : videoId,
          forceRefresh: forceRefresh,
        ).timeout(serverTimeout);
      } catch (e) {
        debugPrint('PoTokenManager server fetch note: $e');
        return null;
      }
    }
    if (!ApiClient.hasInstance) return null;
    try {
      final params = <String>[
        if (videoId.isNotEmpty) 'video_id=${Uri.encodeQueryComponent(videoId)}',
        if (forceRefresh) 'refresh=1',
      ];
      final qs = params.isEmpty ? '' : '?${params.join('&')}';
      final raw = await ApiClient.instance
          .getDaemon('/api/v1/music/po-token$qs')
          .timeout(serverTimeout);
      if (raw is Map) {
        return PoTokenResult.fromJson(
          Map<String, dynamic>.from(raw),
          fallbackSource: 'server',
        );
      }
    } catch (e) {
      debugPrint('PoTokenManager server /api/v1/music/po-token note: $e');
    }
    return null;
  }

  void _storeResult(String key, PoTokenResult result) {
    if (_cache.length >= maxCacheEntries && !_cache.containsKey(key)) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = result;
    // Retain visitorData/session metadata under 'session' if this result carries a
    // session-bound token or we have no session entry yet.
    if (key == 'session' || result.bindingType == 'visitor_data') {
      _cache['session'] = result;
      if (enablePersistence) {
        unawaited(_persistSession(result));
      }
    } else if (!_cache.containsKey('session') && result.visitorData.isNotEmpty) {
      _cache['session'] = result;
      if (enablePersistence) {
        unawaited(_persistSession(result));
      }
    }
  }

  Future<void> _ensureSessionLoaded() async {
    if (_sessionLoadedFromPrefs) return;
    _sessionLoadedFromPrefs = true;
    if (!enablePersistence) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_prefTokenKey) ?? '';
      final expMs = prefs.getInt(_prefExpiresKey) ?? 0;
      if (token.isEmpty || expMs <= 0) return;
      final expiresAt = DateTime.fromMillisecondsSinceEpoch(expMs, isUtc: true);
      final visitor = prefs.getString(_prefVisitorKey) ?? '';
      final clientType = prefs.getString(_prefClientKey) ?? 'WEB_REMIX';
      final restored = PoTokenResult(
        poToken: token,
        visitorData: visitor,
        expiresAt: expiresAt,
        clientType: clientType,
        bindingType: 'visitor_data',
        contentBinding: visitor,
        source: 'cache',
      );
      if (!restored.isExpired(now: _clock())) {
        _cache.putIfAbsent('session', () => restored);
      } else {
        unawaited(_clearPersistedSession());
      }
    } catch (_) {}
  }

  Future<void> _persistSession(PoTokenResult result) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefTokenKey, result.poToken);
      await prefs.setString(_prefVisitorKey, result.visitorData);
      await prefs.setInt(_prefExpiresKey, result.expiresAt.toUtc().millisecondsSinceEpoch);
      await prefs.setString(_prefClientKey, result.clientType);
    } catch (_) {}
  }

  Future<void> _clearPersistedSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefTokenKey);
      await prefs.remove(_prefVisitorKey);
      await prefs.remove(_prefExpiresKey);
      await prefs.remove(_prefClientKey);
    } catch (_) {}
  }
}
