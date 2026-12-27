import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'direct_youtube_stream_resolver.dart';

/// Loopback HTTP proxy on `127.0.0.1:<ephemeral>` that fetches `googlevideo.com`
/// audio streams directly on the device using bounded `512 KB` `Range:` chunks.
///
/// YouTube throttles open-ended (`NO_RANGE`) GETs on un-descrambled mobile
/// streams down to ~0.1–0.25 Mbps (causing 15s+ ExoPlayer timeouts), whereas
/// bounded `Range: bytes=start-end` requests stream at ~10–15 Mbps (~0.3s per
/// 512 KB chunk) — ~50x faster with zero home-server bandwidth.
class DirectChunkedStreamProxy {
  DirectChunkedStreamProxy._();
  static final DirectChunkedStreamProxy instance = DirectChunkedStreamProxy._();

  /// Exposed for unit tests with custom chunk size or client.
  @visibleForTesting
  static DirectChunkedStreamProxy createForTest({
    int chunkSize = defaultChunkSize,
    Duration chunkTimeout = const Duration(seconds: 6),
  }) {
    final p = DirectChunkedStreamProxy._();
    p._chunkSize = chunkSize;
    p._chunkTimeout = chunkTimeout;
    return p;
  }

  static const int defaultChunkSize = 512 * 1024;
  int _chunkSize = defaultChunkSize;
  Duration _chunkTimeout = const Duration(seconds: 8);

  HttpServer? _server;
  Future<HttpServer>? _starting;
  HttpClient? _httpClient;
  final Map<String, DirectAudioStream> _entries = {};
  final Map<String, int> _knownTotals = {};
  final Random _rng = Random.secure();

