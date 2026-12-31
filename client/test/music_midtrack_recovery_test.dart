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

    test('resolveSeekGuardPosition suppresses stale 38s echoes after seeking to 4s', () {
      final now = DateTime(2026, 12, 31, 12, 0, 0);
      final guardUntil = now.add(const Duration(milliseconds: 1600));

      // Stale 38s tick arriving right after seeking to 4s must be ignored.
      final stale = PlaybackController.resolveSeekGuardPosition(
        incomingPosition: const Duration(seconds: 38),
        guardTarget: const Duration(seconds: 4),
        guardUntil: guardUntil,
        now: now.add(const Duration(milliseconds: 200)),
      );
      expect(stale.accepted, isFalse);
      expect(stale.clearGuard, isFalse);

      // Tick landing near 4s clears the guard and updates position.
      final landed = PlaybackController.resolveSeekGuardPosition(
        incomingPosition: const Duration(milliseconds: 4600),
        guardTarget: const Duration(seconds: 4),
        guardUntil: guardUntil,
        now: now.add(const Duration(milliseconds: 400)),
      );
      expect(landed.accepted, isTrue);
      expect(landed.clearGuard, isTrue);

      // Expired guard always accepts and clears.
      final expired = PlaybackController.resolveSeekGuardPosition(
        incomingPosition: const Duration(seconds: 12),
        guardTarget: const Duration(seconds: 4),
        guardUntil: guardUntil,
        now: guardUntil.add(const Duration(milliseconds: 1)),
      );
      expect(expired.accepted, isTrue);
      expect(expired.clearGuard, isTrue);

      // Unguarded playback accepts normally.
      final unguarded = PlaybackController.resolveSeekGuardPosition(
        incomingPosition: const Duration(seconds: 19),
        guardTarget: null,
        guardUntil: null,
        now: now,
      );
      expect(unguarded.accepted, isTrue);
      expect(unguarded.clearGuard, isFalse);
    });
  });
}
