import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'direct_youtube_stream_resolver.dart';

class _ProxyEntry {
  _ProxyEntry({
    required this.stream,
    this.videoId,
    this.onRefresh,
  });

  DirectAudioStream stream;
  final String? videoId;
  final Future<DirectAudioStream?> Function()? onRefresh;
  Future<DirectAudioStream?>? _pendingRefresh;

  Future<DirectAudioStream?> refreshOnce() async {
    final fn = onRefresh;
    if (fn == null) return null;
    final running = _pendingRefresh;
    if (running != null) return running;
    final fut = () async {
      try {
        final fresh = await fn();
        if (fresh != null) {
          stream = fresh;
        }
        return fresh;
      } catch (e) {
        debugPrint('DirectChunkedStreamProxy refresh note: $e');
        return null;
      } finally {
        _pendingRefresh = null;
      }
    }();
    _pendingRefresh = fut;
    return fut;
  }
}

class _CancelSignal {
  bool cancelled = false;
  HttpClientRequest? activeRequest;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    final req = activeRequest;
    activeRequest = null;
    if (req != null) {
      try {
        req.abort();
      } catch (_) {}
    }
  }
}

class _ChunkFetchResult {
  const _ChunkFetchResult({
    required this.statusCode,
    required this.bytes,
    required this.usedQueryRange,
    this.contentRange,
    this.contentType,
    this.contentLength = -1,
    this.rejectedByteZero = false,
  });

  final int statusCode;
  final Uint8List bytes;
  final bool usedQueryRange;
  final String? contentRange;
  final String? contentType;
  final int contentLength;
  final bool rejectedByteZero;
}

/// Loopback HTTP server on `127.0.0.1:<ephemeral>` providing:
/// 1. Static DASH `.mpd` manifests (`/m/<tok>.mpd`) that point `<BaseURL>`
///    directly to `googlevideo.com` with YouTube's `initRange` and `indexRange`,
///    so zero audio bytes pass through Dart and seeks resolve directly on CDN.
/// 2. Hardened chunked range fallback proxy (`/s/<tok>.<ext>`) that translates
///    open-ended and ranged player requests into bounded `512 KB` requests using
///    YouTube's native `&range=start-end` query parameter on `googlevideo.com`.
class DirectChunkedStreamProxy {
  DirectChunkedStreamProxy._();
  static final DirectChunkedStreamProxy instance = DirectChunkedStreamProxy._();

  /// Exposed for unit tests with custom chunk size, timeout, or query-range mode.
  @visibleForTesting
  static DirectChunkedStreamProxy createForTest({
    int chunkSize = defaultChunkSize,
    Duration chunkTimeout = const Duration(seconds: 6),
    bool? forceQueryRange,
  }) {
    final p = DirectChunkedStreamProxy._();
    p._chunkSize = chunkSize;
    p._chunkTimeout = chunkTimeout;
    p._forceQueryRange = forceQueryRange;
    return p;
  }

  static const int defaultChunkSize = 512 * 1024;
  int _chunkSize = defaultChunkSize;
  Duration _chunkTimeout = const Duration(seconds: 8);
  bool? _forceQueryRange;

  HttpServer? _server;
  Future<HttpServer>? _starting;
  HttpClient? _httpClient;
  final Map<String, _ProxyEntry> _entries = {};
  final Map<String, DirectAudioStream> _mpdEntries = {};
  final Map<String, ({String xml, DateTime expiresAt})> _rawMpdEntries = {};
  final Map<String, int> _knownTotals = {};
  final Random _rng = Random.secure();

  HttpClient _client() {
    final existing = _httpClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 12
      ..autoUncompress = false;
    _httpClient = c;
    return c;
  }

  Future<HttpServer> _ensureServer() async {
    final s = _server;
    if (s != null) return s;
    final pending = _starting;
    if (pending != null) return pending;
    final fut = HttpServer.bind(InternetAddress.loopbackIPv4, 0).then((srv) {
      _server = srv;
      srv.autoCompress = false;
      unawaited(_listen(srv));
      return srv;
    }).whenComplete(() => _starting = null);
    _starting = fut;
    return fut;
  }