  HttpClient _client() {
    final existing = _httpClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 4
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

  /// Registers [stream] and returns a loopback URL (`http://127.0.0.1:<port>/s/<tok>.<ext>`)
  /// suitable for ExoPlayer / mpv.
  Future<String?> register(DirectAudioStream stream) async {
    if (kIsWeb) return null;
    final srv = await _ensureServer();
    if (_entries.length >= 64) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      _knownTotals.remove(oldest);
    }
    final token = _makeToken();
    _entries[token] = stream;
    if (stream.contentLength > 0) {
      _knownTotals[token] = stream.contentLength;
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
    _knownTotals.clear();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final resp = req.response;
    resp.bufferOutput = false;
    try {
      final segs = req.uri.pathSegments;
      if (segs.length != 2 || segs[0] != 's') {
        resp.statusCode = HttpStatus.notFound;
        await resp.close();
        return;
      }
      final rawName = segs[1];
      final dot = rawName.indexOf('.');
      final token = dot > 0 ? rawName.substring(0, dot) : rawName;
      final stream = _entries[token];
      if (stream == null || stream.isExpired) {
        resp.statusCode = HttpStatus.notFound;
        await resp.close();
        return;
      }

      final rangeHdr = req.headers.value(HttpHeaders.rangeHeader);
      int reqStart = 0;
      int? reqEnd;
      bool isRangeReq = false;
      if (rangeHdr != null && rangeHdr.trim().toLowerCase().startsWith('bytes=')) {
        final spec = rangeHdr.trim().substring(6).split(',').first.trim();
        final dash = spec.indexOf('-');
        if (dash >= 0) {
          isRangeReq = true;
          final sStr = spec.substring(0, dash).trim();
          final eStr = spec.substring(dash + 1).trim();
          if (sStr.isNotEmpty) {
            reqStart = int.tryParse(sStr) ?? 0;
          }
          if (eStr.isNotEmpty) {
            reqEnd = int.tryParse(eStr);
          }
        }
      }

      int total = _knownTotals[token] ?? stream.contentLength;
      if (req.method == 'HEAD') {
        resp.headers.set(HttpHeaders.contentTypeHeader, _contentTypeFor(stream));
        resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        if (total > 0) {
          resp.contentLength = total;
        }
        resp.statusCode = HttpStatus.ok;
        await resp.close();
        return;
      }

      // Fetch first bounded chunk upstream so we know exact total length and
      // upstream status before committing response headers.
      final firstEnd = _computeChunkEnd(reqStart, reqEnd, total);
      final firstRes = await _fetchChunk(stream, reqStart, firstEnd);
      if (firstRes == null ||
          (firstRes.statusCode != HttpStatus.ok &&
              firstRes.statusCode != HttpStatus.partialContent)) {
        final code = firstRes?.statusCode ?? HttpStatus.badGateway;
        await firstRes?.drain<void>().catchError((_) {});
        resp.statusCode = code == HttpStatus.forbidden
            ? HttpStatus.forbidden
            : HttpStatus.badGateway;
        await resp.close();
        return;
      }

      final parsedTotal = _parseTotalFromContentRange(
        firstRes.headers.value(HttpHeaders.contentRangeHeader),
      );
      if (parsedTotal > 0) {
        total = parsedTotal;
        _knownTotals[token] = total;
      } else if (firstRes.statusCode == HttpStatus.ok && firstRes.contentLength > 0) {
        total = firstRes.contentLength;
        _knownTotals[token] = total;
      }

      final ct = firstRes.headers.value(HttpHeaders.contentTypeHeader);
      final safeCt = (ct != null && ct.toLowerCase().startsWith('audio/'))
          ? ct.split(';').first.trim()
          : _contentTypeFor(stream);

      resp.headers.set(HttpHeaders.contentTypeHeader, safeCt);
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');

      final effectiveEnd = total > 0
          ? ((reqEnd != null && reqEnd < total) ? reqEnd : total - 1)
          : reqEnd;

      if (isRangeReq && total > 0 && effectiveEnd != null && effectiveEnd >= reqStart) {
        resp.statusCode = HttpStatus.partialContent;
        resp.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $reqStart-$effectiveEnd/$total',
        );
        resp.contentLength = effectiveEnd - reqStart + 1;
      } else if (total > 0 && !isRangeReq) {
        resp.statusCode = HttpStatus.ok;
        resp.contentLength = total;
      } else {
        resp.statusCode = isRangeReq ? HttpStatus.partialContent : HttpStatus.ok;
      }

      // Stream the already-opened first chunk directly to the player.
      int pos = reqStart;
      final firstBytes = await _pipeResponse(firstRes, resp, maxBytes: effectiveEnd != null ? (effectiveEnd - pos + 1) : null);
      if (firstBytes < 0) return; // client disconnected
      pos += firstBytes;

      // If upstream answered 200 with full body (e.g. non-range origin), we're done.
      if (firstRes.statusCode == HttpStatus.ok) {
        await resp.close();
        return;
      }

      // Loop remaining bounded Range chunks at ~12 Mbps until EOF or requested end.
      while (true) {
        if (effectiveEnd != null && pos > effectiveEnd) break;
        if (total > 0 && pos >= total) break;
        final nextEnd = _computeChunkEnd(pos, effectiveEnd, total);
        final chunkRes = await _fetchChunk(stream, pos, nextEnd);
        if (chunkRes == null ||
            (chunkRes.statusCode != HttpStatus.partialContent &&
                chunkRes.statusCode != HttpStatus.ok)) {
          await chunkRes?.drain<void>().catchError((_) {});
          break;
        }
        final written = await _pipeResponse(
          chunkRes,
          resp,
          maxBytes: effectiveEnd != null ? (effectiveEnd - pos + 1) : null,
        );
        if (written <= 0) break;
        pos += written;
      }

      await resp.close();
    } catch (e) {
      debugPrint('DirectChunkedStreamProxy request note: $e');
      try {
        await resp.close();
      } catch (_) {}
    }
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

  Future<HttpClientResponse?> _fetchChunk(
    DirectAudioStream stream,
    int start,
    int end,
  ) async {
    try {
      final req = await _client()
          .getUrl(Uri.parse(stream.url))
          .timeout(_chunkTimeout);
      req.headers.set(HttpHeaders.userAgentHeader, stream.userAgent);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      req.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
      final res = await req.close().timeout(_chunkTimeout);
      return res;
    } catch (e) {
      debugPrint('DirectChunkedStreamProxy chunk [$start-$end] note: $e');
      return null;
    }
  }

  /// Writes [upstream] bytes into [downstream], returning bytes written or `-1`
  /// if the downstream player closed the socket (seek/skip).
  Future<int> _pipeResponse(
    HttpClientResponse upstream,
    HttpResponse downstream, {
    int? maxBytes,
  }) async {
    int written = 0;
    try {
      await for (final chunk in upstream.timeout(_chunkTimeout)) {
        if (maxBytes != null && written + chunk.length > maxBytes) {
          final sliceLen = maxBytes - written;
          if (sliceLen > 0) {
            downstream.add(chunk.sublist(0, sliceLen));
            written += sliceLen;
          }
          break;
        }
        downstream.add(chunk);
        written += chunk.length;
        if (maxBytes != null && written >= maxBytes) break;
      }
      await downstream.flush();
      return written;
    } catch (_) {
      return -1;
    }
  }
}
