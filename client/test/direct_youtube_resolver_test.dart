import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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

    test('prefers unciphered itag 251 Opus and skips cipher/non-OK payloads', () {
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
                'url': 'https://example.invalid/aac?expire=$futureEpoch',
              },
              {
                'itag': 251,
                'mimeType': 'audio/webm; codecs="opus"',
                'bitrate': 140000,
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
        'VISIONOS',
        'TestUA/1.0',
      );

      expect(parsed, isNotNull);
      expect(parsed!.itag, 251);
      expect(parsed.streamType, 'OPUS');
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

    test('falls back across IOS/ANDROID clients when probe returns 403 and retains videoDetails metadata', () async {
      var playerCalls = 0;
      var probeCalls = 0;
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          playerCalls++;
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final cname = body['context']['client']['clientName'] as String;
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
      expect(first.title, 'Τόσα γράμματα');
      expect(first.artist, 'Giannis Parios');
      expect(first.durationSec, 217);
      expect(first.thumbnailUrl, 'https://img.example.invalid/large.jpg');
      expect(playerCalls, 2);
      expect(probeCalls, 2);

      // Metadata is also cached independently.
      final meta = resolver.getCachedMetadata('tNIw47J-7MI');
      expect(meta?.title, 'Τόσα γράμματα');
      expect(meta?.artist, 'Giannis Parios');

      // Second lookup hits in-memory cache with zero network requests.
      final second = await resolver.resolve('tNIw47J-7MI');
      expect(second?.url, first.url);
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
}
