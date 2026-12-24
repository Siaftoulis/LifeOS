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

    test('falls back across clients when probe returns 403 and caches working URL', () async {
      var playerCalls = 0;
      var probeCalls = 0;
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          playerCalls++;
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final cname = body['context']['client']['clientName'] as String;
          final streamUrl = cname == 'VISIONOS'
              ? 'https://rr1.example.invalid/forbidden'
              : 'https://rr2.example.invalid/ok';
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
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
          );
        }
        probeCalls++;
        if (req.url.host == 'rr1.example.invalid') {
          return http.Response('forbidden', 403);
        }
        expect(req.headers['Range'], 'bytes=0-63');
        return http.Response.bytes(List<int>.filled(64, 1), 206);
      });

      final resolver = DirectYouTubeStreamResolver(client: client);
      final first = await resolver.resolve('1Ba3fOvlruU');
      expect(first, isNotNull);
      expect(first!.clientName, 'ANDROID_VR');
      expect(first.url, 'https://rr2.example.invalid/ok');
      expect(playerCalls, 2);
      expect(probeCalls, 2);

      // Second lookup hits in-memory cache with zero network requests.
      final second = await resolver.resolve('1Ba3fOvlruU');
      expect(second?.url, first.url);
      expect(playerCalls, 2);
      expect(probeCalls, 2);
    });
  });
}
