import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../api_client.dart';
import 'po_token_manager.dart';

/// Track metadata extracted straight from InnerTube `/player` `videoDetails`
/// at zero extra network cost.
class DirectVideoMetadata {
  const DirectVideoMetadata({
    required this.title,
    required this.artist,
    this.durationSec = 0,
    this.thumbnailUrl = '',
  });

  final String title;
  final String artist;
  final int durationSec;
  final String thumbnailUrl;
}

/// Direct audio stream extracted on the user's device using the device's own IP.
class DirectAudioStream {
  const DirectAudioStream({
    required this.url,
    required this.userAgent,
    required this.streamType,
    required this.bitrate,
    required this.itag,
    required this.expiresAt,
    required this.clientName,
    this.mimeType = '',
    this.contentLength = 0,
    this.title = '',
    this.artist = '',
    this.durationSec = 0,
    this.thumbnailUrl = '',
    this.initRangeStart,
    this.initRangeEnd,
    this.indexRangeStart,
    this.indexRangeEnd,
    this.approxDurationMs = 0,
    this.hlsManifestUrl = '',
    this.audioChannels = 2,
    this.audioSampleRate = 48000,
    this.extraHeaders = const {},
  });

  final String url;
  final String userAgent;
  final String streamType;
  final int bitrate;
  final int itag;
  final DateTime expiresAt;
  final String clientName;
  final String mimeType;
  final int contentLength;
  final String title;
  final String artist;
  final int durationSec;
  final String thumbnailUrl;
  final int? initRangeStart;
  final int? initRangeEnd;
  final int? indexRangeStart;
  final int? indexRangeEnd;
  final int approxDurationMs;
  final String hlsManifestUrl;
  final int audioChannels;
  final int audioSampleRate;
  final Map<String, String> extraHeaders;

  bool get isExpired => DateTime.now().isAfter(expiresAt);

  /// True when YouTube provided valid DASH `initRange` and `indexRange`
  /// byte offsets for direct single-representation MPD playback.
  bool get hasDashRanges =>
      initRangeStart != null &&
      initRangeEnd != null &&
      indexRangeStart != null &&
      indexRangeEnd != null &&
      initRangeStart! >= 0 &&
      initRangeEnd! >= initRangeStart! &&
      indexRangeStart! >= 0 &&
      indexRangeEnd! >= indexRangeStart!;

  Map<String, String> get headers => {
        'User-Agent': userAgent,
        ...extraHeaders,
      };
}

class _InnerTubeClientSpec {
  const _InnerTubeClientSpec({
    required this.name,
    required this.clientId,
    required this.version,
    required this.userAgent,
    this.extraClientFields = const {},
    this.extraHeaders = const {},
    this.requiresPoToken = false,
    this.allowHlsOnly = false,
    this.appendCpn = true,
  });

  final String name;
  final String clientId;
  final String version;
  final String userAgent;
  final Map<String, dynamic> extraClientFields;
  final Map<String, String> extraHeaders;
  final bool requiresPoToken;
  final bool allowHlsOnly;
  final bool appendCpn;
}

/// Optional callback returning a direct googlevideo.com stream URL resolved by
/// the daemon's existing yt-dlp waterfall (zero audio bytes proxied).
typedef ServerDirectUrlFetcher = Future<DirectAudioStream?> Function(
  String videoId, {
  required bool refresh,
});

/// Resolves playable YouTube audio stream URLs directly on Android/Desktop
/// via InnerTube `/player` using the device's own IP:
/// 1. `VISIONOS` 1.02 (zero-PO fast path, plain DASH URLs + `&cpn=`)
/// 2. `WEB_REMIX` (BotGuard `videoId`-bound PO Token + `&pot=` + `&cpn=`)
/// 3. `MWEB` (BotGuard `videoId`-bound PO Token + `&pot=` + `&cpn=`)
/// 4. `WEB_SAFARI` fallback (HLS `.m3u8` manifest)
/// 5. Optional JWT-gated `/api/v1/music/direct-url` (daemon yt-dlp direct URL
///    for `signatureCipher`/`n`-throttled tracks, zero audio proxied).
class DirectYouTubeStreamResolver {
  DirectYouTubeStreamResolver({
    http.Client? client,
    this.perClientTimeout = const Duration(milliseconds: 4000),
    this.probeTimeout = const Duration(milliseconds: 3000),
    this.totalResolveTimeout = const Duration(seconds: 9),
    this.enableVisitorData = true,
    PoTokenManager? poTokenManager,
    ServerDirectUrlFetcher? serverDirectUrlFetcher,
    this.enableServerDirectUrlFallback = true,
  })  : _client = client ?? http.Client(),
        _poTokenManager = poTokenManager ?? PoTokenManager.instance,
        _serverDirectUrlFetcher = serverDirectUrlFetcher;

  static final DirectYouTubeStreamResolver instance = DirectYouTubeStreamResolver();

  final http.Client _client;
  final Duration perClientTimeout;
  final Duration probeTimeout;
  final Duration totalResolveTimeout;
  final bool enableVisitorData;
  final PoTokenManager _poTokenManager;
  final ServerDirectUrlFetcher? _serverDirectUrlFetcher;
  final bool enableServerDirectUrlFallback;

  final Map<String, DirectAudioStream> _cache = {};
  final Map<String, DirectVideoMetadata> _metadataCache = {};
  final Map<String, ({String reason, DateTime expiresAt})> _unplayableCache = {};
  final Map<String, Future<DirectAudioStream?>> _inFlight = {};

  String? _visitorData;
  DateTime? _visitorExpiresAt;
  Future<String?>? _visitorInFlight;

  static const _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';
  static const _musicNextEndpoint =
      'https://music.youtube.com/youtubei/v1/next?prettyPrint=false';
  static const _swDataEndpoint = 'https://www.youtube.com/sw.js_data';
  static final RegExp _visitorRegex = RegExp(r'"(Cg[A-Za-z0-9%_\-]{20,})"');
  static const _cpnAlphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  static final Random _cpnRng = Random.secure();

