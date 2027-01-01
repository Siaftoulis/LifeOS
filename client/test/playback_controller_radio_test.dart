import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/playback_controller.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';
import 'package:lifeos_client/core/repositories/models/music_models.dart';
import 'package:lifeos_client/core/repositories/music_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

PlaybackItem _item(String id, String title, {String artist = 'Artist'}) {
  return PlaybackItem(
    id: id,
    url: '/api/v1/music/ytstream/stream?id=$id&proxy=true',
    title: title,
    artist: artist,
  );
}

MusicTrack _track(String id, String title, {String artist = 'Artist'}) {
  return MusicTrack(
    id: id,
    title: title,
    artist: artist,
    album: '',
    duration: 200,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  final pc = PlaybackController.instance;
  final repo = MusicRepository.instance;

  setUp(() {
    pc.radioFetcherForTest = null;
    pc.clearQueue();
    pc.setInfiniteRadio(true);
    pc.setShuffle(false);
    pc.setRepeat(PlaybackRepeat.off);
    pc.setDataSaver(true); // avoid background network precache/resolve in unit tests
    repo.tracks.value = const [];
    repo.likedTracks.value = const [];
    repo.ytmHomeShelves.value = const [];
    repo.knownTrackMetadata.clear();
  });

  tearDown(() {
    pc.radioFetcherForTest = null;
    pc.clearQueue();
    repo.tracks.value = const [];
    repo.likedTracks.value = const [];
    repo.ytmHomeShelves.value = const [];
    repo.knownTrackMetadata.clear();
  });

  group('PlaybackController Autoplay Radio & Singleflight', () {
    test('concurrent _fetchAndAppendRadio calls share one in-flight Future and batch append', () async {
      final completer = Completer<List<MusicTrack>>();
      int fetchCalls = 0;
      pc.radioFetcherForTest = ({seedTrackId, artist, genre, title, limit = 15}) {
        fetchCalls++;
        return completer.future;
      };

      pc.setQueue([_item('seed1', 'Seed Song')], currentIndex: 0);
      expect(pc.isFetchingRadio, isFalse);

      final f1 = pc.fetchAndAppendRadioForTest();
      final f2 = pc.fetchAndAppendRadioForTest();
      expect(pc.isFetchingRadio, isTrue);
      expect(fetchCalls, 1);

      completer.complete([
        _track('rec1', 'Recommended One'),
        _track('rec2', 'Recommended Two'),
        _track('rec3', 'Recommended Three'),
      ]);

      final results = await Future.wait([f1, f2]);
      expect(results, [3, 3]);
      expect(pc.isFetchingRadio, isFalse);
      expect(pc.queue.map((e) => e.id).toList(), ['seed1', 'rec1', 'rec2', 'rec3']);
    });

    test('stale radio response is discarded if queue session changes mid-flight', () async {
      final completer = Completer<List<MusicTrack>>();
      pc.radioFetcherForTest = ({seedTrackId, artist, genre, title, limit = 15}) {
        return completer.future;
      };

      pc.setQueue([_item('old_seed', 'Old Song')], currentIndex: 0);
      final oldSession = pc.queueSessionTokenForTest;
      final inFlight = pc.fetchAndAppendRadioForTest();
      expect(pc.isFetchingRadio, isTrue);

      // User switches to a different song before the first radio call completes.
      pc.setQueue([_item('new_seed', 'New Song')], currentIndex: 0);
      expect(pc.queueSessionTokenForTest, greaterThan(oldSession));

      completer.complete([
        _track('stale1', 'Stale Recommendation'),
        _track('stale2', 'Stale Two'),
      ]);

      final added = await inFlight;
      expect(added, 0);
      expect(pc.isFetchingRadio, isFalse);
      expect(pc.queue.map((e) => e.id).toList(), ['new_seed']);
    });

    test('short candidate titles (< 4 chars) are not falsely filtered out by seed title substring check', () async {
      pc.radioFetcherForTest = ({seedTrackId, artist, genre, title, limit = 15}) async {
        return [
          _track('short1', 'Me'), // "someone like you" contains "me", must NOT be dropped
          _track('short2', 'You'), // < 4 chars, must NOT be dropped
          _track('dup1', 'Someone'), // >= 4 chars substring of seed, MUST be filtered
          _track('good1', 'Different Song'),
        ];
      };

      pc.setQueue([_item('seed_sly', 'Someone Like You')], currentIndex: 0);
      final added = await pc.fetchAndAppendRadioForTest();
      expect(added, 3);
      expect(
        pc.queue.map((e) => e.id).toList(),
        ['seed_sly', 'short1', 'short2', 'good1'],
      );
    });

    test('falls back to likedTracks, ytmHomeShelves, and knownTrackMetadata when remote recs are empty', () async {
      pc.radioFetcherForTest = ({seedTrackId, artist, genre, title, limit = 15}) async {
        return const [];
      };

      repo.likedTracks.value = [_track('liked1', 'Liked Anthem')];
      repo.ytmHomeShelves.value = [
        YtmHomeShelf(title: 'Quick Picks', tracks: [_track('home1', 'Home Pick')]),
      ];
      repo.rememberTrack(_track('known1', 'Remembered Track'));

      pc.setQueue([_item('seed_empty', 'Only Seed')], currentIndex: 0);
      final added = await pc.fetchAndAppendRadioForTest();
      expect(added, 3);
      expect(
        pc.queue.map((e) => e.id).toSet(),
        containsAll(['seed_empty', 'liked1', 'home1', 'known1']),
      );
    });
  });

  group('Deterministic Shuffle Lookahead & Repeat-All Single-Track Radio', () {
    test('computeNextIndex caches shuffle pick deterministically until invalidated', () {
      pc.setQueue([
        _item('t0', 'Track 0'),
        _item('t1', 'Track 1'),
        _item('t2', 'Track 2'),
        _item('t3', 'Track 3'),
        _item('t4', 'Track 4'),
      ], currentIndex: 0);

      pc.setShuffle(true);
      final firstPick = pc.computeNextIndex();
      expect(firstPick, isNotNull);
      expect(firstPick, isNot(0));
      expect(pc.peekedShuffleNextIndexForTest, firstPick);

      // Repeated lookups (18s preload, 75% retry, Automix trigger, completion) get the exact same index.
      for (int i = 0; i < 10; i++) {
        expect(pc.computeNextIndex(), firstPick);
      }

      // Queue / mode mutations invalidate the cached shuffle target.
      pc.setRepeat(PlaybackRepeat.all);
      expect(pc.peekedShuffleNextIndexForTest, isNull);

      final secondPick = pc.computeNextIndex();
      expect(pc.peekedShuffleNextIndexForTest, secondPick);

      pc.reorder(1, 3);
      expect(pc.peekedShuffleNextIndexForTest, isNull);

      pc.toggleShuffle();
      expect(pc.peekedShuffleNextIndexForTest, isNull);
    });

    test('single-track queue with repeat=all returns null when infiniteRadio=true so radio expands', () {
      pc.setQueue([_item('solo1', 'Solo Track')], currentIndex: 0);
      pc.setRepeat(PlaybackRepeat.all);

      pc.setInfiniteRadio(true);
      expect(pc.computeNextIndex(), isNull);

      pc.setInfiniteRadio(false);
      expect(pc.computeNextIndex(), 0);
    });
  });

  group('Seek Target Tracking', () {
    test('seek records pendingSeekTarget before invoking engine', () async {
      await pc.seek(const Duration(seconds: 95));
      expect(pc.pendingSeekTargetForTest, const Duration(seconds: 95));
    });
  });
}
