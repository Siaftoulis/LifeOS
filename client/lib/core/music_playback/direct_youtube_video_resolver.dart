import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'direct_chunked_stream_proxy.dart';
import 'direct_youtube_stream_resolver.dart';
import 'po_token_manager.dart';

/// A single adaptive video or audio representation extracted from InnerTube.
class AdaptiveDashTrack {
  const AdaptiveDashTrack({
    required this.url,
    required this.mimeType,
    required this.codecs,
    required this.itag,
    required this.bitrate,
    required this.initRangeStart,
    required this.initRangeEnd,
    required this.indexRangeStart,
    required this.indexRangeEnd,
    this.width = 0,
    this.height = 0,
    this.sampleRate = 48000,
    this.channels = 2,
    this.approxDurationMs = 0,
  });

  final String url;
  final String mimeType;
  final String codecs;
  final int itag;
  final int bitrate;
  final int initRangeStart;
  final int initRangeEnd;
  final int indexRangeStart;
  final int indexRangeEnd;
  final int width;
  final int height;
  final int sampleRate;
  final int channels;
  final int approxDurationMs;

  bool get hasValidRanges =>
      initRangeStart >= 0 &&
      initRangeEnd >= initRangeStart &&
      indexRangeStart >= 0 &&
      indexRangeEnd >= indexRangeStart;
}

/// Verified direct playable YouTube video stream (HLS, progressive MP4, or
/// static DASH `.mpd` manifest pointing directly to `googlevideo.com`).
class DirectVideoStream {
  const DirectVideoStream({
    required this.url,
    required this.headers,
    required this.expiresAt,
    required this.clientName,
    this.isLive = false,
    this.isHls = false,
    this.isDashMpd = false,
    this.qualityLabel = '',
    this.title = '',
    this.uploader = '',
    this.durationSec = 0,
  });

  final String url;
  final Map<String, String> headers;
  final DateTime expiresAt;
  final String clientName;
  final bool isLive;
  final bool isHls;
  final bool isDashMpd;
  final String qualityLabel;
  final String title;
  final String uploader;
  final int durationSec;

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class _VideoClientSpec {
  const _VideoClientSpec({
    required this.name,
    required this.clientId,
    required this.version,
    required this.userAgent,
    this.extraClientFields = const {},
    this.extraHeaders = const {},
    this.requiresPoToken = false,
    this.allowHlsOnly = false,
  });

  final String name;
  final String clientId;
  final String version;
  final String userAgent;
  final Map<String, dynamic> extraClientFields;
  final Map<String, String> extraHeaders;
  final bool requiresPoToken;
  final bool allowHlsOnly;
}

class _ParsedVideoCandidate {
  const _ParsedVideoCandidate({
    required this.url,
    required this.probeUrl,
    required this.headers,
    required this.expiresAt,
    required this.clientName,
    required this.isLive,
    required this.isHls,
    this.isDashMpd = false,
    this.qualityLabel = '',
    this.title = '',
    this.uploader = '',
    this.durationSec = 0,
    this.videoDash,
    this.audioDash,
  });

  final String url;
  final String probeUrl;
  final Map<String, String> headers;
  final DateTime expiresAt;
  final String clientName;
  final bool isLive;
  final bool isHls;
  final bool isDashMpd;
  final String qualityLabel;
  final String title;
  final String uploader;
  final int durationSec;
  final AdaptiveDashTrack? videoDash;
  final AdaptiveDashTrack? audioDash;
}

/// Resolves YouTube **video** streams directly on the device using InnerTube
/// (`VISIONOS` 1.02 zero-PO fast path, `WEB_SAFARI` HLS `.m3u8`, and `MWEB`
/// with BotGuard PO Tokens from [PoTokenManager]).
///
/// Format priority:
/// 1. Native HLS `.m3u8` master playlist (1080p/720p/480p H.264/AAC, seekable).
/// 2. Progressive muxed MP4 (`formats[]`, `avc1` preferred, no cipher needed).
/// 3. Static two-AdaptationSet DASH `.mpd` manifest (`video/mp4` + `audio/mp4`)
///    served from `DirectChunkedStreamProxy` with `<BaseURL>` pointing directly
///    to `googlevideo.com` (zero video bytes proxied through Dart).
class DirectYouTubeVideoResolver {
  DirectYouTubeVideoResolver({
    http.Client? client,
    PoTokenManager? poTokenManager,
  })  : _client = client ?? http.Client(),
        _poTokenManager = poTokenManager ?? PoTokenManager.instance;

