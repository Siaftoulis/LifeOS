import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../repositories/models/youtube_models.dart';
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

/// Selectable quality entry exposed to ReVanced quality switcher.
class VideoQualityOption {
  const VideoQualityOption({
    required this.label,
    required this.height,
    this.url = '',
    this.isHls = false,
    this.isDashMpd = false,
    this.audioOnly = false,
    this.itag = 0,
    this.videoDash,
    this.audioDash,
  });

  final String label;
  final int height;
  final String url;
  final bool isHls;
  final bool isDashMpd;
  final bool audioOnly;
  final int itag;
  final AdaptiveDashTrack? videoDash;
  final AdaptiveDashTrack? audioDash;
}

/// Verified direct playable YouTube video stream (HLS, progressive MP4, or
/// static DASH `.mpd` manifest pointing directly to `googlevideo.com`), along
/// with all selectable quality variants, audio-only URL, and captions.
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
    this.audioOnlyUrl = '',
    this.qualities = const [],
    this.captions = const [],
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
  final String audioOnlyUrl;
  final List<VideoQualityOption> qualities;
  final List<YoutubeCaptionTrack> captions;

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
    this.isEmbed = false,
  });

  final String name;
  final String clientId;
  final String version;
  final String userAgent;
  final Map<String, dynamic> extraClientFields;
  final Map<String, String> extraHeaders;
  final bool requiresPoToken;
  final bool allowHlsOnly;
  final bool isEmbed;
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
    this.audioOnlyUrl = '',
    this.qualities = const [],
    this.captions = const [],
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
  final String audioOnlyUrl;
  final List<VideoQualityOption> qualities;
  final List<YoutubeCaptionTrack> captions;
  final AdaptiveDashTrack? videoDash;
  final AdaptiveDashTrack? audioDash;

  int get rankScore {
    var score = 0;
    if (isHls) score += 500;
    if (isDashMpd) score += 450;
    if (videoDash != null) score += videoDash!.height ~/ 10;
    score += qualities.length * 10;
    return score;
  }
}

