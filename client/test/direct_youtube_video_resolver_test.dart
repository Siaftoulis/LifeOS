import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/direct_youtube_video_resolver.dart';

void main() {
  group('DirectYouTubeVideoResolver', () {
    test('prefers HLS manifest and decorates with pot and cpn', () {
      final parsed = DirectYouTubeVideoResolver.parseForTest(
        {
          'playabilityStatus': {'status': 'OK'},
          'videoDetails': {
            'title': 'Demo Video',
            'author': 'LifeOS',
            'lengthSeconds': '120',
            'isLive': false,
          },
          'streamingData': {
            'hlsManifestUrl':
                'https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1999999999/id/abc/index.m3u8',
            'formats': [
              {
                'itag': 18,
                'height': 360,
                'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
                'url': 'https://rr1---sn.googlevideo.com/videoplayback?expire=1999999999',
              },
            ],
          },
        },
        clientName: 'MWEB',
        poToken: 'TEST_POT_TOKEN',
        cpn: 'CPN1234567890123',
      );

      expect(parsed, isNotNull);
      expect(parsed!.isHls, isTrue);
      expect(parsed.isDashMpd, isFalse);
      expect(parsed.url, contains('pot=TEST_POT_TOKEN'));
      expect(parsed.url, contains('cpn=CPN1234567890123'));
    });

    test('falls back to muxed avc1 MP4 and rejects untrusted/ciphered formats', () {
      final parsed = DirectYouTubeVideoResolver.parseForTest({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {'title': 'Muxed', 'lengthSeconds': '90'},
        'streamingData': {
          'formats': [
            {
              'itag': 22,
              'height': 720,
              'mimeType': 'video/mp4; codecs="avc1.64001F, mp4a.40.2"',
              'signatureCipher': 's=bad',
              'url': 'https://rr1---sn.googlevideo.com/videoplayback?id=cipher',
            },
            {
              'itag': 18,
              'height': 360,
              'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
              'url': 'https://evil.example.com/video.mp4',
            },
            {
              'itag': 18,
              'height': 360,
              'mimeType': 'video/mp4; codecs="avc1.42001E, mp4a.40.2"',
              'url': 'https://rr2---sn.googlevideo.com/videoplayback?expire=1999999999',
            },
          ],
        },
      });

      expect(parsed, isNotNull);
      expect(parsed!.isHls, isFalse);
      expect(parsed.isDashMpd, isFalse);
      expect(parsed.qualityLabel, '360p MP4');
      expect(parsed.url, contains('rr2---sn.googlevideo.com'));
    });

    test('builds static two-AdaptationSet DASH MPD XML from adaptiveFormats', () {
      final parsed = DirectYouTubeVideoResolver.parseForTest({
        'playabilityStatus': {'status': 'OK'},
        'videoDetails': {'title': 'DASH Video', 'lengthSeconds': '180'},
        'streamingData': {
          'adaptiveFormats': [
            {
              'itag': 136,
              'width': 1280,
              'height': 720,
              'bitrate': 1500000,
              'mimeType': 'video/mp4; codecs="avc1.4d401f"',
              'approxDurationMs': '180000',
              'initRange': {'start': '0', 'end': '739'},
              'indexRange': {'start': '740', 'end': '1200'},
              'url': 'https://rr3---sn.googlevideo.com/videoplayback?id=v&expire=1999999999',
            },
            {
              'itag': 140,
              'bitrate': 128000,
              'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
              'audioSampleRate': '44100',
              'audioChannels': 2,
              'approxDurationMs': '180000',
              'initRange': {'start': '0', 'end': '631'},
              'indexRange': {'start': '632', 'end': '900'},
              'url': 'https://rr3---sn.googlevideo.com/videoplayback?id=a&expire=1999999999',
            },
          ],
        },
      });

      expect(parsed, isNotNull);
      expect(parsed!.isDashMpd, isTrue);
      expect(parsed.qualityLabel, '720p DASH');
      final xml = DirectYouTubeVideoResolver.buildVideoDashMpdXml(
        video: parsed.videoDash!,
        audio: parsed.audioDash!,
      );
      expect(xml, contains('contentType="video"'));
      expect(xml, contains('contentType="audio"'));
      expect(xml, contains('width="1280" height="720"'));
      expect(xml, contains('indexRange="740-1200"'));
      expect(xml, contains('indexRange="632-900"'));
      expect(xml, contains('rr3---sn.googlevideo.com'));
    });
  });
}