  // Primary wave prioritizes VISIONOS 1.02 (no PO token or JS cipher needed),
  // raced alongside BotGuard-compatible WEB_REMIX and MWEB clients carrying a
  // videoId-bound GVS PO Token from PoTokenManager.
  // ANDROID_VR / IOS / ANDROID are excluded because they require DroidGuard /
  // iOSGuard attestation and ignore Web BotGuard PO Tokens (403 after ~50s).
  static const List<_InnerTubeClientSpec> _primaryWave = [
    _InnerTubeClientSpec(
      name: 'VISIONOS',
      clientId: '101',
      version: '1.02',
      userAgent:
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15',
      extraClientFields: {
        'deviceMake': 'Apple',
        'deviceModel': 'RealityDevice17,1',
        'osName': 'visionOS',
        'osVersion': '26.5.23O471',
      },
      requiresPoToken: false,
      appendCpn: true,
    ),
    _InnerTubeClientSpec(
      name: 'WEB_REMIX',
      clientId: '67',
      version: '1.20250101.01.00',
      userAgent:
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      extraHeaders: {
        'Origin': 'https://music.youtube.com',
        'Referer': 'https://music.youtube.com/',
      },
      requiresPoToken: true,
      appendCpn: true,
    ),
    _InnerTubeClientSpec(
      name: 'MWEB',
      clientId: '2',
      version: '2.20260909.01.00',
      userAgent:
          'Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1',
      extraClientFields: {
        'deviceMake': 'Apple',
        'deviceModel': 'iPad',
        'osName': 'iPad',
        'osVersion': '16_7_10',
        'platform': 'TABLET',
      },
      extraHeaders: {
        'Origin': 'https://m.youtube.com',
        'Referer': 'https://m.youtube.com/',
      },
      requiresPoToken: true,
      appendCpn: true,
    ),
  ];

  // Fallback wave tries WEB_SAFARI (HLS .m3u8 manifest without JS deciphering).
  static const List<_InnerTubeClientSpec> _fallbackWave = [
    _InnerTubeClientSpec(
      name: 'WEB_SAFARI',
      clientId: '1',
      version: '2.20260907.06.00',
      userAgent:
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15',
      extraHeaders: {
        'Origin': 'https://www.youtube.com',
        'Referer': 'https://www.youtube.com/',
      },
      requiresPoToken: false,
      allowHlsOnly: true,
      appendCpn: true,
    ),
  ];

  /// Generates a 16-character Client Playback Nonce (`cpn`) required by
  /// googlevideo.com to avoid mid-stream throttling/cutoff on app clients.
  static String generateCpn() {
    final chars = List<String>.generate(
      16,
      (_) => _cpnAlphabet[_cpnRng.nextInt(_cpnAlphabet.length)],
    );
    return chars.join();
  }

  /// Appends or replaces query parameters on [uri] without clobbering existing ones.
  static Uri appendQueryParams(Uri uri, Map<String, String> extras) {
    final params = Map<String, String>.from(uri.queryParameters);
    for (final entry in extras.entries) {
      if (entry.value.isNotEmpty) {
        params[entry.key] = entry.value;
      }
    }
    return uri.replace(queryParameters: params);
  }

  static String _cacheKey(String videoId, bool dataSaver) =>
      '${dataSaver ? "low" : "hi"}:$videoId';

  static bool isYouTubeVideoId(String id) {
    final trimmed = id.trim();
    if (trimmed.length != 11) return false;
    if (trimmed.startsWith('local_') || trimmed.startsWith('phone_')) return false;
    return RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(trimmed);
  }

  /// Appends or replaces YouTube's native `range=start-end` query parameter on [uri].
  static Uri appendRangeQueryParam(Uri uri, int start, int end) {
    final params = Map<String, String>.from(uri.queryParameters);
    params['range'] = '$start-$end';
    return uri.replace(queryParameters: params);
  }

  /// True when [title] is missing or is a legacy `Track <videoId>` placeholder.
  static bool isPlaceholderTitle(String title, String videoId) {
    final t = title.trim();
    if (t.isEmpty) return true;
    final id = videoId.trim();
    if (id.isNotEmpty && t == id) return true;
    if (id.isNotEmpty && t.toLowerCase() == 'track ${id.toLowerCase()}') return true;
    return RegExp(r'^Track [A-Za-z0-9_-]{11}$').hasMatch(t);
  }

  /// True when [artist] is empty or a generic unknown placeholder.
  static bool isPlaceholderArtist(String artist) {
    final a = artist.trim().toLowerCase();
    return a.isEmpty ||
        a == 'unknown' ||
        a == 'unknown artist' ||
        a == '<unknown>' ||
        a == 'youtube music';
  }

  /// Returns a cached valid direct stream URL for [videoId], if present.
  DirectAudioStream? getCached(String videoId, {bool? dataSaver}) {
    final keys = dataSaver == null
        ? [_cacheKey(videoId, false), _cacheKey(videoId, true)]
        : [_cacheKey(videoId, dataSaver)];
    for (final key in keys) {
      final entry = _cache[key];
      if (entry == null) continue;
      if (entry.isExpired) {
        _cache.remove(key);
        continue;
      }
      return entry;
    }
    return null;
  }

  /// Returns metadata parsed during any prior InnerTube `/player` query for [videoId],
  /// even if stream probing fell back to the server.
  DirectVideoMetadata? getCachedMetadata(String videoId) =>
      _metadataCache[videoId.trim()];

