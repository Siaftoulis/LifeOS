import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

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
  });

  final String url;
  final String userAgent;
  final String streamType;
  final int bitrate;
  final int itag;
  final DateTime expiresAt;
  final String clientName;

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
    this.perClientTimeout = const Duration(seconds: 3),
    this.probeTimeout = const Duration(milliseconds: 2500),
  }) : _client = client ?? http.Client();

  static final DirectYouTubeStreamResolver instance = DirectYouTubeStreamResolver();

  final http.Client _client;
  final Duration perClientTimeout;
  final Duration probeTimeout;

  final Map<String, DirectAudioStream> _cache = {};
  final Map<String, Future<DirectAudioStream?>> _inFlight = {};

  static const _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';

  static const List<_InnerTubeClientSpec> _primaryWave = [
    _InnerTubeClientSpec(
      name: 'VISIONOS',
      version: '0.1',
      userAgent:
          'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      extraClientFields: {
        'deviceMake': 'Apple',
        'deviceModel': 'RealityDevice14,1',
        'osName': 'visionOS',
        'osVersion': '2.3.0',
      },
    ),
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
  ];

  static const List<_InnerTubeClientSpec> _fallbackWave = [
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

  static String _cacheKey(String videoId, bool dataSaver) =>
      '${dataSaver ? "low" : "hi"}:$videoId';

  static bool isYouTubeVideoId(String id) {
    final trimmed = id.trim();
    if (trimmed.length != 11) return false;
    if (trimmed.startsWith('local_') || trimmed.startsWith('phone_')) return false;
    return RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(trimmed);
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

  void evict(String videoId) {
    _cache.remove(_cacheKey(videoId, false));
    _cache.remove(_cacheKey(videoId, true));
  }

  @visibleForTesting
  void clearCache() {
    _cache.clear();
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

  Future<DirectAudioStream?> _queryClient(
    String videoId,
    _InnerTubeClientSpec spec, {
    required bool dataSaver,
  }) async {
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
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) return null;
    return parsePlayerAudioFormat(
      decoded,
      spec.name,
      spec.userAgent,
      dataSaver: dataSaver,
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
    );
  }

  Future<bool> _probeStream(DirectAudioStream candidate) async {
    try {
      final req = http.Request('GET', Uri.parse(candidate.url));
      req.headers['User-Agent'] = candidate.userAgent;
      req.headers['Range'] = 'bytes=0-63';
      final streamed = await _client.send(req).timeout(probeTimeout);
      final ok = streamed.statusCode == 200 || streamed.statusCode == 206;
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      return ok;
    } catch (_) {
      return false;
    }
  }
}
