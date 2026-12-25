import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/direct_youtube_stream_resolver.dart';
import 'package:lifeos_client/core/music_playback/playback_controller.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/music_library/music_formatters.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('sanitizeMusicThumbnailUrl maxSize scaling', () {
    test('scales YTM, iTunes, and Deezer down for small list icons', () {
      expect(
        sanitizeMusicThumbnailUrl(
          'https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj',
          maxSize: 96,
        ),
        'https://lh3.googleusercontent.com/abc=w240-h240-l90-rj',
      );
      expect(
        sanitizeMusicThumbnailUrl(
          'https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg',
          maxSize: 120,
        ),
        'https://is1-ssl.mzstatic.com/image/thumb/300x300bb.jpg',
      );
      expect(
        sanitizeMusicThumbnailUrl(
          'https://e-cdns-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg',
          maxSize: 150,
        ),
        'https://e-cdns-images.dzcdn.net/images/cover/abc/250x250-000000-80-0-0.jpg',
      );
    });

    test('uses medium resolution for Data Saver cards and high-res by default', () {
      expect(
        sanitizeMusicThumbnailUrl(
          'https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj',
          maxSize: 360,
        ),
        'https://lh3.googleusercontent.com/abc=w544-h544-l90-rj',
      );
      expect(
        sanitizeMusicThumbnailUrl(
          'https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg',
        ),
        'https://is1-ssl.mzstatic.com/image/thumb/1200x1200bb.jpg',
      );
    });

    test('detects 4:3 letterboxed YouTube video thumbnails', () {
      expect(
        isLetterboxedYouTubeThumb('https://i.ytimg.com/vi/abc12345678/hqdefault.jpg'),
        isTrue,
      );
      expect(
        isLetterboxedYouTubeThumb('https://i.ytimg.com/vi/abc12345678/sddefault.jpg'),
        isTrue,
      );
      expect(
        isLetterboxedYouTubeThumb('https://i.ytimg.com/vi/abc12345678/mqdefault.jpg'),
        isFalse,
      );
      expect(
        isLetterboxedYouTubeThumb(
          'https://lh3.googleusercontent.com/abc=w544-h544-l90-rj',
        ),
        isFalse,
      );
    });
  });

  group('DirectYouTubeStreamResolver Data Saver selection', () {
    final samplePayload = <String, dynamic>{
      'playabilityStatus': {'status': 'OK'},
      'streamingData': {
        'adaptiveFormats': [
          {
            'itag': 251,
            'bitrate': 136544,
            'mimeType': 'audio/webm; codecs="opus"',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=251&expire=1999999999',
          },
          {
            'itag': 250,
            'bitrate': 65508,
            'mimeType': 'audio/webm; codecs="opus"',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=250&expire=1999999999',
          },
          {
            'itag': 249,
            'bitrate': 49496,
            'mimeType': 'audio/webm; codecs="opus"',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=249&expire=1999999999',
          },
          {
            'itag': 140,
            'bitrate': 130677,
            'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
            'url': 'https://rr1.googlevideo.com/videoplayback?itag=140&expire=1999999999',
          },
        ],
      },
    };

    test('prefers itag 251 in standard mode', () {
      final stream = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        samplePayload,
        'VISIONOS',
        'test-agent',
      );
      expect(stream, isNotNull);
      expect(stream!.itag, 251);
      expect(stream.streamType, 'OPUS');
    });

    test('prefers itag 250 in Data Saver mode', () {
      final stream = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        samplePayload,
        'VISIONOS',
        'test-agent',
        dataSaver: true,
      );
      expect(stream, isNotNull);
      expect(stream!.itag, 250);
      expect(stream.bitrate, 65508);
    });

    test('falls back to itag 249 when 250 is absent in Data Saver mode', () {
      final no250Payload = <String, dynamic>{
        'playabilityStatus': {'status': 'OK'},
        'streamingData': {
          'adaptiveFormats': [
            {
              'itag': 251,
              'bitrate': 136544,
              'mimeType': 'audio/webm; codecs="opus"',
              'url': 'https://rr1.googlevideo.com/videoplayback?itag=251&expire=1999999999',
            },
            {
              'itag': 249,
              'bitrate': 49496,
              'mimeType': 'audio/webm; codecs="opus"',
              'url': 'https://rr1.googlevideo.com/videoplayback?itag=249&expire=1999999999',
            },
          ],
        },
      };
      final stream = DirectYouTubeStreamResolver.parsePlayerAudioFormat(
        no250Payload,
        'ANDROID_VR',
        'test-agent',
        dataSaver: true,
      );
      expect(stream, isNotNull);
      expect(stream!.itag, 249);
    });
  });

  group('PlaybackController Data Saver defaults and toggle', () {
    test('defaults to lookahead 1 and toggles dataSaver cleanly', () {
      final pc = PlaybackController.instance;
      expect(pc.lookaheadWindow, 1);
      final initial = pc.dataSaver;
      pc.setDataSaver(!initial);
      expect(pc.dataSaver, !initial);
      pc.toggleDataSaver();
      expect(pc.dataSaver, initial);
    });

    test('precacheTrack is a no-op while Data Saver is enabled', () {
      final pc = PlaybackController.instance;
      final initial = pc.dataSaver;
      pc.setDataSaver(true);
      expect(() => pc.precacheTrack('dQw4w9WgXcQ', prefetch: true), returnsNormally);
      pc.setDataSaver(initial);
    });
  });
}