  static final DirectYouTubeVideoResolver instance = DirectYouTubeVideoResolver();

  static const _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';

  static const List<_VideoClientSpec> _clients = [
    _VideoClientSpec(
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
    ),
    _VideoClientSpec(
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
    ),
    _VideoClientSpec(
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
    ),
  ];

  final http.Client _client;
  final PoTokenManager _poTokenManager;
  final Map<String, DirectVideoStream> _cache = {};

  static String _xmlEscape(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static bool _isTrustedGoogleVideoUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'https') return false;
    final host = uri.host.toLowerCase();
    return host == 'googlevideo.com' ||
        host.endsWith('.googlevideo.com') ||
        host == 'youtube.com' ||
        host.endsWith('.youtube.com');
  }

  /// Builds a static two-`<AdaptationSet>` MPEG-DASH `.mpd` manifest combining
  /// adaptive video + audio `googlevideo.com` URLs without proxying media bytes.
  @visibleForTesting
  static String buildVideoDashMpdXml({
    required AdaptiveDashTrack video,
    required AdaptiveDashTrack audio,
  }) {
    final durMs = video.approxDurationMs > 0
        ? video.approxDurationMs
        : audio.approxDurationMs;
    final durAttr = durMs > 0
        ? ' mediaPresentationDuration="PT${(durMs / 1000.0).toStringAsFixed(3)}S"'
        : '';
    final vMime = _xmlEscape(video.mimeType);
    final vCodecs = _xmlEscape(video.codecs);
    final vUrl = _xmlEscape(video.url);
    final aMime = _xmlEscape(audio.mimeType);
    final aCodecs = _xmlEscape(audio.codecs);
    final aUrl = _xmlEscape(audio.url);
    final vDims = (video.width > 0 && video.height > 0)
        ? ' width="${video.width}" height="${video.height}"'
        : '';

    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" '
        'profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" '
        'minBufferTime="PT1.5S"$durAttr>\n'
        '  <Period id="0">\n'
        '    <AdaptationSet id="0" contentType="video" mimeType="$vMime" subsegmentAlignment="true">\n'
        '      <Representation id="${video.itag}" mimeType="$vMime" codecs="$vCodecs" '
        'bandwidth="${video.bitrate > 0 ? video.bitrate : 1200000}"$vDims>\n'
        '        <BaseURL>$vUrl</BaseURL>\n'
        '        <SegmentBase indexRange="${video.indexRangeStart}-${video.indexRangeEnd}">\n'
        '          <Initialization range="${video.initRangeStart}-${video.initRangeEnd}"/>\n'
        '        </SegmentBase>\n'
        '      </Representation>\n'
        '    </AdaptationSet>\n'
        '    <AdaptationSet id="1" contentType="audio" mimeType="$aMime" subsegmentAlignment="true">\n'
        '      <Representation id="${audio.itag}" mimeType="$aMime" codecs="$aCodecs" '
        'bandwidth="${audio.bitrate > 0 ? audio.bitrate : 128000}" '
        'audioSamplingRate="${audio.sampleRate > 0 ? audio.sampleRate : 48000}">\n'
        '        <AudioChannelConfiguration schemeIdUri="urn:mpeg:dash:23003:3:audio_channel_configuration:2011" value="${audio.channels > 0 ? audio.channels : 2}"/>\n'
        '        <BaseURL>$aUrl</BaseURL>\n'
        '        <SegmentBase indexRange="${audio.indexRangeStart}-${audio.indexRangeEnd}">\n'
        '          <Initialization range="${audio.initRangeStart}-${audio.initRangeEnd}"/>\n'
        '        </SegmentBase>\n'
        '      </Representation>\n'
        '    </AdaptationSet>\n'
        '  </Period>\n'
        '</MPD>\n';
  }

