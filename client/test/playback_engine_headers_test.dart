import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/playback_engine_io.dart';

void main() {
  group('PlaybackEngine.headersForUrl', () {
    test('attaches Bearer token for configured daemon /api/ URLs', () {
      final headers = PlaybackEngine.headersForUrl(
        'https://pds-laptop-old.husky-forel.ts.net/api/v1/music/stream/?id=abc',
        null,
        daemonUrl: 'https://pds-laptop-old.husky-forel.ts.net',
        authToken: 'secret-jwt',
      );
      expect(headers, {'Authorization': 'Bearer secret-jwt'});
    });

    test('attaches Bearer token for relative /api/ URLs', () {
      final headers = PlaybackEngine.headersForUrl(
        '/api/v1/music/ytstream/stream?id=H9NJenpBV2I&proxy=true',
        const {'Range': 'bytes=0-1'},
        daemonUrl: 'https://pds-laptop-old.husky-forel.ts.net',
        authToken: 'secret-jwt',
      );
      expect(headers, {
        'Range': 'bytes=0-1',
        'Authorization': 'Bearer secret-jwt',
      });
    });

    test('preserves caller Authorization header if already set', () {
      final headers = PlaybackEngine.headersForUrl(
        'https://pds-laptop-old.husky-forel.ts.net/api/v1/music/stream/?id=abc',
        const {'authorization': 'Bearer custom'},
        daemonUrl: 'https://pds-laptop-old.husky-forel.ts.net',
        authToken: 'secret-jwt',
      );
      expect(headers, {'authorization': 'Bearer custom'});
    });

    test('never leaks Bearer token to external hosts or spoofed prefixes', () {
      for (final external in [
        'https://rr1---sn-abcd.googlevideo.com/videoplayback?id=1',
        'https://www.youtube.com/watch?v=H9NJenpBV2I',
        'https://pds-laptop-old.husky-forel.ts.net.evil.com/api/v1/music/stream/?id=abc',
        'http://192.168.1.3:50051/api/v1/music/stream/?id=abc',
      ]) {
        final orig = const {'User-Agent': 'test'};
        final headers = PlaybackEngine.headersForUrl(
          external,
          orig,
          daemonUrl: 'https://pds-laptop-old.husky-forel.ts.net',
          authToken: 'secret-jwt',
        );
        expect(headers, orig, reason: 'leaked token to $external');
      }
    });

    test('omits Authorization header when token is empty', () {
      final headers = PlaybackEngine.headersForUrl(
        'https://pds-laptop-old.husky-forel.ts.net/api/v1/music/stream/?id=abc',
        null,
        daemonUrl: 'https://pds-laptop-old.husky-forel.ts.net',
        authToken: '',
      );
      expect(headers, isNull);
    });
  });
}
