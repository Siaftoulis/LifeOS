/// A single track in the playback queue.
class PlaybackItem {
  final String id;
  final String url;
  final String title;
  final String artist;
  final String artistId;
  final String thumbnail;
  final String album;
  final String albumId;
  final String genre;
  final int year;
  final String filePath;

  const PlaybackItem({
    required this.id,
    required this.url,
    required this.title,
    required this.artist,
    this.artistId = '',
    this.thumbnail = '',
    this.album = '',
    this.albumId = '',
    this.genre = '',
    this.year = 0,
    this.filePath = '',
  });

  PlaybackItem copyWith({
    String? id,
    String? url,
    String? title,
    String? artist,
    String? artistId,
    String? thumbnail,
    String? album,
    String? albumId,
    String? genre,
    int? year,
    String? filePath,
  }) {
    return PlaybackItem(
      id: id ?? this.id,
      url: url ?? this.url,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      artistId: artistId ?? this.artistId,
      thumbnail: thumbnail ?? this.thumbnail,
      album: album ?? this.album,
      albumId: albumId ?? this.albumId,
      genre: genre ?? this.genre,
      year: year ?? this.year,
      filePath: filePath ?? this.filePath,
    );
  }
}

/// Repeat semantics for the queue (generic — no just_audio types in the UI).
enum PlaybackRepeat { off, all, one }

/// Transition style between consecutive tracks.
enum PlaybackTransitionMode { gapless, smooth, automix }

/// Whether the queue currently auto-advances and what to do at the ends.
class PlaybackQueueState {
  final List<PlaybackItem> queue;
  final int currentIndex;
  final PlaybackRepeat repeat;
  final bool shuffle;

  const PlaybackQueueState({
    this.queue = const [],
    this.currentIndex = -1,
    this.repeat = PlaybackRepeat.off,
    this.shuffle = false,
  });

  PlaybackItem? get current =>
      (currentIndex >= 0 && currentIndex < queue.length)
          ? queue[currentIndex]
          : null;

  PlaybackQueueState copyWith({
    List<PlaybackItem>? queue,
    int? currentIndex,
    PlaybackRepeat? repeat,
    bool? shuffle,
  }) {
    return PlaybackQueueState(
      queue: queue ?? this.queue,
      currentIndex: currentIndex ?? this.currentIndex,
      repeat: repeat ?? this.repeat,
      shuffle: shuffle ?? this.shuffle,
    );
  }
}