  static String _extractMimeBase(String full) =>
      full.split(';').first.trim().toLowerCase();

  static String _extractCodecs(String full, {required bool isVideo}) {
    final m = RegExp(r'codecs="([^"]+)"', caseSensitive: false).firstMatch(full);
    if (m != null && m.group(1)!.trim().isNotEmpty) {
      return m.group(1)!.trim();
    }
    return isVideo ? 'avc1.4d401f' : 'mp4a.40.2';
  }

  static int? _parseRangeField(dynamic obj, String key) {
    if (obj is! Map) return null;
    return int.tryParse(obj[key]?.toString() ?? '');
  }

  static DateTime _parseExpiresAt(String url) {
    final expRaw = Uri.tryParse(url)?.queryParameters['expire'];
    final expSec = int.tryParse(expRaw ?? '');
    if (expSec != null && expSec > 0) {
      return DateTime.fromMillisecondsSinceEpoch(expSec * 1000, isUtc: true)
          .subtract(const Duration(minutes: 5));
    }
    return DateTime.now().toUtc().add(const Duration(hours: 2));
  }

  static _ParsedVideoCandidate? _parsePayload(
    Map<String, dynamic> payload,
    _VideoClientSpec spec, {
    String? poToken,
    String? cpn,
  }) {
    final playability = payload['playabilityStatus'];
    if (playability is Map) {
      final status = playability['status']?.toString().toUpperCase() ?? '';
      if (status.isNotEmpty && status != 'OK') return null;
    }

    final sd = payload['streamingData'];
    if (sd is! Map) return null;

    final details = payload['videoDetails'];
    final isLive = details is Map && details['isLive'] == true;
    final title = details is Map ? (details['title']?.toString().trim() ?? '') : '';
    final uploader =
        details is Map ? (details['author']?.toString().trim() ?? '') : '';
    final durationSec = details is Map
        ? (int.tryParse(details['lengthSeconds']?.toString() ?? '') ?? 0)
        : 0;

    final headers = <String, String>{
      'User-Agent': spec.userAgent,
      ...spec.extraHeaders,
    };

    Map<String, String> extras() => {
          if (poToken != null && poToken.isNotEmpty) 'pot': poToken,
          if (cpn != null && cpn.isNotEmpty) 'cpn': cpn,
        };

    String decorateUrl(String raw) {
      final uri = Uri.tryParse(raw.trim());
      if (uri == null) return raw.trim();
      final e = extras();
      if (e.isEmpty) return uri.toString();
      return DirectYouTubeStreamResolver.appendQueryParams(uri, e).toString();
    }

    // 1. Prefer HLS master manifest (.m3u8) — adaptive H.264/AAC, natively seekable.
    final rawHls = sd['hlsManifestUrl']?.toString().trim() ?? '';
    if (rawHls.isNotEmpty && _isTrustedGoogleVideoUrl(rawHls)) {
      final hlsUrl = decorateUrl(rawHls);
      return _ParsedVideoCandidate(
        url: hlsUrl,
        probeUrl: hlsUrl,
        headers: headers,
        expiresAt: _parseExpiresAt(hlsUrl),
        clientName: spec.name,
        isLive: isLive,
        isHls: true,
        qualityLabel: isLive ? 'LIVE HLS' : 'HLS',
        title: title,
        uploader: uploader,
        durationSec: durationSec,
      );
    }

    if (spec.allowHlsOnly || isLive) return null;

    // 2. Progressive muxed MP4 (`formats[]`, direct URL without signatureCipher).
    final formats = sd['formats'];
    if (formats is List) {
      Map<String, dynamic>? bestMuxed;
      var bestScore = -1;
      for (final item in formats) {
        if (item is! Map) continue;
        final rawUrl = item['url']?.toString().trim() ?? '';
        if (rawUrl.isEmpty || item['signatureCipher'] != null) continue;
        if (!_isTrustedGoogleVideoUrl(rawUrl)) continue;
        final mime = item['mimeType']?.toString().toLowerCase() ?? '';
        if (!mime.startsWith('video/mp4')) continue;
        final height = (item['height'] as num?)?.toInt() ?? 0;
        final isAvc = mime.contains('avc1');
        // Prefer 720p H.264 > 480p > 360p (avoiding giant unbuffered 4K progressive).
        final heightScore = height >= 720 && height <= 1080
            ? 300
            : (height >= 480 ? 200 : (height >= 360 ? 100 : 50));
        final score = heightScore + (isAvc ? 50 : 0);
        if (score > bestScore) {
          bestScore = score;
          bestMuxed = Map<String, dynamic>.from(item);
        }
      }
      if (bestMuxed != null) {
        final mp4Url = decorateUrl(bestMuxed['url']!.toString());
        final h = (bestMuxed['height'] as num?)?.toInt() ?? 0;
        return _ParsedVideoCandidate(
          url: mp4Url,
          probeUrl: mp4Url,
          headers: headers,
          expiresAt: _parseExpiresAt(mp4Url),
          clientName: spec.name,
          isLive: false,
          isHls: false,
          qualityLabel: h > 0 ? '${h}p MP4' : 'MP4',
          title: title,
          uploader: uploader,
          durationSec: durationSec,
        );
      }
    }

    // 3. Adaptive DASH H.264 video/mp4 + AAC audio/mp4 (zero proxying via static .mpd).
    final adaptive = sd['adaptiveFormats'];
    if (adaptive is List) {
      AdaptiveDashTrack? bestVideo;
      var bestVideoScore = -1;
      AdaptiveDashTrack? bestAudio;
      var bestAudioBitrate = -1;

      for (final item in adaptive) {
        if (item is! Map) continue;
        final rawUrl = item['url']?.toString().trim() ?? '';
        if (rawUrl.isEmpty || item['signatureCipher'] != null) continue;
        if (!_isTrustedGoogleVideoUrl(rawUrl)) continue;
        final fullMime = item['mimeType']?.toString() ?? '';
        final baseMime = _extractMimeBase(fullMime);
        final initStart = _parseRangeField(item['initRange'], 'start') ?? -1;
        final initEnd = _parseRangeField(item['initRange'], 'end') ?? -1;
        final idxStart = _parseRangeField(item['indexRange'], 'start') ?? -1;
        final idxEnd = _parseRangeField(item['indexRange'], 'end') ?? -1;
        if (initStart < 0 || initEnd < initStart || idxStart < 0 || idxEnd < idxStart) {
          continue;
        }
        final itag = (item['itag'] as num?)?.toInt() ?? 0;
        final bitrate = (item['bitrate'] as num?)?.toInt() ?? 0;
        final approxMs = int.tryParse(item['approxDurationMs']?.toString() ?? '') ??
            (durationSec * 1000);

        if (baseMime == 'video/mp4' && fullMime.toLowerCase().contains('avc1')) {
          final h = (item['height'] as num?)?.toInt() ?? 0;
          final w = (item['width'] as num?)?.toInt() ?? 0;
          if (h > 1080 || h <= 0) continue;
          final score = (h >= 720 ? 1000 + h : h) + (bitrate ~/ 10000);
          if (score > bestVideoScore) {
            bestVideoScore = score;
            bestVideo = AdaptiveDashTrack(
              url: decorateUrl(rawUrl),
              mimeType: baseMime,
              codecs: _extractCodecs(fullMime, isVideo: true),
              itag: itag,
              bitrate: bitrate,
              initRangeStart: initStart,
              initRangeEnd: initEnd,
              indexRangeStart: idxStart,
              indexRangeEnd: idxEnd,
              width: w,
              height: h,
              approxDurationMs: approxMs,
            );
          }
        } else if (baseMime == 'audio/mp4') {
          if (bitrate > bestAudioBitrate) {
            bestAudioBitrate = bitrate;
            bestAudio = AdaptiveDashTrack(
              url: decorateUrl(rawUrl),
              mimeType: baseMime,
              codecs: _extractCodecs(fullMime, isVideo: false),
              itag: itag,
              bitrate: bitrate,
              initRangeStart: initStart,
              initRangeEnd: initEnd,
              indexRangeStart: idxStart,
              indexRangeEnd: idxEnd,
              sampleRate:
                  int.tryParse(item['audioSampleRate']?.toString() ?? '') ?? 48000,
              channels: (item['audioChannels'] as num?)?.toInt() ?? 2,
              approxDurationMs: approxMs,
            );
          }
        }
      }

      if (bestVideo != null && bestAudio != null) {
        return _ParsedVideoCandidate(
          url: '',
          probeUrl: bestVideo.url,
          headers: headers,
          expiresAt: _parseExpiresAt(bestVideo.url),
          clientName: spec.name,
          isLive: false,
          isHls: false,
          isDashMpd: true,
          qualityLabel: '${bestVideo.height}p DASH',
          title: title,
          uploader: uploader,
          durationSec: durationSec,
          videoDash: bestVideo,
          audioDash: bestAudio,
        );
      }
    }

    return null;
  }

