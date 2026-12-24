import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/audio_dsp_native.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';
import 'package:lifeos_client/core/repositories/models/music_models.dart';

void main() {
  group('YouTube Music entity models', () {
    test('parses RichSearchResult with artist, album, and top hit', () {
      final parsed = RichSearchResult.fromJson({
        'top_hit': {
          'id': 'UC_daft',
          'title': 'Daft Punk',
          'result_type': 'artist',
          'subtitle': 'Artist • 20M subscribers',
          'thumbnail': 'https://yt3.googleusercontent.com/avatar',
        },
        'artists': [
          {
            'id': 'UC_daft',
            'name': 'Daft Punk',
            'thumbnail': 'https://yt3.googleusercontent.com/avatar',
            'subscribers': '20M subscribers',
          },
        ],
        'albums': [
          {
            'id': 'MPREb_ram',
            'title': 'Random Access Memories',
            'artist': 'Daft Punk',
            'artist_id': 'UC_daft',
            'year': '2013',
            'type': 'Album',
          },
        ],
        'tracks': [
          {
            'id': '5NV6Rdv1a3I',
            'title': 'Get Lucky',
            'artist': 'Daft Punk',
            'artist_id': 'UC_daft',
            'album': 'Random Access Memories',
            'album_id': 'MPREb_ram',
            'duration': 248,
          },
        ],
      });

      expect(parsed.topHit?.resultType, 'artist');
      expect(parsed.artists.single.id, 'UC_daft');
      expect(parsed.albums.single.id, 'MPREb_ram');
      expect(parsed.tracks.single.artistId, 'UC_daft');
      expect(parsed.tracks.single.albumId, 'MPREb_ram');
    });

    test('parses ArtistDetail and AlbumDetail payloads', () {
      final artist = ArtistDetail.fromJson({
        'id': 'UC_1',
        'name': 'Test Artist',
        'subscribers': '1.2M',
        'monthly_audience': '72.4M monthly audience',
        'total_views': '6,128,496,727 views',
        'radio_playlist_id': 'RDEM_1',
        'channel_id': 'UC_ch1',
        'source': 'innertube',
        'top_songs': [
          {'id': 'vid1', 'title': 'Song 1', 'artist': 'Test Artist', 'artist_id': 'UC_1'},
        ],
        'albums': [
          {'id': 'MPREb_1', 'title': 'LP 1', 'year': '2024', 'type': 'Album'},
        ],
        'singles': [
          {'id': 'MPREb_2', 'title': 'Single 1', 'year': '2025', 'type': 'Single'},
        ],
        'videos': [
          {'id': 'v1', 'title': 'Music Video 1', 'artist': 'Test Artist', 'subtitle': 'Test Artist • 10M views'},
        ],
        'live_performances': [
          {'id': 'l1', 'title': 'Live in Athens', 'artist': 'Test Artist'},
        ],
        'playlists': [
          {'id': 'VLPL_1', 'title': 'Official Videos', 'author': 'Test Artist', 'views': '2M views'},
        ],
        'featured_on': [
          {'id': 'VLPL_2', 'title': 'Top Hits', 'author': 'YouTube Music', 'views': '9M views'},
        ],
        'related_artists': [
          {'id': 'UC_2', 'name': 'Peer Artist'},
        ],
      });
      expect(artist.monthlyAudience, '72.4M monthly audience');
      expect(artist.totalViews, '6,128,496,727 views');
      expect(artist.radioPlaylistId, 'RDEM_1');
      expect(artist.channelId, 'UC_ch1');
      expect(artist.topSongs.single.artistId, 'UC_1');
      expect(artist.albums.single.title, 'LP 1');
      expect(artist.singles.single.type, 'Single');
      expect(artist.videos.single.id, 'v1');
      expect(artist.livePerformances.single.id, 'l1');
      expect(artist.playlists.single.id, 'VLPL_1');
      expect(artist.featuredOn.single.id, 'VLPL_2');
      expect(artist.relatedArtists.single.id, 'UC_2');

      final album = AlbumDetail.fromJson({
        'id': 'MPREb_1',
        'title': 'LP 1',
        'artist': 'Test Artist',
        'artist_id': 'UC_1',
        'year': '2024',
        'tracks': [
          {'id': 'vid1', 'title': 'Track 1', 'artist': 'Test Artist', 'album_id': 'MPREb_1'},
        ],
      });
      expect(album.trackCount, 1);
      expect(album.tracks.single.albumId, 'MPREb_1');
    });
  });

  group('PlaybackItem and Automix DSP composition', () {
    test('PlaybackItem copyWith preserves artistId and albumId', () {
      const item = PlaybackItem(
        id: 'abc',
        url: '/api/v1/music/ytstream/stream?id=abc',
        title: 'Title',
        artist: 'Artist',
        artistId: 'UC_a',
        album: 'Album',
        albumId: 'MPREb_x',
      );
      final updated = item.copyWith(title: 'New Title');
      expect(updated.artistId, 'UC_a');
      expect(updated.albumId, 'MPREb_x');
      expect(updated.title, 'New Title');
    });

    test('composeFilterChain layers transient DJ filter cleanly with user EQ', () {
      const userEq = 'lavfi=[volume=volume=2.0dB,equalizer=f=62.5:width_type=q:w=1.414:g=4.0,alimiter=limit=0.98:attack=5:release=50]';
      expect(
        NativeAudioDspEngine.composeFilterChain(userEq, ''),
        userEq,
      );
      expect(
        NativeAudioDspEngine.composeFilterChain(userEq, 'highpass=f=280:poles=2'),
        'lavfi=[highpass=f=280:poles=2,volume=volume=2.0dB,equalizer=f=62.5:width_type=q:w=1.414:g=4.0,alimiter=limit=0.98:attack=5:release=50]',
      );
      expect(
        NativeAudioDspEngine.composeFilterChain('', 'highpass=f=280:poles=2'),
        'lavfi=[highpass=f=280:poles=2]',
      );
    });
  });
}
