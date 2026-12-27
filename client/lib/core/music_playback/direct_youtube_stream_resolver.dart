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
    this.title = '',
    this.artist = '',
    this.durationSec = 0,
    this.thumbnailUrl = '',
  });

  final String url;
  final String userAgent;
  final String streamType;
  final int bitrate;
  final int itag;
  final DateTime expiresAt;
  final String clientName;
  final String title;
  final String artist;
  final int durationSec;
  final String thumbnailUrl;

  bool get isExpired => DateTime.now().isAfter(expiresAt);

  Map<String, String> get headers => {'User-Agent': userAgent};
}

class _InnerTubeClientSpec {
  const _InnerTubeClientSpec({
    required this.name,
    required this.version,
    required this.userAgent,
    this.extraClientFields = const {},
  });

  final String name;
  final String version;
  final String userAgent;
  final Map<String, dynamic> extraClientFields;
}

/// Resolves playable YouTube audio stream URLs directly on Android/Desktop
/// via InnerTube `/player` using the device's own IP (~0.3–1.2s cold start),
/// validating each candidate with a tiny byte-range probe so 403/bot-gated URLs
/// never stall playback and fall back cleanly to the host daemon proxy.
class DirectYouTubeStreamResolver {
  DirectYouTubeStreamResolver({
    http.Client? client,
    this.perClientTimeout = const Duration(milliseconds: 2500),
    this.probeTimeout = const Duration(milliseconds: 1800),
  }) : _client = client ?? http.Client();

  static final DirectYouTubeStreamResolver instance = DirectYouTubeStreamResolver();

  final http.Client _client;
  final Duration perClientTimeout;
  final Duration probeTimeout;

  final Map<String, DirectAudioStream> _cache = {};
  final Map<String, DirectVideoMetadata> _metadataCache = {};
  final Map<String, Future<DirectAudioStream?>> _inFlight = {};

  static const _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';

  // Primary wave prioritizes IOS + ANDROID which return full videoDetails and
  // direct non-ciphered audio formats without triggering VISIONOS/ANDROID_VR
  // bot checks on music videos.
  static const List<_InnerTubeClientSpec> _primaryWave = [
    _InnerTubeClientSpec(
      name: 'IOS',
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
      version: '20.10.38',
      userAgent:
          'com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip',
      extraClientFields: {
        'androidSdkVersion': 34,
      },
    ),
  ];

  // Fallback wave tries ANDROID_VR and a newer IOS client version when the
  // primary wave cannot produce a playable stream candidate.
  static const List<_InnerTubeClientSpec> _fallbackWave = [
    _InnerTubeClientSpec(
      name: 'ANDROID_VR',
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

  @visibleForTesting
  void clearCache() {
    _cache.clear();
    _metadataCache.clear();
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
    for (final spec in _primaryWave) {
      try {
        final payload = await _fetchPlayerPayload(videoId, spec);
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
      _inFlight.remove(key);
    }
  }

  Future<DirectAudioStream?> _resolveWave(
    String videoId,
    List<_InnerTubeClientSpec> wave, {
    required bool dataSaver,
  }) {
    final completer = Completer<DirectAudioStream?>();
    int remaining = wave.length;

    for (final spec in wave) {
      () async {
        try {
          final candidate = await _queryClient(videoId, spec, dataSaver: dataSaver);
          if (candidate != null && !completer.isCompleted) {
            final ok = await _probeStream(candidate);
            if (ok && !completer.isCompleted) {
              debugPrint(
                  'DirectYouTubeStreamResolver: resolved $videoId via ${spec.name} (itag=${candidate.itag}, ${candidate.streamType}, low=$dataSaver)');
              completer.complete(candidate);
              return;
            }
          }
        } catch (e) {
          debugPrint('DirectYouTubeStreamResolver ${spec.name} note: $e');
        } finally {
          remaining--;
          if (remaining == 0 && !completer.isCompleted) {
            completer.complete(null);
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
    for (final wave in const [_primaryWave, _fallbackWave]) {
      final winner = await _resolveWave(videoId, wave, dataSaver: dataSaver);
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

  Future<Map<String, dynamic>?> _fetchPlayerPayload(
    String videoId,
    _InnerTubeClientSpec spec,
  ) async {
    final body = jsonEncode({
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      'context': {
        'client': {
          'clientName': spec.name,
          'clientVersion': spec.version,
          'hl': 'en',
          'gl': 'GR',
          ...spec.extraClientFields,
        },
      },
    });

    final resp = await _client
        .post(
          Uri.parse(_playerEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': spec.userAgent,
          },
          body: body,
        )
        .timeout(perClientTimeout);

    if (resp.statusCode != 200) return null;
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;
    return decoded;
  }

  Future<DirectAudioStream?> _queryClient(
    String videoId,
    _InnerTubeClientSpec spec, {
    required bool dataSaver,
  }) async {
    final decoded = await _fetchPlayerPayload(videoId, spec);
    if (decoded == null) return null;
    // Always retain videoDetails metadata so placeholder tracks self-heal even
    // if googlevideo.com stream probing fails and falls back to the server.
    _rememberMetadata(videoId, parseVideoDetails(decoded));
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
    final streamType = mime.contains('opus')
        ? 'OPUS'
        : mime.contains('mp4')
            ? 'AAC'
            : 'AUDIO';

    final now = DateTime.now();
    var expiresAt = now.add(const Duration(hours: 3));
    final expireParam = Uri.tryParse(url)?.queryParameters['expire'];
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
      title: meta?.title ?? '',
      artist: meta?.artist ?? '',
      durationSec: meta?.durationSec ?? 0,
      thumbnailUrl: meta?.thumbnailUrl ?? '',
    );
  }

  Future<bool> _probeStream(DirectAudioStream candidate) async {
    try {
      final req = http.Request('GET', Uri.parse(candidate.url));
      req.headers['User-Agent'] = candidate.userAgent;
      req.headers['Range'] = 'bytes=0-1023';
      final streamed = await _client.send(req).timeout(probeTimeout);
      final ok = streamed.statusCode == 200 || streamed.statusCode == 206;
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      return ok;
    } catch (_) {
      return false;
    }
  }
}