  /// Exposed for deterministic unit testing of format selection & PO token decoration.
  @visibleForTesting
  static ({
    String url,
    bool isHls,
    bool isDashMpd,
    String qualityLabel,
    AdaptiveDashTrack? videoDash,
    AdaptiveDashTrack? audioDash,
  })? parseForTest(
    Map<String, dynamic> payload, {
    String clientName = 'VISIONOS',
    String? poToken,
    String? cpn,
  }) {
    final spec = _clients.firstWhere(
      (c) => c.name == clientName,
      orElse: () => _clients.first,
    );
    final parsed = _parsePayload(payload, spec, poToken: poToken, cpn: cpn);
    if (parsed == null) return null;
    return (
      url: parsed.url,
      isHls: parsed.isHls,
      isDashMpd: parsed.isDashMpd,
      qualityLabel: parsed.qualityLabel,
      videoDash: parsed.videoDash,
      audioDash: parsed.audioDash,
    );
  }

  void evict(String videoId) {
    _cache.remove(videoId.trim());
  }

  Future<DirectVideoStream?> _fetchAndParse(
    String videoId,
    _VideoClientSpec spec, {
    required bool forcePoRefresh,
  }) async {
    PoTokenResult? po;
    if (spec.requiresPoToken) {
      po = await _poTokenManager.getToken(
        videoId: videoId,
        forceRefresh: forcePoRefresh,
        isForegroundActivity: _poTokenManager.isForegroundActivity,
      );
    }

    final apiClientName = spec.name == 'WEB_SAFARI' ? 'WEB' : spec.name;
    final clientMap = <String, dynamic>{
      'clientName': apiClientName,
      'clientVersion': spec.version,
      'hl': 'en',
      'gl': 'US',
      ...spec.extraClientFields,
      if (po != null && po.visitorData.isNotEmpty) 'visitorData': po.visitorData,
    };

    final body = jsonEncode({
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      'context': {'client': clientMap},
      if (po != null && po.poToken.isNotEmpty)
        'serviceIntegrityDimensions': {'poToken': po.poToken},
    });

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'User-Agent': spec.userAgent,
      'X-YouTube-Client-Name': spec.clientId,
      'X-YouTube-Client-Version': spec.version,
      ...spec.extraHeaders,
      if (po != null && po.visitorData.isNotEmpty)
        'X-Goog-Visitor-Id': po.visitorData,
    };

