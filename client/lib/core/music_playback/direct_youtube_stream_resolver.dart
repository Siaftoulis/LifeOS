import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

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

  Map<String, String> get headers => {'User-Agent': userAgent};
}

class _InnerTubeClientSpec {
  const _InnerTubeClientSpec({
    required this.name,
    required this.clientId,
    required this.version,
    required this.userAgent,
    this.extraClientFields = const {},
  });

  final String name;
  final String clientId;
  final String version;
  final String userAgent;
  final Map<String, dynamic> extraClientFields;
}

/// Resolves playable YouTube audio stream URLs directly on Android/Desktop
/// via InnerTube `/player` using the device's own IP, attaching fresh
/// `visitorData` (from `sw.js_data`) + `X-YouTube-Client-Name` headers to avoid
/// false `LOGIN_REQUIRED` bot checks on mobile networks, and validating each
/// candidate with a tiny native `&range=0-1023` probe so 403/bot-gated URLs
/// fall back cleanly to the host daemon proxy.
class DirectYouTubeStreamResolver {
  DirectYouTubeStreamResolver({
    http.Client? client,
    this.perClientTimeout = const Duration(milliseconds: 4000),
    this.probeTimeout = const Duration(milliseconds: 3000),
    this.enableVisitorData = true,
  }) : _client = client ?? http.Client();

  static final DirectYouTubeStreamResolver instance = DirectYouTubeStreamResolver();

  final http.Client _client;
  final Duration perClientTimeout;
  final Duration probeTimeout;
  final bool enableVisitorData;

  final Map<String, DirectAudioStream> _cache = {};
  final Map<String, DirectVideoMetadata> _metadataCache = {};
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

