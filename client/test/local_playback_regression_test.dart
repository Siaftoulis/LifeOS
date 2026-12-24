import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/playback_controller.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';
import 'package:lifeos_client/core/repositories/models/music_models.dart';
import 'package:lifeos_client/core/repositories/music_repository.dart';

void main() {
  group('Local playback regression tests', () {
    late PlaybackController pc;
    late List<MusicTrack> origTracks;

    setUp(() {
      pc = PlaybackController.instance;
      origTracks = List<MusicTrack>.from(MusicRepository.instance.tracks.value);
      pc.clearPrecacheStateForTest();
    });

    tearDown(() {
      MusicRepository.instance.tracks.value = origTracks;
      pc.clearPrecacheStateForTest();
    });

    test('treats device-local and phone items as local and skips warm/precache', () {
      const items = [
        PlaybackItem(id: 'phone_42', url: '/storage/emulated/0/Music/a.mp3', title: 'A', artist: 'B'),
        PlaybackItem(id: 'local_1', url: r'C:\Music\b.flac', title: 'B', artist: 'C'),
        PlaybackItem(id: 'uri_1', url: 'file:///tmp/c.m4a', title: 'C', artist: 'D'),
        PlaybackItem(id: 'ct_1', url: 'content://media/external/audio/media/9', title: 'D', artist: 'E'),
      ];

      for (final item in items) {
        expect(pc.isDeviceLocalItemForTest(item), isTrue, reason: item.id);
        expect(pc.shouldSkipWarmForTest(item), isTrue, reason: item.id);
      }

      pc.precacheTrack('phone_42');
      expect(pc.precachedTrackIdsForTest, contains('phone_42'));
    });

    test('skips remote warm and precache for daemon library tracks with file_path', () {
      MusicRepository.instance.tracks.value = [
        const MusicTrack(
          id: 'vault_1',
          title: 'Vault Song',
          artist: 'Artist',
          album: '',
          filePath: '/srv/music/vault_1.mp3',
        ),
        const MusicTrack(
          id: 'remote_1',
          title: 'Remote Song',
          artist: 'Artist',
          album: '',
          filePath: '',
        ),
      ];

      const vaultItem = PlaybackItem(
        id: 'vault_1',
        url: 'http://localhost:50051/api/v1/music/ytstream/stream?id=vault_1&proxy=true',
        title: 'Vault Song',
        artist: 'Artist',
      );
      const remoteItem = PlaybackItem(
        id: 'remote_1',
        url: '',
        title: 'Remote Song',
        artist: 'Artist',
      );

      expect(pc.isDaemonLibraryLocalForTest('vault_1'), isTrue);
      expect(pc.shouldSkipWarmForTest(vaultItem), isTrue);
      expect(pc.isDaemonLibraryLocalForTest('remote_1'), isFalse);
      expect(pc.shouldSkipWarmForTest(remoteItem), isFalse);

      pc.precacheTrack('vault_1', prefetch: true);
      expect(pc.precachedTrackIdsForTest, contains('vault_1'));
    });

    test('defers background precache requests while active track is loading', () {
      pc.setLoadingTrackForTest(true);
      pc.precacheTrack('yt_hover_1');
      pc.precacheTrack('yt_next_1', prefetch: true);

      expect(pc.precachedTrackIdsForTest, isEmpty);
      expect(pc.deferredPrecacheIdsForTest, containsAll(['yt_hover_1', 'yt_next_1']));
      expect(pc.deferredPrefetchIdsForTest, equals({'yt_next_1'}));

      // Once loading completes, flushing marks deferred IDs as dispatched.
      pc.setLoadingTrackForTest(false);
      pc.flushDeferredPrecacheForTest();
      expect(pc.deferredPrecacheIdsForTest, isEmpty);
      expect(pc.deferredPrefetchIdsForTest, isEmpty);
      expect(pc.precachedTrackIdsForTest, containsAll(['yt_hover_1', 'yt_next_1']));
    });
  });
}
