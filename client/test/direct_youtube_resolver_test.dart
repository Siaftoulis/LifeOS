import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lifeos_client/core/music_playback/direct_chunked_stream_proxy.dart';
import 'package:lifeos_client/core/music_playback/direct_youtube_stream_resolver.dart';

void main() {
  group('DirectYouTubeStreamResolver', () {
    test('validates 11-character YouTube video IDs accurately', () {
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('1Ba3fOvlruU'), isTrue);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('dQw4w9WgXcQ'), isTrue);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('phone_42'), isFalse);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('local_abc12'), isFalse);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('short'), isFalse);
      expect(DirectYouTubeStreamResolver.isYouTubeVideoId('bad/id?1234'), isFalse);
    });

    test('prefers unciphered itag 251 Opus and captures contentLength + mimeType', () {
      final futureEpoch =
          (DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000);
      final parsed = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        {
          'playabilityStatus': {'status': 'OK'},
          'streamingData': {
            'adaptiveFormats': [
              {
                'itag': 18,
                'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
                'bitrate': 500000,
                'url': 'https://example.invalid/video',
              },
              {
                'itag': 140,
                'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                'bitrate': 129000,
                'contentLength': '123456',
                'url': 'https://example.invalid/aac?expire=$futureEpoch',
              },
              {
                'itag': 251,
                'mimeType': 'audio/webm; codecs="opus"',
                'bitrate': 140000,
                'contentLength': '3433755',
                'url': 'https://example.invalid/opus?expire=$futureEpoch',
              },
              {
                'itag': 251,
                'mimeType': 'audio/webm; codecs="opus"',
                'bitrate': 180000,
                'signatureCipher': 's=abc&url=https://example.invalid/cipher',
              },
            ],
          },
        },
        'IOS',
        'TestUA/1.0',
      );

      expect(parsed, isNotNull);
      expect(parsed!.itag, 251);
      expect(parsed.streamType, 'OPUS');
      expect(parsed.contentLength, 3433755);
      expect(parsed.mimeType, 'audio/webm; codecs="opus"');
      expect(parsed.url, contains('/opus'));
      expect(parsed.headers, {'User-Agent': 'TestUA/1.0'});
      expect(parsed.isExpired, isFalse);

      final unplayable = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        {
          'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
          'streamingData': {'adaptiveFormats': []},
        },
        'ANDROID_VR',
        'TestUA/1.0',
      );
      expect(unplayable, isNull);
    });

    test('fetches visitorData, attaches client-id headers, falls back IOS->ANDROID, and caches metadata', () async {
      var visitorCalls = 0;
      var playerCalls = 0;
      var probeCalls = 0;
      final fakeVisitor = 'Cgs4OUVrS29GQXczayi3jsPZBkgBYp1234567890';
      final client = MockClient((req) async {
        if (req.url.path == '/sw.js_data') {
          visitorCalls++;
          return http.Response(')]}\'["$fakeVisitor"]', 200);
        }
        if (req.method == 'POST') {
          playerCalls++;
          expect(req.headers['X-Goog-Visitor-Id'], fakeVisitor);
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final clientObj = body['context']['client'] as Map<String, dynamic>;
          expect(clientObj['visitorData'], fakeVisitor);
          final cname = clientObj['clientName'] as String;
          expect(req.headers['X-YouTube-Client-Name'], cname == 'IOS' ? '5' : '3');
          final streamUrl = cname == 'IOS'
              ? 'https://rr1.example.invalid/forbidden'
              : 'https://rr2.example.invalid/ok';
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'videoDetails': {
                'title': 'Τόσα γράμματα',
                'author': 'Giannis Parios - Topic',
                'lengthSeconds': '217',
                'thumbnail': {
                  'thumbnails': [
                    {'url': 'https://img.example.invalid/small.jpg', 'width': 120},
                    {'url': 'https://img.example.invalid/large.jpg', 'width': 640},
                  ],
                },
              },
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 251,
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 142000,
                    'contentLength': '3637732',
                    'url': streamUrl,
                  },
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        probeCalls++;
        if (req.url.host == 'rr1.example.invalid') {
          return http.Response('forbidden', 403);
        }
        expect(req.headers['Range'], 'bytes=0-1023');
        return http.Response.bytes(List<int>.filled(64, 1), 206);
      });

      final resolver = DirectYouTubeStreamResolver(client: client);
      final first = await resolver.resolve('tNIw47J-7MI');
      expect(first, isNotNull);
      expect(first!.clientName, 'ANDROID');
      expect(first.url, 'https://rr2.example.invalid/ok');
      expect(first.contentLength, 3637732);
      expect(first.title, 'Τόσα γράμματα');
      expect(first.artist, 'Giannis Parios');
      expect(first.durationSec, 217);
      expect(first.thumbnailUrl, 'https://img.example.invalid/large.jpg');
      expect(visitorCalls, 1);
      expect(playerCalls, 2);
      expect(probeCalls, 2);

      final meta = resolver.getCachedMetadata('tNIw47J-7MI');
      expect(meta?.title, 'Τόσα γράμματα');
      expect(meta?.artist, 'Giannis Parios');

      final second = await resolver.resolve('tNIw47J-7MI');
      expect(second?.url, first.url);
      expect(visitorCalls, 1);
      expect(playerCalls, 2);
      expect(probeCalls, 2);
    });

    test('detects placeholder Track <id> titles and Unknown Artist labels accurately', () {
      expect(DirectYouTubeStreamResolver.isPlaceholderTitle('Track tNIw47J-7MI', 'tNIw47J-7MI'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderTitle('tNIw47J-7MI', 'tNIw47J-7MI'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderTitle('Τόσα γράμματα', 'tNIw47J-7MI'), isFalse);
      expect(DirectYouTubeStreamResolver.isPlaceholderArtist('Unknown Artist'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderArtist('<unknown>'), isTrue);
      expect(DirectYouTubeStreamResolver.isPlaceholderArtist('Giannis Parios'), isFalse);
    });
  });

  group('DirectChunkedStreamProxy', () {
    test('translates open-ended and ranged GETs into bounded upstream Range chunks', () async {
      final fullPayload = List<int>.generate(12288, (i) => i % 251);
      final seenRanges = <String>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        if (rng == null || !rng.startsWith('bytes=')) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        seenRanges.add(rng);
        final parts = rng.substring(6).split('-');
        final start = int.parse(parts[0]);
        final end = int.parse(parts[1]);
        final slice = fullPayload.sublist(start, end + 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'audio/webm');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${fullPayload.length}',
        );
        req.response.contentLength = slice.length;
        req.response.add(slice);
        await req.response.close();
      });

      final proxy = DirectChunkedStreamProxy.createForTest(chunkSize: 4096);
      addTearDown(proxy.dispose);

      final proxyUrl = await proxy.register(DirectAudioStream(
        url: 'http://127.0.0.1:${upstream.port}/videoplayback',
        userAgent: 'TestUA/1.0',
        streamType: 'OPUS',
        bitrate: 140000,
        itag: 251,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        clientName: 'IOS',
        mimeType: 'audio/webm; codecs="opus"',
        contentLength: fullPayload.length,
      ));
      expect(proxyUrl, isNotNull);
      expect(proxyUrl!, endsWith('.webm'));

      // 1. Open-ended GET (ExoPlayer NO_RANGE) -> receives full 12KB via 3 x 4KB chunks.
      final fullResp = await http.get(Uri.parse(proxyUrl));
      expect(fullResp.statusCode, 200);
      expect(fullResp.headers['content-type'], 'audio/webm');
      expect(fullResp.bodyBytes, equals(fullPayload));
      expect(seenRanges, ['bytes=0-4095', 'bytes=4096-8191', 'bytes=8192-12287']);

      // 2. Partial byte range GET -> HTTP 206 with exact slice.
      seenRanges.clear();
      final partialResp = await http.get(
        Uri.parse(proxyUrl),
        headers: {'Range': 'bytes=2000-9999'},
      );
      expect(partialResp.statusCode, 206);
      expect(partialResp.headers['content-range'], 'bytes 2000-9999/12288');
      expect(partialResp.bodyBytes, equals(fullPayload.sublist(2000, 10000)));
      expect(seenRanges, ['bytes=2000-6095', 'bytes=6096-9999']);
    });
  });
}