  /// Returns a cached terminal unplayable reason for [videoId] if YouTube
  /// recently reported the video as permanently unavailable/private/blocked.
  String? getUnplayableReason(String videoId) {
    final key = videoId.trim();
    if (key.isEmpty) return null;
    final entry = _unplayableCache[key];
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt)) {
      _unplayableCache.remove(key);
      return null;
    }
    return entry.reason;
  }

  void _rememberUnplayable(String videoId, String reason) {
    final key = videoId.trim();
    if (key.isEmpty) return;
    if (_unplayableCache.length >= 128) {
      _unplayableCache.remove(_unplayableCache.keys.first);
    }
    _unplayableCache[key] = (
      reason: reason.trim().isEmpty ? 'Track unavailable' : reason.trim(),
      expiresAt: DateTime.now().add(const Duration(minutes: 5)),
    );
  }

  /// Extracts a terminal unplayable reason when YouTube's `playabilityStatus`
  /// indicates the track cannot be played on any client (e.g., private,
  /// deleted, copyright-blocked, region-blocked, members-only).
  ///
  /// Returns `null` for playable (`OK`) or transient/bot-check responses so
  /// fallback clients and server resolvers still get a chance to succeed.
  @visibleForTesting
  static String? parseTerminalUnplayableReason(Map<String, dynamic> payload) {
    final ps = payload['playabilityStatus'];
    if (ps is! Map) return null;
    final status = (ps['status']?.toString() ?? '').trim().toUpperCase();
    if (status.isEmpty || status == 'OK') return null;

    var reason = (ps['reason']?.toString() ?? '').trim();
    if (reason.isEmpty) {
      final errScreen = ps['errorScreen'];
      if (errScreen is Map) {
        final renderer = errScreen['playerErrorMessageRenderer'];
        if (renderer is Map) {
          reason = _extractTextField(renderer['reason']).trim();
          if (reason.isEmpty) {
            reason = _extractTextField(renderer['subreason']).trim();
          }
        }
      }
    }
    final lower = reason.toLowerCase();

    // Never classify anti-bot / temporary rate-limit checks as terminal —
    // another InnerTube client or the server resolver can still play the track.
    const transientMarkers = [
      'not a bot',
      'confirm you’re not a bot',
      "confirm you're not a bot",
      'sign in to confirm',
      'too many requests',
      'try again later',
      'temporarily unavailable',
    ];
    for (final marker in transientMarkers) {
      if (lower.contains(marker)) return null;
    }

    if (status == 'ERROR') {
      return reason.isNotEmpty ? reason : 'Video unavailable';
    }

    const terminalMarkers = [
      'private video',
      'video is private',
      'video unavailable',
      'video is unavailable',
      'has been removed',
      'no longer available',
      'copyright',
      'blocked it',
      'not available in your country',
      'uploader has not made this video available',
      'terminated',
      'members-only',
      'members only',
      'music premium',
      'this live event',
      'premieres in',
      'upcoming',
      'cannot be played',
    ];
    for (final marker in terminalMarkers) {
      if (lower.contains(marker)) {
        return reason.isNotEmpty ? reason : 'Track unavailable';
      }
    }

    if (status == 'UNPLAYABLE' || status == 'LIVE_STREAM_OFFLINE') {
      return reason.isNotEmpty ? reason : 'Track unavailable';
    }
    return null;
  }

  void evict(String videoId) {
    _cache.remove(_cacheKey(videoId, false));
    _cache.remove(_cacheKey(videoId, true));
    _unplayableCache.remove(videoId.trim());
  }

  /// Evicts any cached stream for [videoId] and resolves a fresh direct stream.
  Future<DirectAudioStream?> invalidateAndResolve(
    String videoId, {
    bool dataSaver = false,
    Set<String> excludeClients = const {},
    bool forcePoRefresh = false,
  }) async {
    evict(videoId);
    _inFlight.remove(_cacheKey(videoId, dataSaver));
    return resolve(
      videoId,
      dataSaver: dataSaver,
      excludeClients: excludeClients,
      forcePoRefresh: forcePoRefresh,
    );
  }

  @visibleForTesting
  void clearCache() {
    _cache.clear();
    _metadataCache.clear();
    _unplayableCache.clear();
    _visitorData = null;
    _visitorExpiresAt = null;
  }

  /// Parses `visitorData` token out of `https://www.youtube.com/sw.js_data`.
  @visibleForTesting
  static String? parseVisitorData(String body) {
    final m = _visitorRegex.firstMatch(body);
    return m?.group(1);
  }

  Future<String?> _getVisitorData() async {
    if (!enableVisitorData) return null;
    final exp = _visitorExpiresAt;
    if (_visitorData != null && exp != null && DateTime.now().isBefore(exp)) {
      return _visitorData;
    }
    final pending = _visitorInFlight;
    if (pending != null) return pending;

    final fut = () async {
      try {
        final resp = await _client
            .get(
              Uri.parse(_swDataEndpoint),
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36',
              },
            )
            .timeout(const Duration(seconds: 3));
        if (resp.statusCode == 200) {
          final parsed = parseVisitorData(utf8.decode(resp.bodyBytes));
          if (parsed != null && parsed.isNotEmpty) {
            _visitorData = parsed;
            _visitorExpiresAt = DateTime.now().add(const Duration(minutes: 30));
            return parsed;
          }
        }
      } catch (e) {
        debugPrint('DirectYouTubeStreamResolver visitorData note: $e');
      } finally {
        _visitorInFlight = null;
      }
      return null;
    }();
    _visitorInFlight = fut;
    return fut;
  }

  void _rememberMetadata(String videoId, DirectVideoMetadata? meta) {
    if (meta == null || meta.title.trim().isEmpty) return;
    if (_metadataCache.length >= 200) {
      _metadataCache.remove(_metadataCache.keys.first);
    }
    _metadataCache[videoId.trim()] = meta;
  }

  /// Resolves only `videoDetails` metadata directly via InnerTube (no stream probe).
  Future<DirectVideoMetadata?> fetchMetadata(String videoId) async {
    if (kIsWeb || !isYouTubeVideoId(videoId)) return null;
    final cached = getCachedMetadata(videoId);
    if (cached != null) return cached;
    final visitor = await _getVisitorData();
    for (final spec in _primaryWave) {
      try {
        final payload = await _fetchPlayerPayload(videoId, spec, visitorData: visitor);
        if (payload == null) continue;
        final meta = parseVideoDetails(payload);
        if (meta != null && meta.title.isNotEmpty) {
          _rememberMetadata(videoId, meta);
          return meta;
        }
      } catch (e) {
        debugPrint('DirectYouTubeStreamResolver metadata ${spec.name} note: $e');
      }
    }
    return null;
  }

  /// Resolves a verified direct audio stream URL on the device, or returns `null`
  /// so the caller can fall back seamlessly to the server proxy.
  Future<DirectAudioStream?> resolve(
    String videoId, {
    bool dataSaver = false,
    Set<String> excludeClients = const {},
    bool forcePoRefresh = false,
  }) async {
    if (kIsWeb || !isYouTubeVideoId(videoId)) return null;
    final key = _cacheKey(videoId, dataSaver);
    if (excludeClients.isEmpty && !forcePoRefresh) {
      final cached = getCached(videoId, dataSaver: dataSaver);
      if (cached != null) return cached;
      if (getUnplayableReason(videoId) != null) return null;
      final running = _inFlight[key];
      if (running != null) return running;
    }

    final future = _resolveInternal(
      videoId,
      dataSaver: dataSaver,
      excludeClients: excludeClients,
      forcePoRefresh: forcePoRefresh,
    ).timeout(totalResolveTimeout, onTimeout: () {
      debugPrint(
          'DirectYouTubeStreamResolver: resolve($videoId) hit ${totalResolveTimeout.inSeconds}s cap');
      return null;
    });
    if (excludeClients.isEmpty && !forcePoRefresh) {
      _inFlight[key] = future;
    }
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  Future<({DirectAudioStream? stream, String? terminalReason, bool anyStatusOk})> _resolveWave(
    String videoId,
    List<_InnerTubeClientSpec> rawWave, {
    required bool dataSaver,
    String? visitorData,
    Set<String> excludeClients = const {},
    bool forcePoRefresh = false,
  }) {
    final excludedUpper = excludeClients.map((e) => e.trim().toUpperCase()).toSet();
    final wave = excludedUpper.isEmpty
        ? rawWave
        : rawWave.where((s) => !excludedUpper.contains(s.name.toUpperCase())).toList();
    if (wave.isEmpty) {
      return Future.value((stream: null, terminalReason: null, anyStatusOk: false));
    }

    // Fetch a videoId-bound BotGuard PO Token once per wave if any client needs it.
    Future<PoTokenResult?>? sharedPoFuture;
    if (wave.any((s) => s.requiresPoToken)) {
      sharedPoFuture = _poTokenManager.getToken(
        videoId: videoId,
        forceRefresh: forcePoRefresh,
        dataSaver: dataSaver,
        isForegroundActivity: _poTokenManager.isForegroundActivity,
      );
    }

    final completer =
        Completer<({DirectAudioStream? stream, String? terminalReason, bool anyStatusOk})>();
    int remaining = wave.length;
    bool primaryDone = false;
    bool anyStatusOk = false;
    String? terminalReason;
    DirectAudioStream? bestFallback;
    int bestFallbackIdx = wave.length;
    Timer? graceTimer;

    void completeWith(DirectAudioStream? result) {
      graceTimer?.cancel();
      graceTimer = null;
      if (!completer.isCompleted) {
        completer.complete((
          stream: result,
          terminalReason: result == null ? terminalReason : null,
          anyStatusOk: anyStatusOk || result != null,
        ));
      }
    }

    for (var i = 0; i < wave.length; i++) {
      final idx = i;
      final spec = wave[idx];
      () async {
        try {
          PoTokenResult? po;
          if (spec.requiresPoToken && sharedPoFuture != null) {
            po = await sharedPoFuture;
          }
          final effectiveVisitor = (po != null && po.visitorData.isNotEmpty)
              ? po.visitorData
              : visitorData;
          final outcome = await _queryClient(
            videoId,
            spec,
            dataSaver: dataSaver,
            visitorData: effectiveVisitor,
            poToken: po?.poToken,
          );
          if (outcome.statusOk) {
            anyStatusOk = true;
          } else if (outcome.terminalReason != null && terminalReason == null) {
            terminalReason = outcome.terminalReason;
          }
          final candidate = outcome.stream;
          if (candidate != null && !completer.isCompleted) {
            final ok = await _probeStream(candidate);
            if (ok && !completer.isCompleted) {
              if (idx == 0) {
                debugPrint(
                    'DirectYouTubeStreamResolver: resolved $videoId via ${spec.name} (itag=${candidate.itag}, ${candidate.streamType}, clen=${candidate.contentLength}, dash=${candidate.hasDashRanges}, pot=${po != null && po.poToken.isNotEmpty}, low=$dataSaver)');
                completeWith(candidate);
                return;
              }
              if (idx < bestFallbackIdx) {
                bestFallback = candidate;
                bestFallbackIdx = idx;
              }
              if (primaryDone) {
                debugPrint(
                    'DirectYouTubeStreamResolver: resolved $videoId via ${spec.name} (itag=${candidate.itag}, ${candidate.streamType}, clen=${candidate.contentLength}, dash=${candidate.hasDashRanges}, pot=${po != null && po.poToken.isNotEmpty}, low=$dataSaver)');
                completeWith(bestFallback);
                return;
              }
              graceTimer ??= Timer(const Duration(milliseconds: 350), () {
                if (!completer.isCompleted && bestFallback != null) {
                  debugPrint(
                      'DirectYouTubeStreamResolver: resolved $videoId via ${bestFallback!.clientName} after primary grace window (itag=${bestFallback!.itag}, dash=${bestFallback!.hasDashRanges})');
                  completeWith(bestFallback);
                }
              });
            }
          }
        } catch (e) {
          debugPrint('DirectYouTubeStreamResolver ${spec.name} note: $e');
        } finally {
          if (idx == 0) {
            primaryDone = true;
            if (bestFallback != null && !completer.isCompleted) {
              debugPrint(
                  'DirectYouTubeStreamResolver: resolved $videoId via ${bestFallback!.clientName} (primary unavailable)');
              completeWith(bestFallback);
            }
          }
          remaining--;
          if (remaining == 0 && !completer.isCompleted) {
            completeWith(bestFallback);
          }
        }
      }();
    }

    return completer.future;
  }

  Future<DirectAudioStream?> _fetchServerDirectUrl(
    String videoId, {
    required bool refresh,
  }) async {
    if (!enableServerDirectUrlFallback) return null;
    final custom = _serverDirectUrlFetcher;
    if (custom != null) {
      try {
        return await custom(videoId, refresh: refresh);
      } catch (e) {
        debugPrint('DirectYouTubeStreamResolver server direct-url note: $e');
        return null;
      }
    }
    if (!ApiClient.hasInstance) return null;
    try {
      final qs = refresh ? '?id=${Uri.encodeQueryComponent(videoId)}&refresh=1' : '?id=${Uri.encodeQueryComponent(videoId)}';
      final raw = await ApiClient.instance
          .getDaemon('/api/v1/music/direct-url$qs')
          .timeout(const Duration(seconds: 6));
      if (raw is! Map) return null;
      final url = raw['url']?.toString().trim() ?? '';
      final parsedUri = Uri.tryParse(url);
      final host = parsedUri?.host.toLowerCase() ?? '';
      final isGoogleVideo = parsedUri?.scheme == 'https' &&
          (host == 'googlevideo.com' || host.endsWith('.googlevideo.com'));
      if (!isGoogleVideo) return null;
      final rawExp = raw['expires_at']?.toString().trim() ?? '';
      final exp = DateTime.tryParse(rawExp)?.toUtc() ??
          DateTime.now().toUtc().add(const Duration(hours: 2));
      final ua = raw['user_agent']?.toString().trim() ?? '';
      return DirectAudioStream(
        url: url,
        userAgent: ua.isNotEmpty
            ? ua
            : 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        streamType: (raw['stream_type']?.toString() ?? 'OPUS').toUpperCase(),
        bitrate: (raw['bitrate'] as num?)?.toInt() ?? 160000,
        itag: (raw['itag'] as num?)?.toInt() ?? 251,
        expiresAt: exp,
        clientName: 'SERVER_DIRECT',
      );
    } catch (e) {
      debugPrint('DirectYouTubeStreamResolver server /direct-url note: $e');
      return null;
    }
  }

  Future<DirectAudioStream?> _resolveInternal(
    String videoId, {
    required bool dataSaver,
    Set<String> excludeClients = const {},
    bool forcePoRefresh = false,
  }) async {
    final key = _cacheKey(videoId, dataSaver);
    final visitor = await _getVisitorData();
    for (final wave in const [_primaryWave, _fallbackWave]) {
      final result = await _resolveWave(
        videoId,
        wave,
        dataSaver: dataSaver,
        visitorData: visitor,
        excludeClients: excludeClients,
        forcePoRefresh: forcePoRefresh,
      );
      final winner = result.stream;
      if (winner != null) {
        if (_cache.length >= 120) {
          _cache.remove(_cache.keys.first);
        }
        _cache[key] = winner;
        _unplayableCache.remove(videoId.trim());
        return winner;
      }
      // Fast-fail when every responding InnerTube client confirmed the track
      // is permanently unplayable (private, removed, copyright/geo-blocked).
      // Skipping WEB_SAFARI and server /direct-url saves 10-15s on dead tracks.
      if (!result.anyStatusOk && result.terminalReason != null) {
        debugPrint(
            'DirectYouTubeStreamResolver: fast-failing terminal unplayable $videoId (${result.terminalReason})');
        _rememberUnplayable(videoId, result.terminalReason!);
        return null;
      }
    }

    // Last direct tier (no custom JS deciphering): ask the daemon's existing
    // yt-dlp waterfall for a direct googlevideo.com URL only (zero audio proxied).
    final serverDirect = await _fetchServerDirectUrl(
      videoId,
      refresh: forcePoRefresh,
    );
    if (serverDirect != null && await _probeStream(serverDirect)) {
      if (_cache.length >= 120) {
        _cache.remove(_cache.keys.first);
      }
      _cache[key] = serverDirect;
      _unplayableCache.remove(videoId.trim());
      return serverDirect;
    }
    return null;
  }

  /// Fetches upcoming YouTube Music radio/automix recommendations directly on
  /// the device via InnerTube `WEB_REMIX` `/next`, trying `RDAMVM<videoId>`
  /// first and falling back to `RD<videoId>`.
  ///
  /// Returns maps with keys `{id, title, artist, thumbnail, duration_sec}`
  /// excluding [videoId].
  Future<List<Map<String, dynamic>>> fetchRadioNext(
    String videoId, {
    int limit = 15,
  }) async {
    if (kIsWeb || !isYouTubeVideoId(videoId) || limit <= 0) {
      return const [];
    }
    final visitor = await _getVisitorData();
    final collected = <Map<String, dynamic>>[];
    final seenIds = <String>{videoId.trim()};

    for (final playlistId in ['RDAMVM$videoId', 'RD$videoId']) {
      try {
        final payload = await _fetchMusicNextPayload(
          videoId,
          playlistId,
          visitorData: visitor,
        );
        if (payload == null) continue;
        final items = parseRadioNextResponse(
          payload,
          excludeVideoId: videoId,
          limit: limit,
        );
        for (final item in items) {
          final id = item['id']?.toString() ?? '';
          if (id.isEmpty || seenIds.contains(id)) continue;
          seenIds.add(id);
          collected.add(item);
          if (collected.length >= limit) break;
        }
        if (collected.length >= 3) {
          break;
        }
      } catch (e) {
        debugPrint('DirectYouTubeStreamResolver fetchRadioNext($playlistId) note: $e');
      }
    }

    return collected;
  }

  Future<Map<String, dynamic>?> _fetchMusicNextPayload(
    String videoId,
    String playlistId, {
    String? visitorData,
  }) async {
    final clientMap = <String, dynamic>{
      'clientName': 'WEB_REMIX',
      'clientVersion': '1.20250101.01.00',
      'hl': 'en',
      'gl': 'GR',
      if (visitorData != null && visitorData.isNotEmpty) 'visitorData': visitorData,
    };

    final body = jsonEncode({
      'videoId': videoId,
      'playlistId': playlistId,
      'isAudioOnly': true,
      'enablePersistentPlaylistPanel': true,
      'tunerSettingValue': 'AUTOMIX_SETTING_NORMAL',
      'context': {'client': clientMap},
    });

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
      'Origin': 'https://music.youtube.com',
      'Referer': 'https://music.youtube.com/',
      'X-YouTube-Client-Name': '67',
      'X-YouTube-Client-Version': '1.20250101.01.00',
      if (visitorData != null && visitorData.isNotEmpty)
        'X-Goog-Visitor-Id': visitorData,
    };

    final resp = await _client
        .post(
          Uri.parse(_musicNextEndpoint),
          headers: headers,
          body: body,
        )
        .timeout(const Duration(seconds: 6));

    if (resp.statusCode != 200) {
      debugPrint(
          'DirectYouTubeStreamResolver next($playlistId) HTTP ${resp.statusCode} for $videoId');
      return null;
    }
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;
    return decoded;
  }

  /// Parses YouTube Music `/next` `playlistPanelRenderer.contents`, unwrapping
  /// both `playlistPanelVideoRenderer` and
  /// `playlistPanelVideoWrapperRenderer.primaryRenderer.playlistPanelVideoRenderer`.
  @visibleForTesting
  static List<Map<String, dynamic>> parseRadioNextResponse(
    Map<String, dynamic> payload, {
    required String excludeVideoId,
    int limit = 15,
  }) {
    final rawItems = _extractPlaylistPanelContents(payload);
    if (rawItems.isEmpty) return const [];

    final excluded = excludeVideoId.trim();
    final seen = <String>{if (excluded.isNotEmpty) excluded};
    final out = <Map<String, dynamic>>[];

    for (final raw in rawItems) {
      if (raw is! Map) continue;
      Map? renderer;
      if (raw['playlistPanelVideoRenderer'] is Map) {
        renderer = raw['playlistPanelVideoRenderer'] as Map;
      } else if (raw['playlistPanelVideoWrapperRenderer'] is Map) {
        final wrapper = raw['playlistPanelVideoWrapperRenderer'] as Map;
        final primary = wrapper['primaryRenderer'];
        if (primary is Map && primary['playlistPanelVideoRenderer'] is Map) {
          renderer = primary['playlistPanelVideoRenderer'] as Map;
        }
      }
      if (renderer == null) continue;

      final id = renderer['videoId']?.toString().trim() ?? '';
      if (!isYouTubeVideoId(id) || seen.contains(id)) continue;

      final title = _extractTextField(renderer['title']).trim();
      if (title.isEmpty) continue;

      var artist = _extractArtistFromByline(
        renderer['longBylineText'] ?? renderer['shortBylineText'],
      );
      if (artist.endsWith(' - Topic')) {
        artist = artist.substring(0, artist.length - ' - Topic'.length).trim();
      }

      final durationText = _extractTextField(renderer['lengthText']).trim();
      final durationSec = _parseDurationSec(durationText);

      var bestThumb = '';
      var bestWidth = -1;
      final thumbObj = renderer['thumbnail'];
      if (thumbObj is Map && thumbObj['thumbnails'] is List) {
        for (final t in thumbObj['thumbnails'] as List) {
          if (t is! Map) continue;
          final u = t['url']?.toString().trim() ?? '';
          if (u.isEmpty) continue;
          final w = (t['width'] as num?)?.toInt() ?? 0;
          if (w >= bestWidth) {
            bestWidth = w;
            bestThumb = u;
          }
        }
      }
      if (bestThumb.isEmpty) {
        bestThumb = 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
      }

      seen.add(id);
      out.add({
        'id': id,
        'title': title,
        'artist': artist,
        'thumbnail': bestThumb,
        'duration_sec': durationSec,
      });
      if (out.length >= limit) break;
    }

    return out;
  }

  static List<dynamic> _extractPlaylistPanelContents(Map<String, dynamic> payload) {
    final contents = payload['contents'];
    if (contents is! Map) return const [];

    // Primary YTM path: singleColumnMusicWatchNextResultsRenderer
    final single = contents['singleColumnMusicWatchNextResultsRenderer'];
    if (single is Map) {
      final tabbed = single['tabbedRenderer'];
      if (tabbed is Map) {
        final watchNext = tabbed['watchNextTabbedResultsRenderer'];
        if (watchNext is Map && watchNext['tabs'] is List) {
          for (final tab in watchNext['tabs'] as List) {
            if (tab is! Map) continue;
            final tr = tab['tabRenderer'];
            if (tr is! Map) continue;
            final content = tr['content'];
            if (content is! Map) continue;
            final queue = content['musicQueueRenderer'];
            if (queue is! Map) continue;
            final qContent = queue['content'];
            if (qContent is! Map) continue;
            final panel = qContent['playlistPanelRenderer'];
            if (panel is Map && panel['contents'] is List) {
              return panel['contents'] as List;
            }
          }
        }
      }
    }

    // Secondary fallback path: twoColumnWatchNextResults
    final twoCol = contents['twoColumnWatchNextResults'];
    if (twoCol is Map) {
      final pl = twoCol['playlist'];
      if (pl is Map && pl['playlist'] is Map) {
        final inner = pl['playlist'] as Map;
        if (inner['contents'] is List) {
          return inner['contents'] as List;
        }
      }
    }

    return const [];
  }

  static String _extractTextField(dynamic field) {
    if (field is String) return field;
    if (field is! Map) return '';
    final simple = field['simpleText'];
    if (simple is String && simple.isNotEmpty) return simple;
    final runs = field['runs'];
    if (runs is List) {
      final sb = StringBuffer();
      for (final r in runs) {
        if (r is Map && r['text'] != null) {
          sb.write(r['text'].toString());
        }
      }
      return sb.toString();
    }
    return '';
  }

  static String _extractArtistFromByline(dynamic byline) {
    if (byline is! Map) return '';
    final runs = byline['runs'];
    if (runs is! List) return _extractTextField(byline).trim();
    final parts = <String>[];
    for (final r in runs) {
      if (r is! Map) continue;
      final txt = r['text']?.toString() ?? '';
      if (txt.contains('•')) break;
      final trimmed = txt.trim();
      if (trimmed.isEmpty) continue;
      parts.add(trimmed);
    }
    return parts.join(' ').replaceAll(RegExp(r'\s+,\s+'), ', ').trim();
  }

  static int _parseDurationSec(String text) {
    if (text.isEmpty) return 0;
    final parts = text.split(':').map((p) => int.tryParse(p.trim())).toList();
    if (parts.any((p) => p == null)) return 0;
    if (parts.length == 2) {
      return parts[0]! * 60 + parts[1]!;
    }
    if (parts.length == 3) {
      return parts[0]! * 3600 + parts[1]! * 60 + parts[2]!;
    }
    return 0;
  }

  Future<Map<String, dynamic>?> _fetchPlayerPayload(
    String videoId,
    _InnerTubeClientSpec spec, {
    String? visitorData,
    String? poToken,
  }) async {
    final apiClientName = spec.name == 'WEB_SAFARI' ? 'WEB' : spec.name;
    final clientMap = <String, dynamic>{
      'clientName': apiClientName,
      'clientVersion': spec.version,
      'hl': 'en',
      'gl': 'GR',
      if (visitorData != null && visitorData.isNotEmpty) 'visitorData': visitorData,
      ...spec.extraClientFields,
    };

    final payloadMap = <String, dynamic>{
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      'context': {'client': clientMap},
      if (spec.requiresPoToken && poToken != null && poToken.isNotEmpty)
        'serviceIntegrityDimensions': {'poToken': poToken},
    };
    final body = jsonEncode(payloadMap);

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'User-Agent': spec.userAgent,
      'X-YouTube-Client-Name': spec.clientId,
      'X-YouTube-Client-Version': spec.version,
      ...spec.extraHeaders,
      if (visitorData != null && visitorData.isNotEmpty)
        'X-Goog-Visitor-Id': visitorData,
    };

    final resp = await _client
        .post(
          Uri.parse(_playerEndpoint),
          headers: headers,
          body: body,
        )
        .timeout(perClientTimeout);

    if (resp.statusCode != 200) {
      debugPrint('DirectYouTubeStreamResolver ${spec.name} HTTP ${resp.statusCode} for $videoId');
      return null;
    }
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;
    return decoded;
  }

  Future<({DirectAudioStream? stream, String? terminalReason, bool statusOk})> _queryClient(
    String videoId,
    _InnerTubeClientSpec spec, {
    required bool dataSaver,
    String? visitorData,
    String? poToken,
  }) async {
    final decoded = await _fetchPlayerPayload(
      videoId,
      spec,
      visitorData: visitorData,
      poToken: poToken,
    );
    if (decoded == null) {
      return (stream: null, terminalReason: null, statusOk: false);
    }
    // Always retain videoDetails metadata so placeholder tracks self-heal even
    // if googlevideo.com stream probing fails and falls back to the server.
    _rememberMetadata(videoId, parseVideoDetails(decoded));
    final ps = decoded['playabilityStatus'];
    final statusOk = ps is Map && ps['status'] == 'OK';
    String? terminalReason;
    if (ps is Map && !statusOk) {
      debugPrint(
          'DirectYouTubeStreamResolver ${spec.name} $videoId status=${ps['status']} reason=${ps['reason']}');
      terminalReason = parseTerminalUnplayableReason(decoded);
    }
    final parsed = parsePlayerAudioFormat(
      decoded,
      spec.name,
      spec.userAgent,
      dataSaver: dataSaver,
      poToken: spec.requiresPoToken ? poToken : null,
      cpn: spec.appendCpn ? generateCpn() : null,
      extraHeaders: spec.extraHeaders,
      allowHlsOnly: spec.allowHlsOnly,
    );
    return (stream: parsed, terminalReason: terminalReason, statusOk: statusOk);
  }

  /// Extracts clean title, artist, duration, and highest-res thumbnail from an
  /// InnerTube `/player` payload's `videoDetails` object.
  @visibleForTesting
  static DirectVideoMetadata? parseVideoDetails(Map<String, dynamic> payload) {
    final details = payload['videoDetails'];
    if (details is! Map) return null;

    final rawTitle = details['title']?.toString().trim() ?? '';
    if (rawTitle.isEmpty) return null;

    var artist = details['author']?.toString().trim() ?? '';
    if (artist.endsWith(' - Topic')) {
      artist = artist.substring(0, artist.length - ' - Topic'.length).trim();
    }

    final durationSec = int.tryParse(details['lengthSeconds']?.toString() ?? '') ?? 0;

    String bestThumb = '';
    int bestWidth = -1;
    final thumbObj = details['thumbnail'];
    if (thumbObj is Map && thumbObj['thumbnails'] is List) {
      for (final raw in thumbObj['thumbnails'] as List) {
        if (raw is! Map) continue;
        final url = raw['url']?.toString().trim() ?? '';
        if (url.isEmpty) continue;
        final width = (raw['width'] as num?)?.toInt() ?? 0;
        if (width >= bestWidth) {
          bestWidth = width;
          bestThumb = url;
        }
      }
    }

    return DirectVideoMetadata(
      title: rawTitle,
      artist: artist,
      durationSec: durationSec,
      thumbnailUrl: bestThumb,
    );
  }

  static int? _parseRangeBound(dynamic rangeObj, String key) {
    if (rangeObj is! Map) return null;
    final raw = rangeObj[key];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString().trim() ?? '');
  }

  static String _decorateStreamUrl(String rawUrl, {String? poToken, String? cpn}) {
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null) return rawUrl;
    final extras = <String, String>{};
    if (poToken != null && poToken.isNotEmpty && !parsed.queryParameters.containsKey('pot')) {
      extras['pot'] = poToken;
    }
    if (cpn != null && cpn.isNotEmpty && !parsed.queryParameters.containsKey('cpn')) {
      extras['cpn'] = cpn;
    }
    if (extras.isEmpty) return rawUrl;
    return appendQueryParams(parsed, extras).toString();
  }

  /// Picks the best direct (non-ciphered) audio format from an InnerTube `/player` payload.
  ///
  /// When [dataSaver] is true, prefers efficient ~50–70 kbps streams (`itag 250`,
  /// `249`, `139`) to cut mobile data usage by ~55% compared to `itag 251`.
  /// When [poToken] or [cpn] are provided, appends them as `&pot=` / `&cpn=` query
  /// parameters so both DASH `<BaseURL>` and loopback chunked requests preserve them.
  @visibleForTesting
  static DirectAudioStream? parsePlayerAudioFormat(
    Map<String, dynamic> payload,
    String clientName,
    String userAgent, {
    bool dataSaver = false,
    String? poToken,
    String? cpn,
    Map<String, String> extraHeaders = const {},
    bool allowHlsOnly = false,
  }) {
    final playability = payload['playabilityStatus'];
    if (playability is Map && playability['status'] != 'OK') {
      return null;
    }
    final streamingData = payload['streamingData'];
    if (streamingData is! Map) return null;
    final hlsManifestUrl = streamingData['hlsManifestUrl']?.toString().trim() ?? '';
    final adaptive = streamingData['adaptiveFormats'];
    final meta = parseVideoDetails(payload);

    Map<String, dynamic>? best;
    int bestScore = -1;

    if (adaptive is List) {
      for (final raw in adaptive) {
        if (raw is! Map) continue;
        final fmt = Map<String, dynamic>.from(raw);
        final url = fmt['url']?.toString() ?? '';
        if (url.isEmpty) continue;
        final mime = fmt['mimeType']?.toString().toLowerCase() ?? '';
        if (!mime.startsWith('audio/')) continue;

        final itag = (fmt['itag'] as num?)?.toInt() ?? 0;
        final bitrate = (fmt['bitrate'] as num?)?.toInt() ?? 0;
        int score;
        if (dataSaver) {
          if (itag == 250) {
            score = 600000;
          } else if (itag == 249) {
            score = 550000;
          } else if (itag == 139) {
            score = 500000;
          } else if (mime.contains('opus') && bitrate > 0 && bitrate <= 90000) {
            score = 450000 - bitrate;
          } else if (itag == 251) {
            score = 300000;
          } else if (itag == 140 || mime.contains('mp4a')) {
            score = 200000;
          } else {
            score = 100000 - bitrate.clamp(0, 99999);
          }
        } else {
          int codecBonus = 0;
          if (itag == 251 || (mime.contains('opus') && bitrate >= 100000)) {
            codecBonus = 500000;
          } else if (itag == 140 || mime.contains('mp4a')) {
            codecBonus = 400000;
          } else if (mime.contains('opus')) {
            codecBonus = 300000;
          }
          score = codecBonus + bitrate;
        }
        if (score > bestScore) {
          bestScore = score;
          best = fmt;
        }
      }
    }

    if (best == null) {
      if (allowHlsOnly && hlsManifestUrl.isNotEmpty) {
        return DirectAudioStream(
          url: hlsManifestUrl,
          userAgent: userAgent,
          streamType: 'HLS',
          bitrate: 160000,
          itag: 0,
          expiresAt: DateTime.now().add(const Duration(hours: 2)),
          clientName: clientName,
          mimeType: 'application/x-mpegurl',
          title: meta?.title ?? '',
          artist: meta?.artist ?? '',
          durationSec: meta?.durationSec ?? 0,
          thumbnailUrl: meta?.thumbnailUrl ?? '',
          hlsManifestUrl: hlsManifestUrl,
          extraHeaders: extraHeaders,
        );
      }
      return null;
    }

    final rawUrl = best['url'].toString();
    final url = _decorateStreamUrl(rawUrl, poToken: poToken, cpn: cpn);
    final itag = (best['itag'] as num?)?.toInt() ?? 0;
    final bitrate = (best['bitrate'] as num?)?.toInt() ?? 160000;
    final mime = best['mimeType']?.toString().toLowerCase() ?? '';
    final parsedUri = Uri.tryParse(rawUrl);
    var contentLength = int.tryParse(best['contentLength']?.toString() ?? '') ?? 0;
    if (contentLength <= 0) {
      contentLength = int.tryParse(parsedUri?.queryParameters['clen'] ?? '') ?? 0;
    }
    final initRangeStart = _parseRangeBound(best['initRange'], 'start');
    final initRangeEnd = _parseRangeBound(best['initRange'], 'end');
    final indexRangeStart = _parseRangeBound(best['indexRange'], 'start');
    final indexRangeEnd = _parseRangeBound(best['indexRange'], 'end');
    final approxDurationMs =
        int.tryParse(best['approxDurationMs']?.toString() ?? '') ??
            ((meta?.durationSec ?? 0) * 1000);
    final audioChannels =
        (best['audioChannels'] as num?)?.toInt() ??
            int.tryParse(best['audioChannels']?.toString() ?? '') ??
            2;
    final audioSampleRate =
        int.tryParse(best['audioSampleRate']?.toString() ?? '') ?? 48000;

    final streamType = mime.contains('opus')
        ? 'OPUS'
        : mime.contains('mp4')
            ? 'AAC'
            : 'AUDIO';

    final now = DateTime.now();
    var expiresAt = now.add(const Duration(hours: 3));
    final expireParam = parsedUri?.queryParameters['expire'];
    if (expireParam != null) {
      final epoch = int.tryParse(expireParam);
      if (epoch != null) {
        final rawExp = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
        final safeExp = rawExp.subtract(const Duration(minutes: 10));
        if (safeExp.isAfter(now)) {
          expiresAt = safeExp;
        }
      }
    }

    return DirectAudioStream(
      url: url,
      userAgent: userAgent,
      streamType: streamType,
      bitrate: bitrate,
      itag: itag,
      expiresAt: expiresAt,
      clientName: clientName,
      mimeType: mime,
      contentLength: contentLength,
      title: meta?.title ?? '',
      artist: meta?.artist ?? '',
      durationSec: meta?.durationSec ?? 0,
      thumbnailUrl: meta?.thumbnailUrl ?? '',
      initRangeStart: initRangeStart,
      initRangeEnd: initRangeEnd,
      indexRangeStart: indexRangeStart,
      indexRangeEnd: indexRangeEnd,
      approxDurationMs: approxDurationMs,
      hlsManifestUrl: hlsManifestUrl,
      audioChannels: audioChannels > 0 ? audioChannels : 2,
      audioSampleRate: audioSampleRate > 0 ? audioSampleRate : 48000,
      extraHeaders: extraHeaders,
    );
  }

  Future<bool> _probeStream(DirectAudioStream candidate) async {
    try {
      final isHls = candidate.streamType == 'HLS' ||
          candidate.url.toLowerCase().contains('.m3u8');
      final probeUri = isHls
          ? Uri.parse(candidate.url)
          : appendRangeQueryParam(Uri.parse(candidate.url), 0, 1023);
      final req = http.Request('GET', probeUri);
      req.headers.addAll(candidate.headers);
      final streamed = await _client.send(req).timeout(probeTimeout);
      final statusOk = streamed.statusCode == 200 || streamed.statusCode == 206;
      final ct = (streamed.headers['content-type'] ?? '').toLowerCase();
      final contentOk = ct.isEmpty ||
          ct.startsWith('audio/') ||
          ct.startsWith('video/') ||
          ct.startsWith('application/octet-stream') ||
          (isHls && (ct.contains('mpegurl') || ct.contains('text/plain')));
      final ok = statusOk && contentOk;
      if (!ok) {
        debugPrint(
            'DirectYouTubeStreamResolver probe ${candidate.clientName} itag=${candidate.itag} HTTP ${streamed.statusCode} ct=$ct');
      }
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      return ok;
    } catch (e) {
      debugPrint('DirectYouTubeStreamResolver probe ${candidate.clientName} error: $e');
      return false;
    }
  }
}