  Future<void> _listen(HttpServer srv) async {
    await for (final req in srv) {
      unawaited(_handleRequest(req));
    }
  }

  String _makeToken() {
    final bytes = List<int>.generate(12, (_) => _rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _extensionFor(DirectAudioStream stream) {
    final mime = stream.mimeType.toLowerCase();
    if (mime.contains('webm') || mime.contains('opus')) return 'webm';
    if (mime.contains('mp4') || mime.contains('m4a') || stream.streamType == 'AAC') {
      return 'm4a';
    }
    if (stream.streamType == 'OPUS') return 'webm';
    return 'audio';
  }

  static String _contentTypeFor(DirectAudioStream stream) {
    final raw = stream.mimeType.split(';').first.trim().toLowerCase();
    if (raw.startsWith('audio/')) return raw;
    if (stream.streamType == 'OPUS') return 'audio/webm';
    return 'audio/mp4';
  }

  static String _codecsFor(DirectAudioStream stream) {
    final match = RegExp(r'codecs="([^"]+)"', caseSensitive: false)
        .firstMatch(stream.mimeType);
    if (match != null && match.group(1)!.trim().isNotEmpty) {
      return match.group(1)!.trim();
    }
    if (stream.streamType == 'OPUS' ||
        stream.mimeType.toLowerCase().contains('opus') ||
        stream.itag == 251 ||
        stream.itag == 250 ||
        stream.itag == 249) {
      return 'opus';
    }
    return 'mp4a.40.2';
  }

  static String _xmlEscape(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static int _inferTotalFromStream(DirectAudioStream stream) {
    if (stream.contentLength > 0) return stream.contentLength;
    final clen = Uri.tryParse(stream.url)?.queryParameters['clen'];
    return int.tryParse(clen ?? '') ?? 0;
  }

  /// True when [uri] points to YouTube's `googlevideo.com` CDN.
  @visibleForTesting
  static bool isGoogleVideoUri(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == 'googlevideo.com' || host.endsWith('.googlevideo.com');
  }

  /// Builds a minimal static DASH MPD XML document pointing `<BaseURL>`
  /// directly to [stream.url] with `<SegmentBase indexRange>` and
  /// `<Initialization range>`.
  @visibleForTesting
  static String buildDashMpdXml(DirectAudioStream stream) {
    final mime = _contentTypeFor(stream);
    final codecs = _codecsFor(stream);
    final bandwidth = stream.bitrate > 0 ? stream.bitrate : 128000;
    final sampleRate = stream.audioSampleRate > 0 ? stream.audioSampleRate : 48000;
    final channels = stream.audioChannels > 0 ? stream.audioChannels : 2;
    final repId = stream.itag > 0 ? '${stream.itag}' : 'audio';
    final initRange = '${stream.initRangeStart}-${stream.initRangeEnd}';
    final indexRange = '${stream.indexRangeStart}-${stream.indexRangeEnd}';

    final durSec = stream.approxDurationMs > 0
        ? stream.approxDurationMs / 1000.0
        : (stream.durationSec > 0 ? stream.durationSec.toDouble() : 0.0);
    final durAttr = durSec > 0
        ? ' mediaPresentationDuration="PT${durSec.toStringAsFixed(3)}S"'
        : '';

    final escapedUrl = _xmlEscape(stream.url);
    final escapedMime = _xmlEscape(mime);
    final escapedCodecs = _xmlEscape(codecs);

    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" '
        'profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" '
        'minBufferTime="PT1.5S"$durAttr>\n'
        '  <Period id="0">\n'
        '    <AdaptationSet id="0" contentType="audio" mimeType="$escapedMime" subsegmentAlignment="true">\n'
        '      <Representation id="$repId" mimeType="$escapedMime" codecs="$escapedCodecs" '
        'bandwidth="$bandwidth" audioSamplingRate="$sampleRate">\n'
        '        <AudioChannelConfiguration schemeIdUri="urn:mpeg:dash:23003:3:audio_channel_configuration:2011" value="$channels"/>\n'
        '        <BaseURL>$escapedUrl</BaseURL>\n'
        '        <SegmentBase indexRange="$indexRange">\n'
        '          <Initialization range="$initRange"/>\n'
        '        </SegmentBase>\n'
        '      </Representation>\n'
        '    </AdaptationSet>\n'
        '  </Period>\n'
        '</MPD>\n';
  }

  /// Parses an HTTP `Range: bytes=...` header, supporting `start-end`,
  /// open-ended `start-`, and suffix ranges `-N`. Returns `null` when no byte
  /// range header is present, or `invalid: true` when unsatisfiable/malformed.
  @visibleForTesting
  static ({int start, int? end, bool invalid})? parseByteRange(
    String? rangeHdr,
    int total,
  ) {
    if (rangeHdr == null) return null;
    final trimmed = rangeHdr.trim();
    if (!trimmed.toLowerCase().startsWith('bytes=')) return null;
    final spec = trimmed.substring(6).split(',').first.trim();
    final dash = spec.indexOf('-');
    if (dash < 0) return (start: 0, end: null, invalid: true);

    final sStr = spec.substring(0, dash).trim();
    final eStr = spec.substring(dash + 1).trim();

    if (sStr.isEmpty && eStr.isEmpty) {
      return (start: 0, end: null, invalid: true);
    }

    if (sStr.isEmpty) {
      // Suffix range: bytes=-N (last N bytes of resource)
      final suffixLen = int.tryParse(eStr);
      if (suffixLen == null || suffixLen <= 0 || total <= 0) {
        return (start: 0, end: null, invalid: true);
      }
      final start = max(0, total - suffixLen);
      return (start: start, end: total - 1, invalid: false);
    }

    final start = int.tryParse(sStr);
    if (start == null || start < 0) {
      return (start: 0, end: null, invalid: true);
    }
    if (total > 0 && start >= total) {
      return (start: start, end: null, invalid: true);
    }

    if (eStr.isEmpty) {
      final end = total > 0 ? total - 1 : null;
      return (start: start, end: end, invalid: false);
    }

    var end = int.tryParse(eStr);
    if (end == null || end < start) {
      return (start: start, end: end, invalid: true);
    }
    if (total > 0 && end >= total) {
      end = total - 1;
    }
    return (start: start, end: end, invalid: false);
  }

  /// Registers a static DASH `.mpd` manifest pointing directly to [stream.url]
  /// (`http://127.0.0.1:<port>/m/<tok>.mpd`). Zero audio bytes pass through Dart.
  /// Returns `null` on web or when [stream.hasDashRanges] is false.
  Future<String?> registerDashMpd(
    DirectAudioStream stream, {
    String? videoId,
  }) async {
    if (kIsWeb || !stream.hasDashRanges || stream.url.isEmpty) return null;
    final srv = await _ensureServer();
    if (_mpdEntries.length >= 64) {
      _mpdEntries.remove(_mpdEntries.keys.first);
    }
    final token = _makeToken();
    _mpdEntries[token] = stream;
    return 'http://127.0.0.1:${srv.port}/m/$token.mpd';
  }

  /// Registers a static video+audio DASH `.mpd` XML manifest
  /// (`http://127.0.0.1:<port>/v/<tok>.mpd`). Zero media bytes pass through Dart.
  Future<String?> registerVideoDashMpdXml({
    required String xml,
    required DateTime expiresAt,
  }) async {
    if (kIsWeb || xml.isEmpty) return null;
    final srv = await _ensureServer();
    if (_rawMpdEntries.length >= 32) {
      _rawMpdEntries.remove(_rawMpdEntries.keys.first);
    }
    final token = _makeToken();
    _rawMpdEntries[token] = (xml: xml, expiresAt: expiresAt);
    return 'http://127.0.0.1:${srv.port}/v/$token.mpd';
  }

  /// Registers [stream] and returns a loopback fallback URL
  /// (`http://127.0.0.1:<port>/s/<tok>.<ext>`) suitable for ExoPlayer / mpv.
  Future<String?> register(
    DirectAudioStream stream, {
    String? videoId,
    Future<DirectAudioStream?> Function()? onRefresh,
  }) async {
    if (kIsWeb) return null;
    final srv = await _ensureServer();
    if (_entries.length >= 64) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      _knownTotals.remove(oldest);
    }
    final token = _makeToken();
    _entries[token] = _ProxyEntry(
      stream: stream,
      videoId: videoId,
      onRefresh: onRefresh,
    );
    final inferredTotal = _inferTotalFromStream(stream);
    if (inferredTotal > 0) {
      _knownTotals[token] = inferredTotal;
    }
    final ext = _extensionFor(stream);
    return 'http://127.0.0.1:${srv.port}/s/$token.$ext';
  }

  @visibleForTesting
  Future<void> dispose() async {
    await _server?.close(force: true);
    _server = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    _entries.clear();
    _mpdEntries.clear();
    _rawMpdEntries.clear();
    _knownTotals.clear();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final resp = req.response;
    resp.bufferOutput = false;
    final cancel = _CancelSignal();
    unawaited(resp.done.then((_) => cancel.cancel()).catchError((_) => cancel.cancel()));

    try {
      final segs = req.uri.pathSegments;
      if (segs.length == 2 && segs[0] == 'm') {
        await _handleDashMpdRequest(req, resp, segs[1]);
        return;
      }
      if (segs.length == 2 && segs[0] == 'v') {
        await _handleRawDashMpdRequest(req, resp, segs[1]);
        return;
      }
      if (segs.length != 2 || segs[0] != 's') {
        resp.statusCode = HttpStatus.notFound;
        await resp.close();
        return;
      }

      final rawName = segs[1];
      final dot = rawName.indexOf('.');
      final token = dot > 0 ? rawName.substring(0, dot) : rawName;
      final entry = _entries[token];
      if (entry == null) {
        resp.statusCode = HttpStatus.notFound;
        await resp.close();
        return;
      }

      if (entry.stream.isExpired) {
        final refreshed = await entry.refreshOnce();
        if (refreshed == null || refreshed.isExpired) {
          resp.statusCode = HttpStatus.notFound;
          await resp.close();
          return;
        }
        final refreshedTotal = _inferTotalFromStream(refreshed);
        if (refreshedTotal > 0) {
          _knownTotals[token] = refreshedTotal;
        }
      }

      int total = _knownTotals[token] ?? _inferTotalFromStream(entry.stream);

      if (req.method == 'HEAD') {
        resp.headers.set(HttpHeaders.contentTypeHeader, _contentTypeFor(entry.stream));
        resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        if (total > 0) {
          resp.contentLength = total;
        }
        resp.statusCode = HttpStatus.ok;
        await resp.close();
        return;
      }

      final parsedRange = parseByteRange(
        req.headers.value(HttpHeaders.rangeHeader),
        total,
      );
      if (parsedRange != null && parsedRange.invalid) {
        resp.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        if (total > 0) {
          resp.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        }
        await resp.close();
        return;
      }

      final bool isRangeReq = parsedRange != null;
      final int reqStart = parsedRange?.start ?? 0;
      final int? reqEnd = parsedRange?.end;

      if (total > 0 && reqStart >= total) {
        resp.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        resp.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        await resp.close();
        return;
      }

      // Fetch first bounded chunk upstream so we validate status/bytes before
      // committing response headers.
      final firstEnd = _computeChunkEnd(reqStart, reqEnd, total);
      final firstChunk = await _fetchChunkWithRefresh(
        entry,
        token,
        reqStart,
        firstEnd,
        total,
        cancel,
      );
      if (cancel.cancelled) return;

      if (firstChunk == null ||
          firstChunk.rejectedByteZero ||
          (firstChunk.statusCode != HttpStatus.ok &&
              firstChunk.statusCode != HttpStatus.partialContent)) {
        final code = firstChunk?.statusCode ?? HttpStatus.badGateway;
        resp.statusCode = (code == HttpStatus.forbidden &&
                firstChunk?.rejectedByteZero != true)
            ? HttpStatus.forbidden
            : HttpStatus.badGateway;
        await resp.close();
        return;
      }

      final parsedTotal = _parseTotalFromContentRange(firstChunk.contentRange);
      if (parsedTotal > 0) {
        total = parsedTotal;
        _knownTotals[token] = total;
      } else if (!firstChunk.usedQueryRange &&
          firstChunk.statusCode == HttpStatus.ok &&
          reqStart == 0 &&
          firstChunk.contentLength > 0) {
        total = firstChunk.contentLength;
        _knownTotals[token] = total;
      }

      // Re-verify bounds now that total may have been learned from Content-Range.
      if (total > 0 && reqStart >= total) {
        resp.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        resp.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        await resp.close();
        return;
      }

      final ct = firstChunk.contentType;
      final safeCt = (ct != null && ct.toLowerCase().startsWith('audio/'))
          ? ct.split(';').first.trim()
          : _contentTypeFor(entry.stream);

      resp.headers.set(HttpHeaders.contentTypeHeader, safeCt);
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

      final effectiveEnd = total > 0
          ? ((reqEnd != null && reqEnd < total) ? reqEnd : total - 1)
          : reqEnd;

      // Never forge 206 if an HTTP-header origin answered 200 OK full body.
      final isFullOriginFallback =
          !firstChunk.usedQueryRange && firstChunk.statusCode == HttpStatus.ok;
      if (isFullOriginFallback && reqStart > 0) {
        resp.statusCode = HttpStatus.badGateway;
        await resp.close();
        return;
      }

      int? expectedBodyBytes;
      if (isRangeReq &&
          !isFullOriginFallback &&
          total > 0 &&
          effectiveEnd != null &&
          effectiveEnd >= reqStart) {
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $reqStart-$effectiveEnd/$total',
        );
        expectedBodyBytes = effectiveEnd - reqStart + 1;
        resp.contentLength = expectedBodyBytes;
      } else if (total > 0 && !isRangeReq) {
        resp.statusCode = HttpStatus.ok;
        expectedBodyBytes = total;
        resp.contentLength = total;
      } else if (isFullOriginFallback) {
        resp.statusCode = HttpStatus.ok;
        if (firstChunk.bytes.isNotEmpty) {
          expectedBodyBytes = firstChunk.bytes.length;
          resp.contentLength = expectedBodyBytes;
        }
      } else {
        resp.statusCode = isRangeReq ? HttpStatus.partialContent : HttpStatus.ok;
      }

      // Write the already-buffered first chunk to downstream WITHOUT upstream timeout.
      int pos = reqStart;
      int bytesSent = 0;
      final firstWritten = await _writeDownstream(
        resp,
        firstChunk.bytes,
        cancel,
        maxBytes: effectiveEnd != null ? (effectiveEnd - pos + 1) : null,
      );
      if (firstWritten < 0 || cancel.cancelled) return;
      pos += firstWritten;
      bytesSent += firstWritten;

      // If a non-query-range origin answered 200 OK with the complete payload, done.
      if (isFullOriginFallback) {
        await resp.close();
        return;
      }

      bool truncated = false;
      // Loop remaining bounded 512 KB chunks until EOF or requested end.
      while (!cancel.cancelled) {
        if (effectiveEnd != null && pos > effectiveEnd) break;
        if (total > 0 && pos >= total) break;
        final nextEnd = _computeChunkEnd(pos, effectiveEnd, total);
        if (nextEnd < pos) break;

        final chunk = await _fetchChunkWithRefresh(
          entry,
          token,
          pos,
          nextEnd,
          total,
          cancel,
        );
        if (cancel.cancelled) return;
        if (chunk == null ||
            chunk.rejectedByteZero ||
            (chunk.statusCode != HttpStatus.partialContent &&
                chunk.statusCode != HttpStatus.ok) ||
            chunk.bytes.isEmpty) {
          truncated = expectedBodyBytes != null && bytesSent < expectedBodyBytes;
          break;
        }

        final written = await _writeDownstream(
          resp,
          chunk.bytes,
          cancel,
          maxBytes: effectiveEnd != null ? (effectiveEnd - pos + 1) : null,
        );
        if (written <= 0 || cancel.cancelled) return;
        pos += written;
        bytesSent += written;

        // If upstream returned fewer bytes than requested on an unknown-total
        // stream, we hit natural EOF.
        final requestedLen = nextEnd - pos + written + 1;
        if (total <= 0 && chunk.bytes.length < requestedLen) {
          break;
        }
      }

      if (!cancel.cancelled) {
        if (truncated) {
          try {
            final sock = await resp.detachSocket(writeHeaders: false);
            sock.destroy();
          } catch (_) {
            try {
              await resp.close();
            } catch (_) {}
          }
        } else {
          await resp.close();
        }
      }
    } catch (e) {
      debugPrint('DirectChunkedStreamProxy request note: $e');
      try {
        await resp.close();
      } catch (_) {}
    } finally {
      cancel.cancel();
    }
  }

  Future<void> _handleDashMpdRequest(
    HttpRequest req,
    HttpResponse resp,
    String rawName,
  ) async {
    final dot = rawName.indexOf('.');
    final token = dot > 0 ? rawName.substring(0, dot) : rawName;
    final stream = _mpdEntries[token];
    if (stream == null || stream.isExpired || !stream.hasDashRanges) {
      resp.statusCode = HttpStatus.notFound;
      await resp.close();
      return;
    }

    final xmlBytes = utf8.encode(buildDashMpdXml(stream));
    resp.statusCode = HttpStatus.ok;
    resp.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/dash+xml; charset=utf-8',
    );
    resp.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    resp.contentLength = xmlBytes.length;
    if (req.method != 'HEAD') {
      resp.add(xmlBytes);
    }
    await resp.close();
  }

