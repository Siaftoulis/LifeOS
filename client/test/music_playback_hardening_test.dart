import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/playback_controller.dart';
import 'package:lifeos_client/core/music_playback/playback_engine_io.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';

void main() {
  group('Music playback hardening (#6, #7, #8, #9, #10, #11)', () {
    test('PlaybackEngine never treats uninitialized standby as ready (#9)', () async {
      final engine = PlaybackEngine();
      const url = 'http://localhost:50051/api/v1/music/ytstream/stream?id=abc&proxy=true';

      expect(engine.preloadedUrl, isNull);
      expect(engine.isStandbyReadyFor(url), isFalse);
      expect(await engine.switchToStandbyIfPreloaded(url), isFalse);
      expect(
        await engine.startCrossfade(
          duration: const Duration(seconds: 4),
          expectedUrl: url,
        ),
        isFalse,
      );
      expect(engine.isCrossfading, isFalse);
    });

    test('PlaybackEngine remembers repeat-one setting across lifecycle (#10)', () async {
      final engine = PlaybackEngine();
      expect(engine.repeatOne, isFalse);
      await engine.setRepeatOne(true);
      expect(engine.repeatOne, isTrue);
      await engine.setRepeatOne(false);
      expect(engine.repeatOne, isFalse);
    });

    test('PlaybackEngine cancelCrossfade clears crossfade flag safely (#7)', () {
      final engine = PlaybackEngine();
      var notified = false;
      engine.onCrossfadeChanged = (_) => notified = true;
      engine.cancelCrossfade();
      expect(engine.isCrossfading, isFalse);
      expect(notified, isFalse);
    });

    test('PlaybackController playbackError and clearPlaybackError work (#8)', () {
      final pc = PlaybackController.instance;
      pc.clearPlaybackError();
      expect(pc.playbackError, isNull);
      expect(PlaybackController.loadTimeout, const Duration(seconds: 15));
      expect(PlaybackController.maxConsecutiveAutoSkips, 2);
    });

    test('PlaybackController does not emit .m4a suffix in resolved URLs (#11)', () {
      final pc = PlaybackController.instance;
      final item = const PlaybackItem(
        id: 'dQw4w9WgXcQ',
        url: '',
        title: 'Test',
        artist: 'Artist',
      );
      final resolved = pc.resolvePlaybackUrlForTest(item);
      expect(resolved, isNot(contains('stream.m4a')));
    });
  });
}
