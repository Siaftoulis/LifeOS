import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/local_library_organizer.dart';

void main() {
  group('LocalLibraryOrganizer', () {
    test('extractFolder parses Android, SD card, Windows, and offline paths cleanly', () {
      expect(
        LocalLibraryOrganizer.extractFolder('/storage/emulated/0/Music/Greek/Laika/song.mp3').label,
        'Greek / Laika',
      );
      expect(
        LocalLibraryOrganizer.extractFolder('/storage/12AB-34CD/Music/Workout/gym.m4a').label,
        'Workout',
      );
      expect(
        LocalLibraryOrganizer.extractFolder(r'C:\Users\Pds\Music\Rock\Classics\01 - track.flac').label,
        'Rock / Classics',
      );
      expect(
        LocalLibraryOrganizer.extractFolder('/data/user/0/com.lifeos/app_flutter/music_offline/abc.mp3').label,
        'Offline Downloads',
      );
      expect(
        LocalLibraryOrganizer.extractFolder('content://media/external/audio/media/42').label,
        'Device Audio',
      );
    });

    test('normalizeArtist and normalizeTitle handle unknown tags and filename fallbacks', () {
      expect(
        LocalLibraryOrganizer.normalizeArtist(
          rawArtist: '<unknown>',
          rawTitle: 'Track tNIw47J-7MI',
          filePath: '/storage/emulated/0/Music/Greek/Giannis Parios - Tosa Grammata [tNIw47J-7MI].mp3',
        ),
        'Giannis Parios',
      );
      expect(
        LocalLibraryOrganizer.normalizeTitle(
          rawTitle: 'Track tNIw47J-7MI',
          filePath: '/storage/emulated/0/Music/Greek/01 - Giannis Parios - Tosa Grammata [tNIw47J-7MI].mp3',
        ),
        'Tosa Grammata',
      );
      expect(
        LocalLibraryOrganizer.normalizeArtist(
          rawArtist: 'Giannis Parios - Topic',
          rawTitle: 'Τόσα γράμματα',
          filePath: '',
        ),
        'Giannis Parios',
      );
    });

    test('classifyGenre prioritizes explicit OS tag, then folder name, then metadata heuristics', () {
      // Explicit tag wins over folder and title
      expect(
        LocalLibraryOrganizer.classifyGenre(
          title: 'My Track',
          artist: 'Someone',
          album: '',
          explicitGenre: 'Synthwave',
          filePath: '/storage/emulated/0/Music/Greek/my_track.mp3',
        ),
        LocalLibraryOrganizer.electronicGenre,
      );
      // Custom OS tag preserved cleanly
      expect(
        LocalLibraryOrganizer.classifyGenre(
          title: 'Custom',
          artist: 'Artist',
          album: '',
          explicitGenre: 'Balkan Brass',
          filePath: '/storage/emulated/0/Music/Misc/custom.mp3',
        ),
        'Balkan Brass',
      );
      // Folder name classifies tracks with blank genre tags
      expect(
        LocalLibraryOrganizer.classifyGenre(
          title: 'Track 1',
          artist: 'Artist',
          album: '',
          explicitGenre: '<unknown>',
          filePath: '/storage/emulated/0/Music/Techno/track1.mp3',
        ),
        LocalLibraryOrganizer.electronicGenre,
      );
      expect(
        LocalLibraryOrganizer.classifyGenre(
          title: 'Session',
          artist: 'Beatmaker',
          album: '',
          explicitGenre: '',
          filePath: '/storage/emulated/0/Music/Lo-Fi Study/session.mp3',
        ),
        LocalLibraryOrganizer.chillGenre,
      );
      // Greek Unicode script fallback
      expect(
        LocalLibraryOrganizer.classifyGenre(
          title: 'Τόσα γράμματα',
          artist: 'Γιάννης Πάριος',
          album: '',
          explicitGenre: '',
          filePath: '/storage/emulated/0/Download/song.mp3',
        ),
        LocalLibraryOrganizer.greekGenre,
      );
    });

    test('organize builds sorted Folder, Artist, Album, and Genre groups', () {
      final organized = LocalLibraryOrganizer.organize([
        const LocalTrackEntry(
          id: 'phone_1',
          title: 'Τόσα γράμματα',
          artist: 'Giannis Parios',
          album: '<unknown>',
          genre: '',
          filePath: '/storage/emulated/0/Music/Greek/Laika/tosa.mp3',
          durationSec: 217,
          thumbnail: '',
          isPhone: true,
          rawIndex: 0,
        ),
        const LocalTrackEntry(
          id: 'phone_2',
          title: 'Night Drive',
          artist: '<unknown>',
          album: 'Neon',
          genre: 'Phonk',
          filePath: '/storage/emulated/0/Music/Gym/DJ Mix - Night Drive.mp3',
          durationSec: 180,
          thumbnail: '',
          isPhone: true,
          rawIndex: 1,
        ),
        const LocalTrackEntry(
          id: 'phone_3',
          title: 'Another Greek Song',
          artist: 'Antonis Remos',
          album: 'Best Of',
          genre: '',
          filePath: '/storage/emulated/0/Music/Greek/Laika/remos.mp3',
          durationSec: 205,
          thumbnail: '',
          isPhone: true,
          rawIndex: 2,
        ),
      ]);

      expect(organized.byFolder.keys.first, 'Greek / Laika');
      expect(organized.byFolder['Greek / Laika']!.length, 2);
      expect(organized.byFolder['Gym']!.length, 1);

      expect(organized.byArtist.keys, containsAll(['Giannis Parios', 'DJ Mix', 'Antonis Remos']));
      expect(organized.byAlbum.keys.last, LocalLibraryOrganizer.unknownAlbumLabel);

      expect(organized.byGenre[LocalLibraryOrganizer.greekGenre]!.length, 2);
      expect(organized.byGenre[LocalLibraryOrganizer.hipHopGenre]!.length, 1);
    });
  });
}
