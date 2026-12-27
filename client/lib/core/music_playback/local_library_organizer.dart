/// Pure-Dart smart organizer for offline downloads and device audio files.
///
/// Uses a strict metadata-first priority chain:
/// 1. Embedded / OS media tags (`genre`, `artist`, `album`, `title`).
/// 2. File-system folder hierarchy (Android `/storage/...`, SD cards, Windows `\`, Linux/macOS `/`).
/// 3. Filename & keyword heuristics (`Artist - Title`, Greek script, sub-genre cues).
class LocalTrackEntry {
  const LocalTrackEntry({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.genre,
    required this.filePath,
    required this.durationSec,
    required this.thumbnail,
    required this.isPhone,
    required this.rawIndex,
    this.folderKey = 'Music',
    this.folderLabel = 'Music',
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String genre;
  final String filePath;
  final double durationSec;
  final String thumbnail;
  final bool isPhone;
  final int rawIndex;
  final String folderKey;
  final String folderLabel;
}

class OrganizedLocalLibrary {
  const OrganizedLocalLibrary({
    required this.tracks,
    required this.byFolder,
    required this.folderLabels,
    required this.byArtist,
    required this.byAlbum,
    required this.byGenre,
  });

  final List<LocalTrackEntry> tracks;
  final Map<String, List<LocalTrackEntry>> byFolder;
  final Map<String, String> folderLabels;
  final Map<String, List<LocalTrackEntry>> byArtist;
  final Map<String, List<LocalTrackEntry>> byAlbum;
  final Map<String, List<LocalTrackEntry>> byGenre;
}

class LocalLibraryOrganizer {
  static final RegExp _greekRegex = RegExp(r'[\u0370-\u03FF\u1F00-\u1FFF]');
  static final RegExp _extRegex = RegExp(
    r'\.(mp3|m4a|flac|wav|ogg|opus|aac|wma|webm|mp4)$',
    caseSensitive: false,
  );
  static final RegExp _trackNumPrefix = RegExp(r'^\s*\d{1,3}\s*[-._)]\s*');
  static final RegExp _contentUriRegex = RegExp(r'^content://', caseSensitive: false);
  static final RegExp _sdCardRegex = RegExp(r'^/storage/[0-9A-Za-z]{4}-[0-9A-Za-z]{4}/');
  static final RegExp _windowsUserMusicRegex = RegExp(
    r'^[A-Za-z]:/Users/[^/]+/Music/?',
    caseSensitive: false,
  );
  static final RegExp _unixUserMusicRegex = RegExp(
    r'^/(home|Users)/[^/]+/Music/?',
    caseSensitive: false,
  );

  static const Set<String> _genericRootFolders = {
    'music',
    'audio',
    'songs',
    'sound',
    'sounds',
    'media',
    'music_offline',
    'lifeos',
    'lifeos_music',
    'documents',
    'files',
    'internal storage',
    'emulated',
    '0',
  };

  static const Set<String> _placeholderWords = {
    '',
    'unknown',
    '<unknown>',
    'unknown artist',
    'unknown album',
    'various',
    'various artists',
    'none',
    'null',
    'other',
    'music',
    'genre',
    'audio',
  };

  static const String greekGenre = '🏛️ Greek / Ελληνικά';
  static const String rockGenre = '🎸 Rock & Metal';
  static const String hipHopGenre = '🎤 Hip-Hop & Rap';
  static const String electronicGenre = '⚡ Electronic & Club';
  static const String acousticGenre = '🌙 Acoustic & Ballads';
  static const String chillGenre = '☕ Chill & Relax';
  static const String classicalJazzGenre = '🎻 Classical & Jazz';
  static const String popGenre = '✨ Pop & Chart Hits';
  static const String uncategorizedGenre = '🎵 Other Local';

  static const String unknownArtistLabel = 'Unknown Artist';
  static const String unknownAlbumLabel = 'Singles & Unknown';

  /// True when a string is blank or a generic placeholder tag from MediaStore / ID3.
  static bool isPlaceholderTag(String? value) {
    final cleaned = value?.trim().toLowerCase() ?? '';
    return _placeholderWords.contains(cleaned);
  }

  /// Extracts a clean relative `(key, label)` folder descriptor from [filePath].
  static ({String key, String label}) extractFolder(String filePath) {
    final raw = filePath.trim();
    if (raw.isEmpty || _contentUriRegex.hasMatch(raw)) {
      return (key: 'Device Audio', label: 'Device Audio');
    }

    var normalized = raw.replaceAll('\\', '/');
    // Remove scheme if file://
    if (normalized.toLowerCase().startsWith('file://')) {
      normalized = normalized.substring(7);
    }
    // Strip filename
    final lastSlash = normalized.lastIndexOf('/');
    if (lastSlash <= 0) {
      return (key: 'Music', label: 'Music');
    }
    var dir = normalized.substring(0, lastSlash);

    // Strip common Android / Windows / Unix storage prefixes
    for (final prefix in const [
      '/storage/emulated/0/',
      '/storage/emulated/0',
      '/sdcard/',
      '/sdcard',
      '/mnt/sdcard/',
    ]) {
      if (dir.toLowerCase().startsWith(prefix)) {
        dir = dir.substring(prefix.length);
        break;
      }
    }
    dir = dir.replaceFirst(_sdCardRegex, '');
    dir = dir.replaceFirst(_windowsUserMusicRegex, '');
    dir = dir.replaceFirst(_unixUserMusicRegex, '');
    // Strip Windows drive letter (e.g. D:/Music/Rock -> Music/Rock)
    if (dir.length >= 2 && dir[1] == ':') {
      dir = dir.substring(2);
    }
    // Strip leading slashes
    dir = dir.replaceAll(RegExp(r'^/+'), '').replaceAll(RegExp(r'/+$'), '');
    if (dir.isEmpty) {
      return (key: 'Music', label: 'Music');
    }

    final rawSegments = dir
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (rawSegments.isEmpty) {
      return (key: 'Music', label: 'Music');
    }

    // Drop generic leading container folders (e.g. Music/, Media/, music_offline/).
    final meaningful = List<String>.from(rawSegments);
    while (meaningful.length > 1 &&
        _genericRootFolders.contains(meaningful.first.toLowerCase())) {
      meaningful.removeAt(0);
    }
    if (meaningful.isEmpty) {
      final fallback = rawSegments.last;
      return (key: fallback, label: fallback);
    }

    // Drop app-cache parent prefixes if nested inside Android app data directories.
    final appOfflineIdx = meaningful.indexWhere((s) => s.toLowerCase() == 'music_offline');
    if (appOfflineIdx >= 0) {
      if (appOfflineIdx + 1 < meaningful.length) {
        final sub = meaningful.sublist(appOfflineIdx + 1);
        final kept = sub.length > 2 ? sub.sublist(sub.length - 2) : sub;
        final label = kept.join(' / ');
        return (key: label, label: label);
      }
      return (key: 'Offline Downloads', label: 'Offline Downloads');
    }

    final kept = meaningful.length > 2
        ? meaningful.sublist(meaningful.length - 2)
        : meaningful;
    final label = kept.join(' / ');
    return (key: label, label: label);
  }

  /// Extracts base filename without extension or leading track numbers.
  static String baseFilename(String filePath) {
    final normalized = filePath.replaceAll('\\', '/').trim();
    if (normalized.isEmpty) return '';
    final slash = normalized.lastIndexOf('/');
    var name = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    name = name.replaceFirst(_extRegex, '');
    name = name.replaceFirst(_trackNumPrefix, '');
    // Strip trailing YouTube IDs like "Song Name [dQw4w9WgXcQ]"
    name = name.replaceFirst(RegExp(r'\s*\[[A-Za-z0-9_-]{11}\]\s*$'), '');
    return name.replaceAll('_', ' ').trim();
  }

  /// Parses `"Artist - Title"` when present in a filename or title string.
  static ({String? artist, String title}) parseArtistTitleFromText(String text) {
    final trimmed = text.trim();
    final idx = trimmed.indexOf(' - ');
    if (idx > 0 && idx + 3 < trimmed.length) {
      final maybeArtist = trimmed.substring(0, idx).trim();
      final maybeTitle = trimmed.substring(idx + 3).trim();
      if (maybeArtist.isNotEmpty &&
          maybeTitle.isNotEmpty &&
          !RegExp(r'^\d{1,3}$').hasMatch(maybeArtist)) {
        return (artist: maybeArtist, title: maybeTitle);
      }
    }
    return (artist: null, title: trimmed);
  }

  /// Normalizes artist using metadata tag first, then filename `Artist - Title`.
  static String normalizeArtist({
    required String? rawArtist,
    required String rawTitle,
    required String filePath,
  }) {
    var artist = rawArtist?.trim() ?? '';
    if (artist.endsWith(' - Topic')) {
      artist = artist.substring(0, artist.length - ' - Topic'.length).trim();
    }
    if (!isPlaceholderTag(artist)) return artist;

    final fromTitle = parseArtistTitleFromText(rawTitle);
    if (fromTitle.artist != null && !isPlaceholderTag(fromTitle.artist)) {
      return fromTitle.artist!;
    }

    final base = baseFilename(filePath);
    final fromFile = parseArtistTitleFromText(base);
    if (fromFile.artist != null && !isPlaceholderTag(fromFile.artist)) {
      return fromFile.artist!;
    }

    return unknownArtistLabel;
  }

  /// Normalizes title using metadata tag first, then cleaned filename.
  static String normalizeTitle({
    required String? rawTitle,
    required String filePath,
  }) {
    var title = (rawTitle ?? '').trim();
    if (title.isEmpty || title.startsWith('Track ') && RegExp(r'^Track [A-Za-z0-9_-]{11}$').hasMatch(title)) {
      final base = baseFilename(filePath);
      if (base.isNotEmpty) {
        final parsed = parseArtistTitleFromText(base);
        return parsed.title.isNotEmpty ? parsed.title : base;
      }
    }
    final cleaned = title.replaceFirst(_extRegex, '').trim();
    return cleaned.isNotEmpty ? cleaned : 'Untitled Track';
  }

  /// Normalizes album tag, ignoring generic placeholders like `<unknown>`.
  static String normalizeAlbum(String? rawAlbum) {
    final album = (rawAlbum ?? '').trim();
    if (isPlaceholderTag(album)) return unknownAlbumLabel;
    return album;
  }

  /// Classifies a track into a clean genre bucket using explicit OS/ID3 tags first,
  /// then folder name semantics, then title/artist/album cues & Greek script detection.
  static String classifyGenre({
    required String title,
    required String artist,
    required String album,
    String? explicitGenre,
    String filePath = '',
    bool defaultToPop = false,
  }) {
    final rawTag = explicitGenre?.trim() ?? '';
    if (!isPlaceholderTag(rawTag) && !RegExp(r'^\(?\d+\)?$').hasMatch(rawTag)) {
      final normalizedTag = _mapGenreKeywords(rawTag.toLowerCase());
      if (normalizedTag != null) return normalizedTag;
      // Preserve clean custom OS/ID3 genre tags as-is (e.g. "Synthwave", "Blues").
      final cleanCustom = rawTag.replaceFirst(RegExp(r'^[^\w\u0370-\u03FF]+'), '').trim();
      if (cleanCustom.isNotEmpty && cleanCustom.length <= 28) {
        return cleanCustom;
      }
    }

    // Priority 2: folder hierarchy cues (e.g. /Music/Greek/Laika/song.mp3)
    if (filePath.trim().isNotEmpty) {
      final folder = extractFolder(filePath).label.toLowerCase();
      if (_greekRegex.hasMatch(folder)) return greekGenre;
      final fromFolder = _mapGenreKeywords(folder);
      if (fromFolder != null) return fromFolder;
    }

    // Priority 3: title / artist / album metadata cues
    final combined = '$title $artist $album'.toLowerCase();
    if (_greekRegex.hasMatch(title) || _greekRegex.hasMatch(artist)) {
      return greekGenre;
    }
    final fromMeta = _mapGenreKeywords(combined);
    if (fromMeta != null) return fromMeta;

    return defaultToPop ? popGenre : uncategorizedGenre;
  }

  static String? _mapGenreKeywords(String text) {
    if (text.contains('parios') ||
        text.contains('mitropanos') ||
        text.contains('sfakianakis') ||
        text.contains('remos') ||
        text.contains('argiros') ||
        text.contains('vertis') ||
        text.contains('pantelidis') ||
        text.contains('papakonstantinou') ||
        text.contains('greek') ||
        text.contains('ellinika') ||
        text.contains('hellenic') ||
        text.contains('laiko') ||
        text.contains('laika') ||
        text.contains('zeimbekiko') ||
        text.contains('entexno') ||
        text.contains('entechno') ||
        text.contains('rebetiko') ||
        text.contains('rebétiko') ||
        text.contains('skyladika') ||
        text.contains('nisiotika') ||
        text.contains('pontiaka') ||
        text.contains('bouzouki')) {
      return greekGenre;
    }
    if (text.contains('rock') ||
        text.contains('metal') ||
        text.contains('queen') ||
        text.contains('metallica') ||
        text.contains('nirvana') ||
        text.contains('scorpions') ||
        text.contains('pink floyd') ||
        text.contains('guitar') ||
        text.contains('punk') ||
        text.contains('grunge') ||
        text.contains('indie') ||
        text.contains('alternative') ||
        text.contains('linkin park')) {
      return rockGenre;
    }
    if (text.contains('rap') ||
        text.contains('hip hop') ||
        text.contains('hip-hop') ||
        text.contains('hiphop') ||
        text.contains('trap') ||
        text.contains('drill') ||
        text.contains('phonk') ||
        text.contains('eminem') ||
        text.contains('drake') ||
        text.contains('kanye') ||
        text.contains('tupac') ||
        text.contains('snoop') ||
        text.contains('kendrick') ||
        text.contains('light') ||
        text.contains('snik') ||
        text.contains('toquel') ||
        text.contains('trannos')) {
      return hipHopGenre;
    }
    if (text.contains('edm') ||
        text.contains('house') ||
        text.contains('dance') ||
        text.contains('techno') ||
        text.contains('trance') ||
        text.contains('dubstep') ||
        text.contains('electronic') ||
        text.contains('electro') ||
        text.contains('synth') ||
        text.contains('club') ||
        text.contains('remix') ||
        text.contains('tiesto') ||
        text.contains('guetta') ||
        text.contains('avicii') ||
        text.contains('calvin') ||
        text.contains('garrix')) {
      return electronicGenre;
    }
    if (text.contains('classical') ||
        text.contains('symphony') ||
        text.contains('orchestra') ||
        text.contains('mozart') ||
        text.contains('beethoven') ||
        text.contains('chopin') ||
        text.contains('vivaldi') ||
        text.contains('jazz') ||
        text.contains('bossa') ||
        text.contains('blues')) {
      return classicalJazzGenre;
    }
    if (text.contains('acoustic') ||
        text.contains('ballad') ||
        text.contains('unplugged') ||
        text.contains('piano') ||
        text.contains('slow') ||
        text.contains('love') ||
        text.contains('romantic')) {
      return acousticGenre;
    }
    if (text.contains('chill') ||
        text.contains('lofi') ||
        text.contains('lo-fi') ||
        text.contains('ambient') ||
        text.contains('relax') ||
        text.contains('focus') ||
        text.contains('study') ||
        text.contains('sleep') ||
        text.contains('meditation')) {
      return chillGenre;
    }
    if (text.contains('pop') || text.contains('chart') || text.contains('hits')) {
      return popGenre;
    }
    return null;
  }

  /// Normalizes and groups a collection of local/offline/device tracks into
  /// **Folders**, **Artists**, **Albums**, and **Genres**.
  static OrganizedLocalLibrary organize(Iterable<LocalTrackEntry> rawEntries) {
    final normalized = <LocalTrackEntry>[];
    final byFolder = <String, List<LocalTrackEntry>>{};
    final folderLabels = <String, String>{};
    final byArtist = <String, List<LocalTrackEntry>>{};
    final byAlbum = <String, List<LocalTrackEntry>>{};
    final byGenre = <String, List<LocalTrackEntry>>{};

    for (final raw in rawEntries) {
      final folder = extractFolder(raw.filePath);
      final title = normalizeTitle(rawTitle: raw.title, filePath: raw.filePath);
      final artist = normalizeArtist(
        rawArtist: raw.artist,
        rawTitle: raw.title,
        filePath: raw.filePath,
      );
      final album = normalizeAlbum(raw.album);
      final genre = classifyGenre(
        title: title,
        artist: artist,
        album: album == unknownAlbumLabel ? '' : album,
        explicitGenre: raw.genre,
        filePath: raw.filePath,
      );

      final entry = LocalTrackEntry(
        id: raw.id,
        title: title,
        artist: artist,
        album: album,
        genre: genre,
        filePath: raw.filePath,
        durationSec: raw.durationSec,
        thumbnail: raw.thumbnail,
        isPhone: raw.isPhone,
        rawIndex: raw.rawIndex,
        folderKey: folder.key,
        folderLabel: folder.label,
      );
      normalized.add(entry);

      folderLabels[folder.key] = folder.label;
      byFolder.putIfAbsent(folder.key, () => []).add(entry);
      byArtist.putIfAbsent(artist, () => []).add(entry);
      byAlbum.putIfAbsent(album, () => []).add(entry);
      byGenre.putIfAbsent(genre, () => []).add(entry);
    }

    Map<String, List<LocalTrackEntry>> sortByCountDesc(
      Map<String, List<LocalTrackEntry>> input, {
      String? pushLast,
    }) {
      final entries = input.entries.toList()
        ..sort((a, b) {
          if (pushLast != null) {
            if (a.key == pushLast && b.key != pushLast) return 1;
            if (b.key == pushLast && a.key != pushLast) return -1;
          }
          final c = b.value.length.compareTo(a.value.length);
          if (c != 0) return c;
          return a.key.toLowerCase().compareTo(b.key.toLowerCase());
        });
      return {for (final e in entries) e.key: e.value};
    }

    Map<String, List<LocalTrackEntry>> sortAlpha(
      Map<String, List<LocalTrackEntry>> input, {
      String? pushLast,
    }) {
      final entries = input.entries.toList()
        ..sort((a, b) {
          if (pushLast != null) {
            if (a.key == pushLast && b.key != pushLast) return 1;
            if (b.key == pushLast && a.key != pushLast) return -1;
          }
          return a.key.toLowerCase().compareTo(b.key.toLowerCase());
        });
      return {for (final e in entries) e.key: e.value};
    }

    return OrganizedLocalLibrary(
      tracks: normalized,
      byFolder: sortByCountDesc(byFolder),
      folderLabels: folderLabels,
      byArtist: sortAlpha(byArtist, pushLast: unknownArtistLabel),
      byAlbum: sortAlpha(byAlbum, pushLast: unknownAlbumLabel),
      byGenre: sortByCountDesc(byGenre, pushLast: uncategorizedGenre),
    );
  }
}