  // Primary wave prioritizes ANDROID_VR first (unciphered, no PO token, clean
  // mid-stream byte-range seeks with full DASH initRange/indexRange), with IOS
  // and ANDROID raced alongside as instant fallback when ANDROID_VR is blocked.
  static const List<_InnerTubeClientSpec> _primaryWave = [
    _InnerTubeClientSpec(
      name: 'ANDROID_VR',
      clientId: '28',
      version: '1.61.48',
      userAgent:
          'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
      extraClientFields: {
        'androidSdkVersion': 32,
        'deviceMake': 'Oculus',
        'deviceModel': 'Quest 3',
      },
    ),
    _InnerTubeClientSpec(
      name: 'IOS',
      clientId: '5',
      version: '20.10.4',
      userAgent:
          'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      extraClientFields: {
        'deviceMake': 'Apple',
        'deviceModel': 'iPhone16,2',
        'osName': 'iPhone',
        'osVersion': '18.3.2.22D82',
      },
    ),
    _InnerTubeClientSpec(
      name: 'ANDROID',
      clientId: '3',
      version: '20.10.38',
      userAgent:
          'com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip',
      extraClientFields: {
        'androidSdkVersion': 34,
      },
    ),
  ];

  // Fallback wave tries a newer IOS client version when the primary wave
  // cannot produce a playable stream candidate.
  static const List<_InnerTubeClientSpec> _fallbackWave = [
    _InnerTubeClientSpec(
      name: 'IOS',
      clientId: '5',
      version: '21.03.3',
      userAgent:
          'com.google.ios.youtube/21.03.3 (iPhone17,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      extraClientFields: {
        'deviceMake': 'Apple',
        'deviceModel': 'iPhone17,2',
        'osName': 'iPhone',
        'osVersion': '18.3.2.22D82',
      },
    ),
  ];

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

  void evict(String videoId) {
    _cache.remove(_cacheKey(videoId, false));
    _cache.remove(_cacheKey(videoId, true));
  }

  /// Evicts any cached stream for [videoId] and resolves a fresh direct stream.
  Future<DirectAudioStream?> invalidateAndResolve(
    String videoId, {
    bool dataSaver = false,
  }) async {
    evict(videoId);
    _inFlight.remove(_cacheKey(videoId, dataSaver));
    return resolve(videoId, dataSaver: dataSaver);
  }

  @visibleForTesting
  void clearCache() {
    _cache.clear();
    _metadataCache.clear();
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
  }) async {
    if (kIsWeb || !isYouTubeVideoId(videoId)) return null;
    final key = _cacheKey(videoId, dataSaver);
    final cached = getCached(videoId, dataSaver: dataSaver);
    if (cached != null) return cached;

    final running = _inFlight[key];
    if (running != null) return running;

    final future = _resolveInternal(videoId, dataSaver: dataSaver);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    }
  }

  Future<DirectAudioStream?> _resolveWave(
    String videoId,
    List<_InnerTubeClientSpec> wave, {
    required bool dataSaver,
    String? visitorData,
  }) {
    final completer = Completer<DirectAudioStream?>();
    int remaining = wave.length;
    bool primaryDone = false;
    DirectAudioStream? bestFallback;
    int bestFallbackIdx = wave.length;
    Timer? graceTimer;

    void completeWith(DirectAudioStream? result) {
      graceTimer?.cancel();
      graceTimer = null;
      if (!completer.isCompleted) {
        completer.complete(result);
      }
    }

    for (var i = 0; i < wave.length; i++) {
      final idx = i;
      final spec = wave[idx];
      () async {
        try {
          final candidate = await _queryClient(
            videoId,
            spec,
            dataSaver: dataSaver,
            visitorData: visitorData,
          );
          if (candidate != null && !completer.isCompleted) {
            final ok = await _probeStream(candidate);
            if (ok && !completer.isCompleted) {
              if (idx == 0) {
                debugPrint(
                    'DirectYouTubeStreamResolver: resolved $videoId via ${spec.name} (itag=${candidate.itag}, ${candidate.streamType}, clen=${candidate.contentLength}, dash=${candidate.hasDashRanges}, low=$dataSaver)');
                completeWith(candidate);
                return;
              }
              if (idx < bestFallbackIdx) {
                bestFallback = candidate;
                bestFallbackIdx = idx;
              }
              if (primaryDone) {
                debugPrint(
                    'DirectYouTubeStreamResolver: resolved $videoId via ${spec.name} (itag=${candidate.itag}, ${candidate.streamType}, clen=${candidate.contentLength}, dash=${candidate.hasDashRanges}, low=$dataSaver)');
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

  Future<DirectAudioStream?> _resolveInternal(
    String videoId, {
    required bool dataSaver,
  }) async {
    final key = _cacheKey(videoId, dataSaver);
    final visitor = await _getVisitorData();
    for (final wave in const [_primaryWave, _fallbackWave]) {
      final winner = await _resolveWave(
        videoId,
        wave,
        dataSaver: dataSaver,
        visitorData: visitor,
      );
      if (winner != null) {
        if (_cache.length >= 120) {
          _cache.remove(_cache.keys.first);
        }
        _cache[key] = winner;
        return winner;
      }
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
  }) async {
    final clientMap = <String, dynamic>{
      'clientName': spec.name,
      'clientVersion': spec.version,
      'hl': 'en',
      'gl': 'GR',
      if (visitorData != null && visitorData.isNotEmpty) 'visitorData': visitorData,
      ...spec.extraClientFields,
    };

    final body = jsonEncode({
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      'context': {'client': clientMap},
    });

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'User-Agent': spec.userAgent,
      'X-YouTube-Client-Name': spec.clientId,
      'X-YouTube-Client-Version': spec.version,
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

  Future<DirectAudioStream?> _queryClient(
    String videoId,
    _InnerTubeClientSpec spec, {
    required bool dataSaver,
    String? visitorData,
  }) async {
    final decoded = await _fetchPlayerPayload(videoId, spec, visitorData: visitorData);
    if (decoded == null) return null;
    // Always retain videoDetails metadata so placeholder tracks self-heal even
    // if googlevideo.com stream probing fails and falls back to the server.
    _rememberMetadata(videoId, parseVideoDetails(decoded));
    final ps = decoded['playabilityStatus'];
    if (ps is Map && ps['status'] != 'OK') {
      debugPrint(
          'DirectYouTubeStreamResolver ${spec.name} $videoId status=${ps['status']} reason=${ps['reason']}');
    }
    return parsePlayerAudioFormat(
      decoded,
      spec.name,
      spec.userAgent,
      dataSaver: dataSaver,
    );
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

  /// Picks the best direct (non-ciphered) audio format from an InnerTube `/player` payload.
  ///
  /// When [dataSaver] is true, prefers efficient ~50–70 kbps streams (`itag 250`,
  /// `249`, `139`) to cut mobile data usage by ~55% compared to `itag 251`.
  @visibleForTesting
  static DirectAudioStream? parsePlayerAudioFormat(
    Map<String, dynamic> payload,
    String clientName,
    String userAgent, {
    bool dataSaver = false,
  }) {
    final playability = payload['playabilityStatus'];
    if (playability is Map && playability['status'] != 'OK') {
      return null;
    }
    final streamingData = payload['streamingData'];
    if (streamingData is! Map) return null;
    final hlsManifestUrl = streamingData['hlsManifestUrl']?.toString().trim() ?? '';
    final adaptive = streamingData['adaptiveFormats'];
    if (adaptive is! List) return null;

    final meta = parseVideoDetails(payload);

    Map<String, dynamic>? best;
    int bestScore = -1;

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

    if (best == null) return null;
    final url = best['url'].toString();
    final itag = (best['itag'] as num?)?.toInt() ?? 0;
    final bitrate = (best['bitrate'] as num?)?.toInt() ?? 160000;
    final mime = best['mimeType']?.toString().toLowerCase() ?? '';
    final parsedUri = Uri.tryParse(url);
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
    );
  }

  Future<bool> _probeStream(DirectAudioStream candidate) async {
    try {
      final probeUri = appendRangeQueryParam(Uri.parse(candidate.url), 0, 1023);
      final req = http.Request('GET', probeUri);
      req.headers['User-Agent'] = candidate.userAgent;
      final streamed = await _client.send(req).timeout(probeTimeout);
      final statusOk = streamed.statusCode == 200 || streamed.statusCode == 206;
      final ct = (streamed.headers['content-type'] ?? '').toLowerCase();
      final contentOk = ct.isEmpty ||
          ct.startsWith('audio/') ||
          ct.startsWith('video/') ||
          ct.startsWith('application/octet-stream');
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