    final resp = await _client
        .post(Uri.parse(_playerEndpoint), headers: headers, body: body)
        .timeout(const Duration(seconds: 5));
    if (resp.statusCode != 200) return null;

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;

    final cpn = DirectYouTubeStreamResolver.generateCpn();
    final candidate = _parsePayload(
      decoded,
      spec,
      poToken: spec.requiresPoToken ? po?.poToken : null,
      cpn: cpn,
    );
    if (candidate == null) return null;

    final ok = await _probe(candidate);
    if (!ok) return null;

    var finalUrl = candidate.url;
    if (candidate.isDashMpd &&
        candidate.videoDash != null &&
        candidate.audioDash != null) {
      final xml = buildVideoDashMpdXml(
        video: candidate.videoDash!,
        audio: candidate.audioDash!,
      );
      final mpdUrl = await DirectChunkedStreamProxy.instance
          .registerVideoDashMpdXml(xml: xml, expiresAt: candidate.expiresAt);
      if (mpdUrl == null || mpdUrl.isEmpty) return null;
      finalUrl = mpdUrl;
    }

    return DirectVideoStream(
      url: finalUrl,
      headers: candidate.headers,
      expiresAt: candidate.expiresAt,
      clientName: candidate.clientName,
      isLive: candidate.isLive,
      isHls: candidate.isHls,
      isDashMpd: candidate.isDashMpd,
      qualityLabel: candidate.qualityLabel,
      title: candidate.title,
      uploader: candidate.uploader,
      durationSec: candidate.durationSec,
    );
  }

  Future<bool> _probe(_ParsedVideoCandidate candidate) async {
    try {
      final uri = Uri.parse(candidate.probeUrl);
      final probeHeaders = <String, String>{
        ...candidate.headers,
        if (!candidate.isHls) 'Range': 'bytes=0-1023',
      };
      final resp = await _client
          .get(uri, headers: probeHeaders)
          .timeout(const Duration(seconds: 3));
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        return false;
      }
      final ct = resp.headers['content-type']?.toLowerCase() ?? '';
      if (ct.contains('text/html')) return false;
      if (candidate.isHls) {
        final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
        return body.contains('#EXTM3U') || ct.contains('mpegurl');
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Resolves a verified direct playable YouTube video URL on the device, or
  /// returns `null` so the caller falls back cleanly to the server daemon.
  Future<DirectVideoStream?> resolve(
    String videoId, {
    bool forceRefresh = false,
  }) async {
    final cleanId = videoId.trim();
    if (kIsWeb || !DirectYouTubeStreamResolver.isYouTubeVideoId(cleanId)) {
      return null;
    }
    if (!forceRefresh) {
      final cached = _cache[cleanId];
      if (cached != null && !cached.isExpired) return cached;
      _cache.remove(cleanId);
    } else {
      _cache.remove(cleanId);
    }

    for (final spec in _clients) {
      try {
        final resolved = await _fetchAndParse(
          cleanId,
          spec,
          forcePoRefresh: forceRefresh,
        );
        if (resolved != null && resolved.url.isNotEmpty) {
          if (_cache.length >= 32) {
            _cache.remove(_cache.keys.first);
          }
          _cache[cleanId] = resolved;
          debugPrint(
            'DirectYouTubeVideoResolver: resolved $cleanId via ${resolved.clientName} (${resolved.qualityLabel}, hls=${resolved.isHls}, dash=${resolved.isDashMpd})',
          );
          return resolved;
        }
      } catch (e) {
        debugPrint('DirectYouTubeVideoResolver ${spec.name} note: $e');
      }
    }
    return null;
  }
}