  Future<void> _handleRawDashMpdRequest(
    HttpRequest req,
    HttpResponse resp,
    String rawName,
  ) async {
    final dot = rawName.indexOf('.');
    final token = dot > 0 ? rawName.substring(0, dot) : rawName;
    final entry = _rawMpdEntries[token];
    if (entry == null || DateTime.now().isAfter(entry.expiresAt)) {
      _rawMpdEntries.remove(token);
      resp.statusCode = HttpStatus.notFound;
      await resp.close();
      return;
    }

    final xmlBytes = utf8.encode(entry.xml);
    resp.statusCode = HttpStatus.ok;
    resp.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/dash+xml; charset=utf-8',
    );
    resp.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    resp.contentLength = xmlBytes.length;
    if (req.method != 'HEAD') {
      resp.add(xmlBytes);
    }
    await resp.close();
  }

  int _computeChunkEnd(int start, int? reqEnd, int total) {
    var end = start + _chunkSize - 1;
    if (reqEnd != null && reqEnd < end) end = reqEnd;
    if (total > 0 && total - 1 < end) end = total - 1;
    return end;
  }

  int _parseTotalFromContentRange(String? cr) {
    if (cr == null) return 0;
    final slash = cr.lastIndexOf('/');
    if (slash < 0 || slash + 1 >= cr.length) return 0;
    return int.tryParse(cr.substring(slash + 1).trim()) ?? 0;
  }

  int? _parseStartFromContentRange(String? cr) {
    if (cr == null) return null;
    final trimmed = cr.trim().toLowerCase();
    if (!trimmed.startsWith('bytes ')) return null;
    final rest = trimmed.substring(6).trim();
    final dash = rest.indexOf('-');
    if (dash <= 0) return null;
    return int.tryParse(rest.substring(0, dash).trim());
  }

  bool _shouldUseQueryRange(Uri uri) {
    if (_forceQueryRange != null) return _forceQueryRange!;
    return isGoogleVideoUri(uri);
  }

  Future<_ChunkFetchResult?> _fetchChunkWithRefresh(
    _ProxyEntry entry,
    String token,
    int start,
    int end,
    int knownTotal,
    _CancelSignal cancel,
  ) async {
    var res = await _fetchChunkBytes(entry.stream, start, end, knownTotal, cancel);
    if (cancel.cancelled) return null;

    final shouldRefresh = res == null ||
        res.rejectedByteZero ||
        res.statusCode == HttpStatus.forbidden ||
        res.statusCode >= 500;

    if (shouldRefresh && entry.onRefresh != null) {
      final refreshed = await entry.refreshOnce();
      if (cancel.cancelled) return null;
      if (refreshed != null) {
        final refreshedTotal = _inferTotalFromStream(refreshed);
        if (refreshedTotal > 0) {
          _knownTotals[token] = refreshedTotal;
        }
        res = await _fetchChunkBytes(
          refreshed,
          start,
          end,
          refreshedTotal > 0 ? refreshedTotal : knownTotal,
          cancel,
        );
      }
    }

    return res;
  }

  /// Fetches a single bounded `[start..end]` chunk completely into memory with
  /// `_chunkTimeout` scoped strictly to upstream network I/O (never downstream
  /// backpressure), aborting immediately if [cancel] fires.
  Future<_ChunkFetchResult?> _fetchChunkBytes(
    DirectAudioStream stream,
    int start,
    int end,
    int knownTotal,
    _CancelSignal cancel,
  ) async {
    if (cancel.cancelled) return null;
    final baseUri = Uri.parse(stream.url);
    final useQueryRange = _shouldUseQueryRange(baseUri);
    final targetUri = useQueryRange
        ? DirectYouTubeStreamResolver.appendRangeQueryParam(baseUri, start, end)
        : baseUri;
    final expectedLen = end - start + 1;

    HttpClientRequest? req;
    try {
      req = await _client().getUrl(targetUri).timeout(_chunkTimeout);
      if (cancel.cancelled) {
        try {
          req.abort();
        } catch (_) {}
        return null;
      }
      cancel.activeRequest = req;
      req.headers.set(HttpHeaders.userAgentHeader, stream.userAgent);
      if (!useQueryRange) {
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      }
      req.headers.set(HttpHeaders.connectionHeader, 'keep-alive');

      final res = await req.close().timeout(_chunkTimeout);
      if (cancel.cancelled) {
        try {
          req.abort();
        } catch (_) {}
        return null;
      }

      final status = res.statusCode;
      final cr = res.headers.value(HttpHeaders.contentRangeHeader);
      final ct = res.headers.value(HttpHeaders.contentTypeHeader);
      final cl = res.contentLength;

      if (status != HttpStatus.ok && status != HttpStatus.partialContent) {
        try {
          await res.drain<void>().timeout(const Duration(seconds: 1));
        } catch (_) {
          try {
            req.abort();
          } catch (_) {}
        }
        return _ChunkFetchResult(
          statusCode: status,
          bytes: Uint8List(0),
          usedQueryRange: useQueryRange,
          contentRange: cr,
          contentType: ct,
          contentLength: cl,
        );
      }

      // Reject upstream full-body byte-0 responses when seeking past byte 0!
      if (start > 0) {
        if (!useQueryRange && status == HttpStatus.ok) {
          debugPrint(
              'DirectChunkedStreamProxy: upstream ignored Range [$start-$end] with HTTP 200; rejecting byte-0 payload');
          try {
            req.abort();
          } catch (_) {}
          return _ChunkFetchResult(
            statusCode: status,
            bytes: Uint8List(0),
            usedQueryRange: useQueryRange,
            contentRange: cr,
            contentType: ct,
            contentLength: cl,
            rejectedByteZero: true,
          );
        }
        if (useQueryRange &&
            status == HttpStatus.ok &&
            knownTotal > 0 &&
            cl == knownTotal &&
            knownTotal > expectedLen) {
          debugPrint(
              'DirectChunkedStreamProxy: upstream returned full length ($cl) for &range=$start-$end; rejecting byte-0 payload');
          try {
            req.abort();
          } catch (_) {}
          return _ChunkFetchResult(
            statusCode: status,
            bytes: Uint8List(0),
            usedQueryRange: useQueryRange,
            contentRange: cr,
            contentType: ct,
            contentLength: cl,
            rejectedByteZero: true,
          );
        }
        if (status == HttpStatus.partialContent && cr != null) {
          final actualStart = _parseStartFromContentRange(cr);
          if (actualStart != null && actualStart != start) {
            debugPrint(
                'DirectChunkedStreamProxy: upstream Content-Range start=$actualStart != requested $start; rejecting');
            try {
              req.abort();
            } catch (_) {}
            return _ChunkFetchResult(
              statusCode: status,
              bytes: Uint8List(0),
              usedQueryRange: useQueryRange,
              contentRange: cr,
              contentType: ct,
              contentLength: cl,
              rejectedByteZero: true,
            );
          }
        }
      }

      // Read bounded chunk into a local BytesBuilder under _chunkTimeout.
      final builder = BytesBuilder(copy: false);
      final maxRead = (!useQueryRange && status == HttpStatus.ok && start == 0)
          ? null
          : expectedLen;

      await for (final part in res.timeout(_chunkTimeout)) {
        if (cancel.cancelled) {
          try {
            req.abort();
          } catch (_) {}
          return null;
        }
        builder.add(part);
        if (maxRead != null && builder.length > maxRead + 4096 && start > 0) {
          // Stream is sending far more than requested slice on a seek -> byte-0 full body!
          debugPrint(
              'DirectChunkedStreamProxy: upstream exceeded slice size (${builder.length} > $maxRead) on seek [$start-$end]; rejecting');
          try {
            req.abort();
          } catch (_) {}
          return _ChunkFetchResult(
            statusCode: status,
            bytes: Uint8List(0),
            usedQueryRange: useQueryRange,
            contentRange: cr,
            contentType: ct,
            contentLength: cl,
            rejectedByteZero: true,
          );
        }
      }

      var data = builder.takeBytes();
      if (maxRead != null && data.length > maxRead) {
        data = Uint8List.sublistView(data, 0, maxRead);
      }

      return _ChunkFetchResult(
        statusCode: status,
        bytes: data,
        usedQueryRange: useQueryRange,
        contentRange: cr,
        contentType: ct,
        contentLength: cl,
      );
    } catch (e) {
      if (!cancel.cancelled) {
        debugPrint('DirectChunkedStreamProxy chunk [$start-$end] note: $e');
      }
      return null;
    } finally {
      if (identical(cancel.activeRequest, req)) {
        cancel.activeRequest = null;
      }
    }
  }

  /// Writes buffered [bytes] into [downstream] without applying upstream
  /// timeouts so ExoPlayer / standby deck backpressure never drops the stream.
  Future<int> _writeDownstream(
    HttpResponse downstream,
    Uint8List bytes,
    _CancelSignal cancel, {
    int? maxBytes,
  }) async {
    if (cancel.cancelled || bytes.isEmpty) return 0;
    try {
      final slice = (maxBytes != null && bytes.length > maxBytes)
          ? Uint8List.sublistView(bytes, 0, maxBytes)
          : bytes;
      if (slice.isEmpty) return 0;
      downstream.add(slice);
      await downstream.flush();
      return slice.length;
    } catch (_) {
      cancel.cancel();
      return -1;
    }
  }
}
