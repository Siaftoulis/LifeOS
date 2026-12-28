import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/playback_controller.dart';
import 'package:lifeos_client/core/music_playback/playback_engine_io.dart';

void main() {
  group('PlaybackController mid-track recovery helpers', () {
    test('computeRecoveryTargetMs prefers recent seek target and applies rewind guard', () {
      expect(
        PlaybackController.computeRecoveryTargetMs(
          lastKnownPosition: const Duration(seconds: 52),
          pendingSeekTarget: const Duration(seconds: 120),
          hasRecentSeek: true,
        ),
        119700,
      );
      expect(
        PlaybackController.computeRecoveryTargetMs(
          lastKnownPosition: const Duration(seconds: 52),
          pendingSeekTarget: const Duration(seconds: 120),
          hasRecentSeek: false,
        ),
        51700,
      );
      expect(
        PlaybackController.computeRecoveryTargetMs(
          lastKnownPosition: const Duration(milliseconds: 150),
          hasRecentSeek: false,
        ),
        0,
      );
      expect(
        PlaybackController.computeRecoveryTargetMs(
          lastKnownPosition: Duration.zero,
          hasRecentSeek: false,
        ),
        0,
      );
    });

    test('shouldResumeOnIdlePlay resumes only for same track past threshold', () {
      expect(
        PlaybackController.shouldResumeOnIdlePlay(
          currentTrackId: 'abc12345678',
          lastKnownTrackId: 'abc12345678',
          lastKnownPosition: const Duration(seconds: 52),
        ),
        isTrue,
      );
      expect(
        PlaybackController.shouldResumeOnIdlePlay(
          currentTrackId: 'abc12345678',
          lastKnownTrackId: 'abc12345678',
          lastKnownPosition: const Duration(milliseconds: 1200),
        ),
        isFalse,
      );
      expect(
        PlaybackController.shouldResumeOnIdlePlay(
          currentTrackId: 'abc12345678',
          lastKnownTrackId: 'xyz98765432',
          lastKnownPosition: const Duration(seconds: 52),
        ),
        isFalse,
      );
      expect(
        PlaybackController.shouldResumeOnIdlePlay(
          currentTrackId: '',
          lastKnownTrackId: '',
          lastKnownPosition: const Duration(seconds: 52),
        ),
        isFalse,
      );
    });

    test('chooseMidTrackRecoveryAction refreshes direct first, then server fallback, then stops', () {
      expect(
        PlaybackController.chooseMidTrackRecoveryAction(
          attemptCount: 0,
          hasServerAccess: true,
        ),
        RecoveryAction.refreshDirect,
      );
      expect(
        PlaybackController.chooseMidTrackRecoveryAction(
          attemptCount: 1,
          hasServerAccess: true,
        ),
        RecoveryAction.fallbackServer,
      );
      expect(
        PlaybackController.chooseMidTrackRecoveryAction(
          attemptCount: 1,
          hasServerAccess: false,
        ),
        RecoveryAction.stop,
      );
      expect(
        PlaybackController.chooseMidTrackRecoveryAction(
          attemptCount: 2,
          hasServerAccess: true,
        ),
        RecoveryAction.stop,
      );
    });

    test('PlaybackEngine.setUrl accepts optional initialPosition parameter', () {
      // Compile-time contract test verifying the named parameter stays wired.
      final Future<void> Function(
        String url, {
        bool autoPlay,
        Duration timeout,
        Map<String, String>? headers,
        Duration? initialPosition,
      }) fn = PlaybackEngine().setUrl;
      expect(fn, isNotNull);
    });
  });
}
