import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lifeos_client/core/music_playback/direct_youtube_stream_resolver.dart';
import 'package:lifeos_client/core/music_playback/playback_controller.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';
import 'package:lifeos_client/core/music_playback/po_token_manager.dart';
import 'package:lifeos_client/core/repositories/models/music_models.dart';
import 'package:lifeos_client/core/repositories/music_repository.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/music_library/poweramp_now_playing_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  @override
  PlayerState get playerState => PlayerState(false, ProcessingState.idle);

  @override
  bool get playing => false;

  @override
  ProcessingState get processingState => ProcessingState.idle;

  @override
  Duration get position => Duration.zero;

  @override
  Duration? get duration => const Duration(minutes: 3);

  @override
  double get volume => 1.0;

  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration?> get durationStream => const Stream.empty();

  @override
  Stream<double> get volumeStream => const Stream.empty();

  @override
  Future<void> dispose() async {}
}

List<PlaybackItem> _buildQueue(int count, {String prefix = 'trk'}) {
  return List.generate(
    count,
    (i) => PlaybackItem(
      id: '${prefix}_${i.toString().padLeft(3, '0')}',
      url: 'https://example.invalid/stream/$i',
      title: 'Stress Track $i',
      artist: 'Artist $i',
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  MusicRepository.instance.dispose();

  final pc = PlaybackController.instance;

  setUp(() {
    pc.loadTrackOverrideForTest = null;
    pc.radioFetcherForTest = null;
    pc.rapidSkipCoalesceDelayForTest = null;
    pc.rapidSkipBurstWindowForTest = null;
    pc.clearQueue();
    pc.setInfiniteRadio(false);
    pc.setShuffle(false);
    pc.setRepeat(PlaybackRepeat.off);
    pc.setDataSaver(true);
    DirectYouTubeStreamResolver.instance.clearCache();
  });

  tearDown(() {
    pc.loadTrackOverrideForTest = null;
    pc.radioFetcherForTest = null;
    pc.rapidSkipCoalesceDelayForTest = null;
    pc.rapidSkipBurstWindowForTest = null;
    pc.clearQueue();
    DirectYouTubeStreamResolver.instance.clearCache();
  });

  group('Stress: Rapid Next / Previous / Cover-Swipe Burst Coalescing', () {
    test('50 rapid track switches coalesce into <=2 loads and settle on exact final index', () async {
      final loadedIds = <String>[];
      pc.rapidSkipBurstWindowForTest = const Duration(milliseconds: 500);
      pc.rapidSkipCoalesceDelayForTest = const Duration(milliseconds: 40);
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {
        loadedIds.add(item.id);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      };

      final q = _buildQueue(40);
      pc.setQueue(q, currentIndex: 0);

      // Fire 25 nexts, 10 prevs, 15 cover swipes rapidly without awaiting intermediate loads.
      final futures = <Future<void>>[];
      for (int i = 0; i < 25; i++) {
        futures.add(pc.next());
      }
      for (int i = 0; i < 10; i++) {
        futures.add(pc.previous(forcePreviousTrack: true));
      }
      // After 25 next (index 25) and 10 prev (index 15), cover-swipe through 16..30.
      for (int i = 16; i <= 30; i++) {
        futures.add(pc.playFromCoverSwipe(i));
      }

      // Synchronous frame-0 index must already be at the final target (30)!
      expect(pc.currentIndex, 30);
      expect(pc.currentItem?.id, q[30].id);

      await Future.wait(futures);

      expect(pc.currentIndex, 30);
      expect(pc.playbackError, isNull);
      expect(pc.isLoading, isFalse);
      // Only the initial un-coalesced tap (index 1) + the final coalesced index (30) should load.
      expect(loadedIds.length, lessThanOrEqualTo(2));
      expect(loadedIds.last, q[30].id);
    });

    test('out-of-order slow async loads from skipped tracks never clobber the active track', () async {
      final c0 = Completer<void>();
      final c1 = Completer<void>();
      pc.rapidSkipCoalesceDelayForTest = Duration.zero;
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {
        if (idx == 0) return c0.future;
        if (idx == 1) return c1.future;
        // Track 2 succeeds immediately.
      };

      final q = _buildQueue(5);
      pc.setQueue(q, currentIndex: 0);

      final f0 = pc.playAt(0);
      final f1 = pc.playAt(1);
      final f2 = pc.playAt(2);
      await f2;

      expect(pc.currentIndex, 2);
      expect(pc.isLoading, isFalse);
      expect(pc.playbackError, isNull);

      // Now stale loads 0 (throws error) and 1 (completes late) finish out-of-order.
      c0.completeError(StateError('Stale track 0 failed'));
      c1.complete();
      await Future.wait([f0, f1]);

      // Track 2 must remain completely healthy and untouched.
      expect(pc.currentIndex, 2);
      expect(pc.playbackError, isNull);
      expect(pc.isLoading, isFalse);
      expect(pc.isPlaying, isTrue);
    });
  });

  group('Previous Track Navigation & Shuffle History', () {
    test('shouldRestartCurrentTrackOnPrevious handles >3s, loading, error, double-tap & force flags', () {
      final now = DateTime(2027, 1, 1, 12, 0, 0);

      // Playing cleanly at 12s -> restart current track.
      expect(
        PlaybackController.shouldRestartCurrentTrackOnPrevious(
          forcePreviousTrack: false,
          isLoadingTrack: false,
          hadError: false,
          playerIdle: false,
          currentPosition: const Duration(seconds: 12),
          seekGuardTarget: null,
          seekGuardUntil: null,
          now: now,
        ),
        isTrue,
      );

      // Playing at 2.5s -> jump to previous track.
      expect(
        PlaybackController.shouldRestartCurrentTrackOnPrevious(
          forcePreviousTrack: false,
          isLoadingTrack: false,
          hadError: false,
          playerIdle: false,
          currentPosition: const Duration(milliseconds: 2500),
          seekGuardTarget: null,
          seekGuardUntil: null,
          now: now,
        ),
        isFalse,
      );

      // While next track is loading, stale outgoing player pos (45s) MUST NOT trap Previous!
      expect(
        PlaybackController.shouldRestartCurrentTrackOnPrevious(
          forcePreviousTrack: false,
          isLoadingTrack: true,
          hadError: false,
          playerIdle: false,
          currentPosition: const Duration(seconds: 45),
          seekGuardTarget: null,
          seekGuardUntil: null,
          now: now,
        ),
        isFalse,
      );

      // Double-tap Previous right after restarting to 0:00 (while ExoPlayer still reports stale 45s).
      expect(
        PlaybackController.shouldRestartCurrentTrackOnPrevious(
          forcePreviousTrack: false,
          isLoadingTrack: false,
          hadError: false,
          playerIdle: false,
          currentPosition: const Duration(seconds: 45),
          seekGuardTarget: Duration.zero,
          seekGuardUntil: now.add(const Duration(milliseconds: 1400)),
          now: now,
        ),
        isFalse,
      );

      // Force previous (cover swipe / mini-player swipe right) ignores elapsed position.
      expect(
        PlaybackController.shouldRestartCurrentTrackOnPrevious(
          forcePreviousTrack: true,
          isLoadingTrack: false,
          hadError: false,
          playerIdle: false,
          currentPosition: const Duration(minutes: 2),
          seekGuardTarget: null,
          seekGuardUntil: null,
          now: now,
        ),
        isFalse,
      );

      // Track had error -> never trap user trying to go back.
      expect(
        PlaybackController.shouldRestartCurrentTrackOnPrevious(
          forcePreviousTrack: false,
          isLoadingTrack: false,
          hadError: true,
          playerIdle: false,
          currentPosition: const Duration(seconds: 30),
          seekGuardTarget: null,
          seekGuardUntil: null,
          now: now,
        ),
        isFalse,
      );
    });

    test('Shuffle previous walks back exact play history stack and never picks self when empty', () async {
      pc.rapidSkipCoalesceDelayForTest = Duration.zero;
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {};

      final q = _buildQueue(12, prefix: 'shuf');
      pc.setQueue(q, currentIndex: 0);
      pc.setShuffle(true);

      final visited = <String>[q[0].id];
      for (int step = 0; step < 5; step++) {
        await pc.next();
        visited.add(pc.currentItem!.id);
      }

      expect(pc.playHistoryIdsForTest.length, 5);

      // Stepping backward 5 times must rewind the exact shuffle trail!
      for (int back = 4; back >= 0; back--) {
        await pc.previous(forcePreviousTrack: true);
        expect(pc.currentItem!.id, visited[back]);
      }

      expect(pc.playHistoryIdsForTest, isEmpty);

      // Once history is empty, Shuffle Previous must NEVER return the current index itself.
      for (int i = 0; i < 30; i++) {
        final beforeIdx = pc.currentIndex;
        final prevIdx = pc.computePreviousIndex(fromIndex: beforeIdx);
        expect(prevIdx, isNotNull);
        expect(prevIdx, isNot(beforeIdx));
      }
    });

    test('Repeat Off vs Repeat All boundary at index 0', () {
      final q = _buildQueue(4, prefix: 'rep');
      pc.setQueue(q, currentIndex: 0);
      pc.setShuffle(false);

      pc.setRepeat(PlaybackRepeat.off);
      expect(pc.computePreviousIndex(fromIndex: 0), 0);

      pc.setRepeat(PlaybackRepeat.all);
      expect(pc.computePreviousIndex(fromIndex: 0), 3);
    });
  });

  group('Unplayable Tracks: Fast-Fail & Bounded Auto-Skip', () {
    test('parseTerminalUnplayableReason classifies permanent vs transient errors accurately', () {
      expect(
        DirectYouTubeStreamResolver.parseTerminalUnplayableReason({
          'playabilityStatus': {'status': 'OK'},
        }),
        isNull,
      );
      expect(
        DirectYouTubeStreamResolver.parseTerminalUnplayableReason({
          'playabilityStatus': {
            'status': 'ERROR',
            'reason': 'Video unavailable',
          },
        }),
        'Video unavailable',
      );
      expect(
        DirectYouTubeStreamResolver.parseTerminalUnplayableReason({
          'playabilityStatus': {
            'status': 'UNPLAYABLE',
            'reason': 'This video contains content from UMG, who has blocked it in your country',
          },
        }),
        contains('blocked it'),
      );
      // Anti-bot challenge is transient — MUST return null so fallbacks still run!
      expect(
        DirectYouTubeStreamResolver.parseTerminalUnplayableReason({
          'playabilityStatus': {
            'status': 'LOGIN_REQUIRED',
            'reason': 'Sign in to confirm you’re not a bot',
          },
        }),
        isNull,
      );
    });

    test('DirectYouTubeStreamResolver fast-fails terminal ERROR without calling WEB_SAFARI or server fallback', () async {
      var httpCalls = 0;
      var safariCalls = 0;
      var serverCalls = 0;

      final poMgr = PoTokenManager(
        enablePersistence: false,
        serverFetcher: ({String? videoId, required bool forceRefresh}) async => null,
      );
      final client = MockClient((req) async {
        httpCalls++;
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        final cname = body['context']['client']['clientName'] as String;
        if (cname == 'WEB') safariCalls++;
        return http.Response(
          jsonEncode({
            'playabilityStatus': {
              'status': 'ERROR',
              'reason': 'This video is private',
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final resolver = DirectYouTubeStreamResolver(
        client: client,
        enableVisitorData: false,
        poTokenManager: poMgr,
        serverDirectUrlFetcher: (videoId, {required bool refresh}) async {
          serverCalls++;
          return null;
        },
      );

      final res1 = await resolver.resolve('deadVideo01');
      expect(res1, isNull);
      expect(safariCalls, 0);
      expect(serverCalls, 0);
      expect(resolver.getUnplayableReason('deadVideo01'), 'This video is private');

      // Second lookup hits 0ms negative cache with ZERO additional HTTP requests.
      final callsBeforeSecond = httpCalls;
      final res2 = await resolver.resolve('deadVideo01');
      expect(res2, isNull);
      expect(httpCalls, callsBeforeSecond);

      // Explicit evict (e.g. user Retry button) clears negative cache.
      resolver.evict('deadVideo01');
      expect(resolver.getUnplayableReason('deadVideo01'), isNull);
    });

    test('DirectYouTubeStreamResolver enforces totalResolveTimeout cap on hanging upstream', () async {
      final poMgr = PoTokenManager(
        enablePersistence: false,
        serverFetcher: ({String? videoId, required bool forceRefresh}) async => null,
      );
      final neverComplete = Completer<http.Response>();
      final client = MockClient((req) => neverComplete.future);

      final resolver = DirectYouTubeStreamResolver(
        client: client,
        enableVisitorData: false,
        poTokenManager: poMgr,
        perClientTimeout: const Duration(milliseconds: 250),
        totalResolveTimeout: const Duration(milliseconds: 90),
        enableServerDirectUrlFallback: false,
      );

      final sw = Stopwatch()..start();
      final res = await resolver.resolve('hangVideo01');
      sw.stop();

      expect(res, isNull);
      expect(sw.elapsedMilliseconds, lessThan(400));
    });

    test('auto-advance skips up to 2 consecutive unplayable tracks and lands cleanly on 3rd working track', () async {
      pc.rapidSkipCoalesceDelayForTest = Duration.zero;
      final attempted = <String>[];
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {
        attempted.add(item.id);
        if (item.id == 'broken_1' || item.id == 'broken_2') {
          throw StateError('Video unavailable');
        }
      };

      pc.setQueue(const [
        PlaybackItem(id: 'good_0', url: 'u0', title: 'Good 0', artist: 'A'),
        PlaybackItem(id: 'broken_1', url: 'u1', title: 'Broken 1', artist: 'A'),
        PlaybackItem(id: 'broken_2', url: 'u2', title: 'Broken 2', artist: 'A'),
        PlaybackItem(id: 'good_3', url: 'u3', title: 'Good 3', artist: 'A'),
      ], currentIndex: 0);

      pc.setUserWantsPlayForTest(true);
      await pc.triggerTrackCompletedForTest();

      expect(attempted, ['broken_1', 'broken_2', 'good_3']);
      expect(pc.currentIndex, 3);
      expect(pc.currentItem?.id, 'good_3');
      expect(pc.consecutiveFailuresForTest, 0);
      expect(pc.playbackError, isNull);
      expect(pc.isPlaying, isTrue);
    });

    test('auto-advance halts cleanly after exceeding maxConsecutiveAutoSkips (no infinite loop)', () async {
      pc.rapidSkipCoalesceDelayForTest = Duration.zero;
      final attempted = <String>[];
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {
        attempted.add(item.id);
        throw StateError('Video unavailable');
      };

      pc.setQueue(const [
        PlaybackItem(id: 'good_0', url: 'u0', title: 'Good 0', artist: 'A'),
        PlaybackItem(id: 'bad_1', url: 'u1', title: 'Bad 1', artist: 'A'),
        PlaybackItem(id: 'bad_2', url: 'u2', title: 'Bad 2', artist: 'A'),
        PlaybackItem(id: 'bad_3', url: 'u3', title: 'Bad 3', artist: 'A'),
        PlaybackItem(id: 'good_4', url: 'u4', title: 'Good 4', artist: 'A'),
      ], currentIndex: 0);

      pc.setUserWantsPlayForTest(true);
      await pc.triggerTrackCompletedForTest();

      // Tried bad_1 (fail #1 -> auto-skip), bad_2 (fail #2 -> auto-skip), bad_3 (fail #3 -> halt!).
      expect(attempted, ['bad_1', 'bad_2', 'bad_3']);
      expect(pc.currentIndex, 3);
      expect(pc.consecutiveFailuresForTest, 3);
      expect(pc.isPlaying, isFalse);
      expect(pc.playbackError, contains('Could not play "Bad 3"'));
    });

    test('manual selection of unplayable track fails cleanly without silent skip and recovers on next/prev', () async {
      pc.rapidSkipCoalesceDelayForTest = Duration.zero;
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {
        if (item.id == 'bad_1') {
          throw StateError('This video is private');
        }
      };

      pc.setQueue(const [
        PlaybackItem(id: 'good_0', url: 'u0', title: 'Good 0', artist: 'A'),
        PlaybackItem(id: 'bad_1', url: 'u1', title: 'Bad 1', artist: 'A'),
        PlaybackItem(id: 'good_2', url: 'u2', title: 'Good 2', artist: 'A'),
      ], currentIndex: 0);

      await pc.playAt(1);
      expect(pc.currentIndex, 1);
      expect(pc.playbackError, contains('This video is private'));
      expect(pc.isPlaying, isFalse);

      // User immediately presses Next -> recovers cleanly to good_2!
      await pc.next();
      expect(pc.currentIndex, 2);
      expect(pc.playbackError, isNull);
      expect(pc.isPlaying, isTrue);

      // Go back onto bad_1 then immediately previous again -> lands cleanly on good_0!
      await pc.playAt(1);
      expect(pc.playbackError, isNotNull);
      await pc.previous();
      expect(pc.currentIndex, 0);
      expect(pc.playbackError, isNull);
      expect(pc.isPlaying, isTrue);
    });
  });

  group('UI Performance: Crossfade Progress Isolation & Cover Carousel Swipe Stress', () {
    test('crossfadeProgressNotifier updates without firing full PlaybackController notifyListeners', () {
      int controllerNotifications = 0;
      int progressNotifications = 0;
      void onCtrl() => controllerNotifications++;
      void onProg() => progressNotifications++;

      pc.addListener(onCtrl);
      pc.crossfadeProgressNotifier.addListener(onProg);
      try {
        for (int i = 1; i <= 30; i++) {
          pc.crossfadeProgressNotifier.value = i / 30.0;
        }
        expect(progressNotifications, 30);
        expect(controllerNotifications, 0);
        expect(pc.crossfadeProgress, closeTo(1.0, 0.001));
      } finally {
        pc.removeListener(onCtrl);
        pc.crossfadeProgressNotifier.removeListener(onProg);
        pc.crossfadeProgressNotifier.value = 0.0;
      }
    });

    testWidgets('PowerampNowPlayingSheet handles rapid left/right cover swipes & 1->N radio growth with zero errors', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      pc.rapidSkipCoalesceDelayForTest = const Duration(milliseconds: 20);
      pc.loadTrackOverrideForTest = (idx, item, token, {required isAutoSkip}) async {};
      pc.radioFetcherForTest = ({seedTrackId, artist, genre, title, limit = 15}) async {
        return const [
          MusicTrack(id: 'rad_1', title: 'Radio 1', artist: 'Artist R', album: '', duration: 180),
          MusicTrack(id: 'rad_2', title: 'Radio 2', artist: 'Artist R', album: '', duration: 180),
          MusicTrack(id: 'rad_3', title: 'Radio 3', artist: 'Artist R', album: '', duration: 180),
        ];
      };

      // Start with a 1-track queue: PageView must already be mounted!
      pc.setQueue(_buildQueue(1, prefix: 'solo'), currentIndex: 0);
      final dummyPlayer = _FakeAudioPlayer();
      addTearDown(dummyPlayer.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PowerampNowPlayingSheet(
              player: dummyPlayer,
              title: 'Stress Track 0',
              artist: 'Artist 0',
              trackId: 'solo_000',
              streamUrl: '',
              onNext: pc.next,
              onPrev: pc.previous,
              onPlayIndex: pc.playIndex,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(PageView), findsOneWidget);

      // Expand radio (1 -> 4 tracks): PageView stays mounted with zero flash/errors!
      await pc.fetchAndAppendRadioForTest();
      await tester.pump();
      expect(pc.queue.length, 4);
      expect(find.byType(PageView), findsOneWidget);

      // Stress-swipe cover carousel rapidly: left, left, left, right, left, right, right!
      final pageViewFinder = find.byType(PageView);
      await tester.fling(pageViewFinder, const Offset(-380, 0), 1600);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.fling(pageViewFinder, const Offset(-380, 0), 1600);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.fling(pageViewFinder, const Offset(-380, 0), 1600);
      await tester.pumpAndSettle();

      expect(pc.currentIndex, greaterThanOrEqualTo(1));

      // Swipe back right towards previous covers.
      await tester.fling(pageViewFinder, const Offset(380, 0), 1600);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.fling(pageViewFinder, const Offset(380, 0), 1600);
      await tester.pumpAndSettle();

      // Let any coalesce / feedback timers settle cleanly before teardown.
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    });
  });
}