/// Resolves YouTube **video** streams directly on the device using concurrent
/// InnerTube client racing (`VISIONOS` 1.02 zero-PO fast path,
/// `TVHTML5_SIMPLY_EMBEDDED_PLAYER`, `WEB_SAFARI` HLS `.m3u8`, and `MWEB`
/// with BotGuard PO Tokens from [PoTokenManager]).
///
/// Format priority:
/// 1. Native HLS `.m3u8` master playlist (adaptive H.264/AAC, natively seekable).
/// 2. Progressive muxed MP4 (`formats[]`, `avc1` preferred, no cipher needed).
/// 3. Static two-AdaptationSet DASH `.mpd` manifest (`video/mp4` + `audio/mp4`,
///    plus VP9 `video/webm` up to 4K on desktop `media_kit`) served from
///    `DirectChunkedStreamProxy` with `<BaseURL>` pointing directly to
///    `googlevideo.com` (zero video bytes proxied through Dart).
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
      name: 'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
      clientId: '85',
      version: '2.0',
      userAgent: 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version',
      extraClientFields: {
        'clientScreen': 'EMBED',
      },
      extraHeaders: {
        'Origin': 'https://www.youtube.com',
        'Referer': 'https://www.youtube.com/',
      },
      requiresPoToken: false,
      isEmbed: true,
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

  static bool get _isDesktopNative =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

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

  /// Registers a loopback `.mpd` URL on demand for a DASH [VideoQualityOption].
  Future<String?> registerQualityDashMpd(
    VideoQualityOption option, {
    required DateTime expiresAt,
  }) async {
    if (!option.isDashMpd || option.videoDash == null || option.audioDash == null) {
      return option.url.isNotEmpty ? option.url : null;
    }
    final xml = buildVideoDashMpdXml(
      video: option.videoDash!,
      audio: option.audioDash!,
    );
    return DirectChunkedStreamProxy.instance.registerVideoDashMpdXml(
      xml: xml,
      expiresAt: expiresAt,
    );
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

  static List<YoutubeCaptionTrack> _extractCaptions(Map<String, dynamic> payload) {
    final captions = payload['captions'];
    if (captions is! Map) return const [];
    final renderer = captions['playerCaptionsTracklistRenderer'];
    if (renderer is! Map) return const [];
    final tracks = renderer['captionTracks'];
    if (tracks is! List) return const [];
    final out = <YoutubeCaptionTrack>[];
    final seen = <String>{};
    for (final t in tracks) {
      if (t is! Map) continue;
      final baseUrl = t['baseUrl']?.toString().trim() ?? '';
      if (baseUrl.isEmpty) continue;
      final lang = t['languageCode']?.toString().trim() ?? '';
      String name = '';
      final rawName = t['name'];
      if (rawName is Map) {
        name = rawName['simpleText']?.toString().trim() ?? '';
        if (name.isEmpty && rawName['runs'] is List) {
          name = (rawName['runs'] as List)
              .whereType<Map>()
              .map((r) => r['text']?.toString() ?? '')
              .join()
              .trim();
        }
      }
      if (name.isEmpty) name = lang.toUpperCase();
      final isAuto = t['kind']?.toString().toLowerCase() == 'asr';
      final key = '$lang|$isAuto';
      if (seen.add(key)) {
        out.add(YoutubeCaptionTrack(
          langCode: lang,
          name: name,
          baseUrl: baseUrl,
          auto: isAuto,
        ));
      }
    }
    return out;
  }

  static _ParsedVideoCandidate? _parsePayload(
    Map<String, dynamic> payload,
    _VideoClientSpec spec, {
    String? poToken,
    String? cpn,
    bool allowHighResWebm = false,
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
    final captions = _extractCaptions(payload);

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

    final allQualities = <VideoQualityOption>[];
    String hlsUrl = '';

    // Parse HLS master manifest (.m3u8)
    final rawHls = sd['hlsManifestUrl']?.toString().trim() ?? '';
    if (rawHls.isNotEmpty && _isTrustedGoogleVideoUrl(rawHls)) {
      hlsUrl = decorateUrl(rawHls);
      allQualities.add(VideoQualityOption(
        label: isLive ? 'LIVE (Auto)' : 'Auto (HLS)',
        height: 0,
        url: hlsUrl,
        isHls: true,
      ));
    }

    // Parse progressive muxed MP4 (`formats[]`)
    Map<String, dynamic>? bestMuxed;
    var bestMuxedScore = -1;
    final muxedOptions = <VideoQualityOption>[];
    final formats = sd['formats'];
    if (formats is List && !isLive) {
      final seenMuxedH = <int>{};
      for (final item in formats) {
        if (item is! Map) continue;
        final rawUrl = item['url']?.toString().trim() ?? '';
        if (rawUrl.isEmpty || item['signatureCipher'] != null) continue;
        if (!_isTrustedGoogleVideoUrl(rawUrl)) continue;
        final mime = item['mimeType']?.toString().toLowerCase() ?? '';
        if (!mime.startsWith('video/mp4')) continue;
        final height = (item['height'] as num?)?.toInt() ?? 0;
        final itag = (item['itag'] as num?)?.toInt() ?? 0;
        final isAvc = mime.contains('avc1');
        final decorated = decorateUrl(rawUrl);
        if (seenMuxedH.add(height)) {
          muxedOptions.add(VideoQualityOption(
            label: height > 0 ? '${height}p' : 'MP4',
            height: height,
            url: decorated,
            itag: itag,
          ));
        }
        final heightScore = height >= 720 && height <= 1080
            ? 300
            : (height >= 480 ? 200 : (height >= 360 ? 100 : 50));
        final score = heightScore + (isAvc ? 50 : 0);
        if (score > bestMuxedScore) {
          bestMuxedScore = score;
          bestMuxed = Map<String, dynamic>.from(item);
        }
      }
      muxedOptions.sort((a, b) => b.height.compareTo(a.height));
    }

    // Parse adaptive DASH video + audio tracks (multiple heights for ReVanced quality switcher!)
    final adaptive = sd['adaptiveFormats'];
    AdaptiveDashTrack? bestAudio;
    var bestAudioScore = -1;
    String audioOnlyUrl = '';
    final bestVideoByHeight = <int, AdaptiveDashTrack>{};

    if (adaptive is List && !isLive) {
      for (final item in adaptive) {
        if (item is! Map) continue;
        final rawUrl = item['url']?.toString().trim() ?? '';
        if (rawUrl.isEmpty || item['signatureCipher'] != null) continue;
        if (!_isTrustedGoogleVideoUrl(rawUrl)) continue;
        final fullMime = item['mimeType']?.toString() ?? '';
        final baseMime = _extractMimeBase(fullMime);
        final itag = (item['itag'] as num?)?.toInt() ?? 0;
        final bitrate = (item['bitrate'] as num?)?.toInt() ?? 0;
        final approxMs = int.tryParse(item['approxDurationMs']?.toString() ?? '') ??
            (durationSec * 1000);
        final decorated = decorateUrl(rawUrl);

        if (baseMime == 'audio/mp4' || baseMime == 'audio/webm') {
          final isMp4 = baseMime == 'audio/mp4';
          final audioScore = bitrate + (isMp4 ? 500000 : 0);
          if (audioOnlyUrl.isEmpty || audioScore > bestAudioScore) {
            if (isMp4 || audioOnlyUrl.isEmpty) {
              audioOnlyUrl = decorated;
            }
          }
          final initStart = _parseRangeField(item['initRange'], 'start') ?? -1;
          final initEnd = _parseRangeField(item['initRange'], 'end') ?? -1;
          final idxStart = _parseRangeField(item['indexRange'], 'start') ?? -1;
          final idxEnd = _parseRangeField(item['indexRange'], 'end') ?? -1;
          if (isMp4 && initStart >= 0 && initEnd >= initStart && idxStart >= 0 && idxEnd >= idxStart) {
            if (audioScore > bestAudioScore) {
              bestAudioScore = audioScore;
              bestAudio = AdaptiveDashTrack(
                url: decorated,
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
          continue;
        }

        final isAvcMp4 = baseMime == 'video/mp4' && fullMime.toLowerCase().contains('avc1');
        final isVp9Webm = allowHighResWebm &&
            baseMime == 'video/webm' &&
            fullMime.toLowerCase().contains('vp9');
        if (!isAvcMp4 && !isVp9Webm) continue;

        final initStart = _parseRangeField(item['initRange'], 'start') ?? -1;
        final initEnd = _parseRangeField(item['initRange'], 'end') ?? -1;
        final idxStart = _parseRangeField(item['indexRange'], 'start') ?? -1;
        final idxEnd = _parseRangeField(item['indexRange'], 'end') ?? -1;
        if (initStart < 0 || initEnd < initStart || idxStart < 0 || idxEnd < idxStart) {
          continue;
        }
        final h = (item['height'] as num?)?.toInt() ?? 0;
        final w = (item['width'] as num?)?.toInt() ?? 0;
        final maxAllowedH = allowHighResWebm ? 2160 : 1080;
        if (h <= 0 || h > maxAllowedH) continue;

        final prev = bestVideoByHeight[h];
        final preferNew = prev == null ||
            (isAvcMp4 && prev.mimeType != 'video/mp4') ||
            (prev.mimeType == baseMime && bitrate > prev.bitrate);
        if (preferNew) {
          bestVideoByHeight[h] = AdaptiveDashTrack(
            url: decorated,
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
      }
    }

    // Merge DASH + muxed qualities cleanly by resolution descending
    final dashHeights = bestVideoByHeight.keys.toList()..sort((a, b) => b.compareTo(a));
    final usedHeights = <int>{};
    if (bestAudio != null) {
      for (final h in dashHeights) {
        usedHeights.add(h);
        final vTrack = bestVideoByHeight[h]!;
        allQualities.add(VideoQualityOption(
          label: '${h}p',
          height: h,
          isDashMpd: true,
          itag: vTrack.itag,
          videoDash: vTrack,
          audioDash: bestAudio,
        ));
      }
    }
    for (final m in muxedOptions) {
      if (usedHeights.add(m.height)) {
        allQualities.add(m);
      }
    }
    if (audioOnlyUrl.isNotEmpty) {
      allQualities.add(VideoQualityOption(
        label: 'Audio only',
        height: 0,
        url: audioOnlyUrl,
        audioOnly: true,
      ));
    }

    // 1. Prefer HLS master manifest (.m3u8) first
    if (hlsUrl.isNotEmpty) {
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
        audioOnlyUrl: audioOnlyUrl,
        qualities: allQualities,
        captions: captions,
      );
    }

    if (spec.allowHlsOnly || isLive) return null;

    // 2. Progressive muxed MP4 (`formats[]`)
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
        audioOnlyUrl: audioOnlyUrl,
        qualities: allQualities,
        captions: captions,
      );
    }

    // 3. Adaptive DASH H.264/VP9 + AAC audio (zero proxying via static .mpd)
    if (bestVideoByHeight.isNotEmpty && bestAudio != null) {
      // Pick best default <= 1080p (preferring 1080p or 720p)
      AdaptiveDashTrack? bestVideo;
      var bestVideoScore = -1;
      for (final track in bestVideoByHeight.values) {
        if (track.height > 1080) continue;
        final score = (track.height >= 720 ? 1000 + track.height : track.height) +
            (track.bitrate ~/ 10000);
        if (score > bestVideoScore) {
          bestVideoScore = score;
          bestVideo = track;
        }
      }
      bestVideo ??= bestVideoByHeight[dashHeights.first];
      if (bestVideo != null) {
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
          audioOnlyUrl: audioOnlyUrl,
          qualities: allQualities,
          captions: captions,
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

    final contextMap = <String, dynamic>{
      'client': clientMap,
      if (spec.isEmbed) 'thirdParty': {'embedUrl': 'https://www.youtube.com/'},
    };

    final body = jsonEncode({
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
      'context': contextMap,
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
        .timeout(const Duration(seconds: 4));
    if (resp.statusCode != 200) return null;

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map<String, dynamic>) return null;

    final cpn = DirectYouTubeStreamResolver.generateCpn();
    final candidate = _parsePayload(
      decoded,
      spec,
      poToken: spec.requiresPoToken ? po?.poToken : null,
      cpn: cpn,
      allowHighResWebm: _isDesktopNative,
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
      audioOnlyUrl: candidate.audioOnlyUrl,
      qualities: candidate.qualities,
      captions: candidate.captions,
    );
  }

  Future<bool> _probe(_ParsedVideoCandidate candidate) async {
    try {
      var uri = Uri.parse(candidate.probeUrl);
      if (!candidate.isHls && !uri.queryParameters.containsKey('range')) {
        uri = DirectYouTubeStreamResolver.appendQueryParams(
          uri,
          const {'range': '0-1023'},
        );
      }
      final resp = await _client
          .get(uri, headers: candidate.headers)
          .timeout(const Duration(milliseconds: 2800));
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        return false;
      }
      final ct = resp.headers['content-type']?.toLowerCase() ?? '';
      if (ct.contains('text/html')) return false;
      if (candidate.isHls) {
        final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
        return body.contains('#EXTM3U') || ct.contains('mpegurl');
      }
      return resp.bodyBytes.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Resolves a verified direct playable YouTube video URL on the device by
  /// racing InnerTube clients concurrently, or returns `null` so the caller
  /// falls back cleanly to the server daemon.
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

    final completer = Completer<DirectVideoStream?>();
    var remaining = _clients.length;
    DirectVideoStream? fallbackCandidate;
    Timer? graceTimer;

    void finish(DirectVideoStream? result) {
      graceTimer?.cancel();
      if (!completer.isCompleted) {
        completer.complete(result);
      }
    }

    for (final spec in _clients) {
      unawaited(
        _fetchAndParse(cleanId, spec, forcePoRefresh: forceRefresh).then((res) {
          if (res != null && res.url.isNotEmpty && !completer.isCompleted) {
            final isTopTier = res.isHls || res.isDashMpd || res.qualities.length >= 2;
            if (isTopTier) {
              finish(res);
              return;
            }
            fallbackCandidate ??= res;
            graceTimer ??= Timer(const Duration(milliseconds: 650), () {
              finish(fallbackCandidate);
            });
          }
        }).catchError((Object e) {
          debugPrint('DirectYouTubeVideoResolver ${spec.name} note: $e');
        }).whenComplete(() {
          remaining--;
          if (remaining <= 0 && !completer.isCompleted) {
            finish(fallbackCandidate);
          }
        }),
      );
    }

    final resolved = await completer.future.timeout(
      const Duration(seconds: 7),
      onTimeout: () {
        graceTimer?.cancel();
        return fallbackCandidate;
      },
    );

    if (resolved != null && resolved.url.isNotEmpty) {
      if (_cache.length >= 32) {
        _cache.remove(_cache.keys.first);
      }
      _cache[cleanId] = resolved;
      debugPrint(
        'DirectYouTubeVideoResolver: resolved $cleanId via ${resolved.clientName} (${resolved.qualityLabel}, qualities=${resolved.qualities.length}, captions=${resolved.captions.length})',
      );
      return resolved;
    }
    return null;
  }
}
