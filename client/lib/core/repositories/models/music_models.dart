class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    this.artistId = '',
    this.albumId = '',
    this.resultType = '',
    this.subtitle = '',
    this.albumArtist = '',
    this.trackNumber,
    this.discNumber,
    this.year,
    this.genre = '',
    this.duration = 0,
    this.bitrate,
    this.codec = '',
    this.replayGainTrack,
    this.replayGainAlbum,
    this.playCount = 0,
    this.lastPlayedAt,
    this.addedAt,
    this.thumbnail = '',
    this.lyrics = '',
    this.thumbnailUrl = '',
    this.ytDlpId = '',
    this.filePath = '',
  });

  factory MusicTrack.fromJson(Map<String, dynamic> json) => MusicTrack(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? 'Unknown',
        artist: json['artist']?.toString() ?? 'Unknown',
        artistId: json['artist_id']?.toString() ?? '',
        album: json['album']?.toString() ?? '',
        albumId: json['album_id']?.toString() ?? '',
        resultType: json['result_type']?.toString() ?? '',
        subtitle: json['subtitle']?.toString() ?? '',
        albumArtist: json['album_artist']?.toString() ?? '',
        trackNumber: (json['track_number'] as num?)?.toInt(),
        discNumber: (json['disc_number'] as num?)?.toInt(),
        year: (json['year'] as num?)?.toInt(),
        genre: json['genre']?.toString() ?? '',
        duration: (json['duration'] as num?)?.toDouble() ?? 0,
        bitrate: (json['bitrate'] as num?)?.toInt(),
        codec: json['codec']?.toString() ?? '',
        replayGainTrack: (json['replay_gain_track'] as num?)?.toDouble(),
        replayGainAlbum: (json['replay_gain_album'] as num?)?.toDouble(),
        playCount: (json['play_count'] as num?)?.toInt() ?? 0,
        lastPlayedAt: (json['last_played_at'] as num?)?.toInt(),
        addedAt: (json['added_at'] as num?)?.toInt(),
        thumbnail: json['thumbnail']?.toString() ?? '',
        lyrics: json['lyrics']?.toString() ?? '',
        thumbnailUrl: json['thumbnail_url']?.toString() ?? '',
        ytDlpId: json['yt_dlp_id']?.toString() ?? '',
        filePath: json['file_path']?.toString() ?? '',
      );

  final String id;
  final String title;
  final String artist;
  final String artistId;
  final String album;
  final String albumId;
  final String resultType;
  final String subtitle;
  final String albumArtist;
  final int? trackNumber;
  final int? discNumber;
  final int? year;
  final String genre;
  final double duration;
  final int? bitrate;
  final String codec;
  final double? replayGainTrack;
  final double? replayGainAlbum;
  final int playCount;
  final int? lastPlayedAt;
  final int? addedAt;
  final String thumbnail;
  final String lyrics;
  final String thumbnailUrl;
  final String ytDlpId;
  final String filePath;
}

class ArtistSummary {
  const ArtistSummary({
    required this.id,
    required this.name,
    this.thumbnail = '',
    this.subscribers = '',
  });

  factory ArtistSummary.fromJson(Map<String, dynamic> json) => ArtistSummary(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? 'Unknown Artist',
        thumbnail: json['thumbnail']?.toString() ?? '',
        subscribers: json['subscribers']?.toString() ?? '',
      );

  final String id;
  final String name;
  final String thumbnail;
  final String subscribers;
}

class AlbumSummary {
  const AlbumSummary({
    required this.id,
    required this.title,
    this.artist = '',
    this.artistId = '',
    this.year = '',
    this.type = 'Album',
    this.thumbnail = '',
  });

  factory AlbumSummary.fromJson(Map<String, dynamic> json) => AlbumSummary(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? 'Unknown Album',
        artist: json['artist']?.toString() ?? '',
        artistId: json['artist_id']?.toString() ?? '',
        year: json['year']?.toString() ?? '',
        type: json['type']?.toString() ?? 'Album',
        thumbnail: json['thumbnail']?.toString() ?? '',
      );

  final String id;
  final String title;
  final String artist;
  final String artistId;
  final String year;
  final String type;
  final String thumbnail;
}

class PlaylistSummary {
  const PlaylistSummary({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.views = '',
    this.thumbnail = '',
  });

  factory PlaylistSummary.fromJson(Map<String, dynamic> json) => PlaylistSummary(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? 'Playlist',
        subtitle: json['subtitle']?.toString() ?? '',
        author: json['author']?.toString() ?? '',
        views: json['views']?.toString() ?? '',
        thumbnail: json['thumbnail']?.toString() ?? '',
      );

  final String id;
  final String title;
  final String subtitle;
  final String author;
  final String views;
  final String thumbnail;
}

class ArtistDetail {
  const ArtistDetail({
    required this.id,
    required this.name,
    this.thumbnail = '',
    this.description = '',
    this.subscribers = '',
    this.monthlyAudience = '',
    this.totalViews = '',
    this.radioPlaylistId = '',
    this.channelId = '',
    this.topSongs = const [],
    this.albums = const [],
    this.singles = const [],
    this.videos = const [],
    this.livePerformances = const [],
    this.playlists = const [],
    this.featuredOn = const [],
    this.relatedArtists = const [],
    this.source = 'innertube',
  });

  factory ArtistDetail.fromJson(Map<String, dynamic> json) => ArtistDetail(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        thumbnail: json['thumbnail']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        subscribers: json['subscribers']?.toString() ?? '',
        monthlyAudience: json['monthly_audience']?.toString() ?? '',
        totalViews: json['total_views']?.toString() ?? '',
        radioPlaylistId: json['radio_playlist_id']?.toString() ?? '',
        channelId: json['channel_id']?.toString() ?? '',
        topSongs: (json['top_songs'] as List?)
                ?.whereType<Map>()
                .map((m) => MusicTrack.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        albums: (json['albums'] as List?)
                ?.whereType<Map>()
                .map((m) => AlbumSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        singles: (json['singles'] as List?)
                ?.whereType<Map>()
                .map((m) => AlbumSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        videos: (json['videos'] as List?)
                ?.whereType<Map>()
                .map((m) => MusicTrack.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        livePerformances: (json['live_performances'] as List?)
                ?.whereType<Map>()
                .map((m) => MusicTrack.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        playlists: (json['playlists'] as List?)
                ?.whereType<Map>()
                .map((m) => PlaylistSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        featuredOn: (json['featured_on'] as List?)
                ?.whereType<Map>()
                .map((m) => PlaylistSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        relatedArtists: (json['related_artists'] as List?)
                ?.whereType<Map>()
                .map((m) => ArtistSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        source: json['source']?.toString() ?? 'innertube',
      );

  final String id;
  final String name;
  final String thumbnail;
  final String description;
  final String subscribers;
  final String monthlyAudience;
  final String totalViews;
  final String radioPlaylistId;
  final String channelId;
  final List<MusicTrack> topSongs;
  final List<AlbumSummary> albums;
  final List<AlbumSummary> singles;
  final List<MusicTrack> videos;
  final List<MusicTrack> livePerformances;
  final List<PlaylistSummary> playlists;
  final List<PlaylistSummary> featuredOn;
  final List<ArtistSummary> relatedArtists;
  final String source;
}

class AlbumDetail {
  const AlbumDetail({
    required this.id,
    required this.title,
    this.artist = '',
    this.artistId = '',
    this.year = '',
    this.type = 'Album',
    this.thumbnail = '',
    this.description = '',
    this.tracks = const [],
    this.trackCount = 0,
  });

  factory AlbumDetail.fromJson(Map<String, dynamic> json) {
    final parsedTracks = (json['tracks'] as List?)
            ?.whereType<Map>()
            .map((m) => MusicTrack.fromJson(Map<String, dynamic>.from(m)))
            .toList() ??
        const <MusicTrack>[];
    return AlbumDetail(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      artist: json['artist']?.toString() ?? '',
      artistId: json['artist_id']?.toString() ?? '',
      year: json['year']?.toString() ?? '',
      type: json['type']?.toString() ?? 'Album',
      thumbnail: json['thumbnail']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      tracks: parsedTracks,
      trackCount: (json['track_count'] as num?)?.toInt() ?? parsedTracks.length,
    );
  }

  final String id;
  final String title;
  final String artist;
  final String artistId;
  final String year;
  final String type;
  final String thumbnail;
  final String description;
  final List<MusicTrack> tracks;
  final int trackCount;
}

class RichSearchResult {
  const RichSearchResult({
    this.topHit,
    this.tracks = const [],
    this.artists = const [],
    this.albums = const [],
  });

  factory RichSearchResult.fromJson(Map<String, dynamic> json) =>
      RichSearchResult(
        topHit: json['top_hit'] is Map
            ? MusicTrack.fromJson(Map<String, dynamic>.from(json['top_hit'] as Map))
            : null,
        tracks: (json['tracks'] as List?)
                ?.whereType<Map>()
                .map((m) => MusicTrack.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        artists: (json['artists'] as List?)
                ?.whereType<Map>()
                .map((m) => ArtistSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
        albums: (json['albums'] as List?)
                ?.whereType<Map>()
                .map((m) => AlbumSummary.fromJson(Map<String, dynamic>.from(m)))
                .toList() ??
            const [],
      );

  final MusicTrack? topHit;
  final List<MusicTrack> tracks;
  final List<ArtistSummary> artists;
  final List<AlbumSummary> albums;
}

class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    this.description = '',
    this.coverArtUrl = '',
    this.isSmart = false,
    this.smartType = '',
    this.smartConfig = '',
    this.trackCount = 0,
    this.totalDuration = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  factory Playlist.fromJson(Map<String, dynamic> json) => Playlist(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        coverArtUrl: json['cover_art_url']?.toString() ?? '',
        isSmart: json['is_smart'] == true,
        smartType: json['smart_type']?.toString() ?? '',
        smartConfig: json['smart_config']?.toString() ?? '',
        trackCount: (json['track_count'] as num?)?.toInt() ?? 0,
        totalDuration: (json['total_duration'] as num?)?.toInt() ?? 0,
        createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
        updatedAt: (json['updated_at'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String name;
  final String description;
  final String coverArtUrl;
  final bool isSmart;
  final String smartType;
  final String smartConfig;
  final int trackCount;
  final int totalDuration;
  final int createdAt;
  final int updatedAt;
}

class PlaylistCreate {
  final String name;
  final String description;
  final bool isSmart;
  final String smartType;
  final String smartConfig;

  PlaylistCreate({
    required this.name,
    this.description = '',
    this.isSmart = false,
    this.smartType = '',
    this.smartConfig = '',
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'description': description,
    'is_smart': isSmart,
    'smart_type': smartType,
    'smart_config': smartConfig,
  };
}

class PlaylistUpdate {
  final String name;
  final String description;
  final String coverArtUrl;

  PlaylistUpdate({this.name = '', this.description = '', this.coverArtUrl = ''});

  Map<String, dynamic> toJson() => {
    if (name.isNotEmpty) 'name': name,
    if (description.isNotEmpty) 'description': description,
    if (coverArtUrl.isNotEmpty) 'cover_art_url': coverArtUrl,
  };
}

class PlaylistTrack {
  const PlaylistTrack({
    required this.track,
    required this.position,
  });

  factory PlaylistTrack.fromJson(Map<String, dynamic> json) => PlaylistTrack(
        track: MusicTrack.fromJson(json['track'] ?? json),
        position: (json['position'] as num?)?.toInt() ?? 0,
      );

  final MusicTrack track;
  final int position;

  String get trackId => track.id;
}

class DownloadQueueItem {
  const DownloadQueueItem({
    required this.id,
    required this.trackId,
    required this.url,
    this.destinationPath = '',
    this.status = 'pending',
    this.priority = 0,
    this.retryCount = 0,
    this.totalBytes,
    this.downloadedBytes = 0,
    this.errorMessage = '',
    this.wifiOnly = true,
    this.chargingOnly = false,
    this.qualityMode = 'best',
    this.stage = 'pending',
    required this.createdAt,
    this.startedAt,
    this.completedAt,
    this.customTitle,
    this.customArtist,
    this.customThumbnail,
  });

  factory DownloadQueueItem.fromJson(Map<String, dynamic> json) => DownloadQueueItem(
        id: json['id']?.toString() ?? '',
        trackId: json['track_id']?.toString() ?? '',
        url: json['url']?.toString() ?? '',
        destinationPath: json['destination_path']?.toString() ?? '',
        status: json['status']?.toString() ?? 'pending',
        priority: (json['priority'] as num?)?.toInt() ?? 0,
        retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
        totalBytes: (json['total_bytes'] as num?)?.toInt(),
        downloadedBytes: (json['downloaded_bytes'] as num?)?.toInt() ?? 0,
        errorMessage: json['error_message']?.toString() ?? '',
        wifiOnly: json['wifi_only'] == true,
        chargingOnly: json['charging_only'] == true,
        qualityMode: json['quality_mode']?.toString() ?? 'best',
        stage: json['stage']?.toString() ?? 'pending',
        createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
        startedAt: (json['started_at'] as num?)?.toInt(),
        completedAt: (json['completed_at'] as num?)?.toInt(),
        customTitle: json['title']?.toString(),
        customArtist: json['artist']?.toString(),
        customThumbnail: json['thumbnail']?.toString() ?? json['thumbnail_url']?.toString(),
      );

  final String id;
  final String trackId;
  final String url;
  final String destinationPath;
  final String status;
  final int priority;
  final int retryCount;
  final int? totalBytes;
  final int downloadedBytes;
  final String errorMessage;
  final bool wifiOnly;
  final bool chargingOnly;
  final String qualityMode;
  final String stage;
  final int createdAt;
  final int? startedAt;
  final int? completedAt;
  final String? customTitle;
  final String? customArtist;
  final String? customThumbnail;

  String get title => (customTitle != null && customTitle!.isNotEmpty) ? customTitle! : trackId;
  String get artist => customArtist ?? '';
  String get thumbnail => customThumbnail ?? '';

  String displayTitle([Map<String, MusicTrack>? metadataCache]) {
    if (customTitle != null && customTitle!.isNotEmpty) return customTitle!;
    if (metadataCache != null && metadataCache.containsKey(trackId)) {
      final t = metadataCache[trackId]!;
      if (t.title.isNotEmpty) return t.title;
    }
    return trackId;
  }

  String displayArtist([Map<String, MusicTrack>? metadataCache]) {
    if (customArtist != null && customArtist!.isNotEmpty) return customArtist!;
    if (metadataCache != null && metadataCache.containsKey(trackId)) {
      final t = metadataCache[trackId]!;
      if (t.artist.isNotEmpty) return t.artist;
    }
    return 'LifeOS Library';
  }

  String displayThumbnail([Map<String, MusicTrack>? metadataCache]) {
    if (customThumbnail != null && customThumbnail!.isNotEmpty) return customThumbnail!;
    if (metadataCache != null && metadataCache.containsKey(trackId)) {
      final t = metadataCache[trackId]!;
      if (t.thumbnail.isNotEmpty) return t.thumbnail;
    }
    return '';
  }

  double? get progress => (totalBytes != null && totalBytes! > 0)
      ? (downloadedBytes / totalBytes!).clamp(0.0, 1.0)
      : null;

  DownloadQueueItem copyWith({
    String? id,
    String? trackId,
    String? url,
    String? destinationPath,
    String? status,
    int? priority,
    int? retryCount,
    int? totalBytes,
    int? downloadedBytes,
    String? errorMessage,
    bool? wifiOnly,
    bool? chargingOnly,
    String? qualityMode,
    String? stage,
    int? createdAt,
    int? startedAt,
    int? completedAt,
    String? customTitle,
    String? customArtist,
    String? customThumbnail,
  }) {
    return DownloadQueueItem(
      id: id ?? this.id,
      trackId: trackId ?? this.trackId,
      url: url ?? this.url,
      destinationPath: destinationPath ?? this.destinationPath,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      retryCount: retryCount ?? this.retryCount,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      errorMessage: errorMessage ?? this.errorMessage,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      chargingOnly: chargingOnly ?? this.chargingOnly,
      qualityMode: qualityMode ?? this.qualityMode,
      stage: stage ?? this.stage,
      createdAt: createdAt ?? this.createdAt,
      startedAt: startedAt ?? this.startedAt,
      completedAt: completedAt ?? this.completedAt,
      customTitle: customTitle ?? this.customTitle,
      customArtist: customArtist ?? this.customArtist,
      customThumbnail: customThumbnail ?? this.customThumbnail,
    );
  }

  /// Plain-language quality label without emojis or technical jargon.
  String get friendlyQualityLabel {
    switch (qualityMode.trim().toLowerCase()) {
      case 'fast':
        return 'Quick Save';
      case 'offline':
        return 'Offline';
      default:
        return 'Best Quality';
    }
  }

  /// Plain-language status and stage label for everyday users.
  String get friendlyStatusLabel {
    final s = status.trim().toUpperCase();
    switch (s) {
      case 'PENDING':
        return 'Waiting in line';
      case 'DOWNLOADING':
        switch (stage.trim().toLowerCase()) {
          case 'resolving':
            return 'Finding song...';
          case 'tagging':
            return 'Adding cover & info...';
          default:
            final pct = progress != null ? ' ${(progress! * 100).round()}%' : '';
            return 'Downloading$pct...';
        }
      case 'COMPLETED':
        return 'Saved to Library';
      case 'FAILED':
        return "Couldn't download";
      case 'CANCELLED':
        return 'Cancelled';
      default:
        return 'Queued';
    }
  }

  /// Translates raw backend/yt-dlp errors into a short plain-language message.
  static String friendlyErrorMessage(String rawError) {
    final msg = rawError.trim();
    if (msg.isEmpty) {
      return 'Something interrupted this download. Tap Retry to try again.';
    }
    final lower = msg.toLowerCase();
    if (lower.contains('cancelled')) {
      return 'Download was cancelled before finishing.';
    }
    if (lower.contains('403') || lower.contains('forbidden')) {
      return 'The source blocked this request temporarily. Try again in a moment.';
    }
    if (lower.contains('429') || lower.contains('too many requests')) {
      return 'Too many requests right now. Wait a few seconds and tap Retry.';
    }
    if (lower.contains('404') || lower.contains('unavailable') || lower.contains('private video')) {
      return 'This song is no longer available from this source.';
    }
    if (lower.contains('timeout') || lower.contains('deadline exceeded')) {
      return 'The download took too long to respond. Tap Retry to try again.';
    }
    if (lower.contains('no space') || lower.contains('disk full')) {
      return 'Your home server is running low on storage space.';
    }
    if (lower.contains('connection') || lower.contains('socket') || lower.contains('dns') || lower.contains('network')) {
      return 'Lost connection while downloading. Check internet and tap Retry.';
    }
    if (lower.contains('unexpected yt-dlp') || lower.contains('exit status')) {
      return 'Could not extract audio for this track. Try Quick Save or Retry.';
    }
    return 'Download failed. Tap Retry, or expand details below.';
  }
}

class DownloadQueueCreate {
  final String trackId;
  final String url;
  final int priority;
  final bool wifiOnly;
  final bool chargingOnly;
  final String qualityMode;

  DownloadQueueCreate({
    required this.trackId,
    required this.url,
    this.priority = 0,
    this.wifiOnly = true,
    this.chargingOnly = false,
    this.qualityMode = 'best',
  });

  Map<String, dynamic> toJson() => {
    'track_id': trackId,
    'url': url,
    'priority': priority,
    'wifi_only': wifiOnly,
    'charging_only': chargingOnly,
    'quality_mode': qualityMode,
  };
}

class ListeningEvent {
  const ListeningEvent({
    required this.id,
    required this.trackId,
    required this.playedAt,
    this.positionMs = 0,
    this.durationMs,
    this.completionRate,
    this.skipped = false,
    this.source = '',
    this.title = '',
    this.artist = '',
    this.album = '',
    this.thumbnailUrl = '',
  });

  factory ListeningEvent.fromJson(Map<String, dynamic> json) => ListeningEvent(
        id: json['id']?.toString() ?? '',
        trackId: json['track_id']?.toString() ?? '',
        playedAt: (json['played_at'] as num?)?.toInt() ?? 0,
        positionMs: (json['position_ms'] as num?)?.toInt() ?? 0,
        durationMs: (json['duration_ms'] as num?)?.toInt(),
        completionRate: (json['completion_rate'] as num?)?.toDouble(),
        skipped: json['skipped'] == true,
        source: json['source']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        artist: json['artist']?.toString() ?? '',
        album: json['album']?.toString() ?? '',
        thumbnailUrl: json['thumbnail_url']?.toString() ?? '',
      );

  Map<String, dynamic> toJson() => {
    'track_id': trackId,
    'position_ms': positionMs,
    'duration_ms': durationMs,
    'completion_rate': completionRate,
    'skipped': skipped,
    'source': source,
  };

  final String id;
  final String trackId;
  final int playedAt;
  final int positionMs;
  final int? durationMs;
  final double? completionRate;
  final bool skipped;
  final String source;
  final String title;
  final String artist;
  final String album;
  final String thumbnailUrl;
}

class MusicStats {
  const MusicStats({
    required this.totalPlays,
    required this.uniqueTracks,
    required this.uniqueArtists,
    required this.totalMs,
    required this.topArtists,
    required this.topGenres,
  });

  factory MusicStats.fromJson(Map<String, dynamic> json) => MusicStats(
        totalPlays: (json['total_plays'] as num?)?.toInt() ?? 0,
        uniqueTracks: (json['unique_tracks'] as num?)?.toInt() ?? 0,
        uniqueArtists: (json['unique_artists'] as num?)?.toInt() ?? 0,
        totalMs: (json['total_ms'] as num?)?.toInt() ?? 0,
        topArtists: (json['top_artists'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        topGenres: (json['top_genres'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      );

  factory MusicStats.empty() => const MusicStats(
        totalPlays: 0,
        uniqueTracks: 0,
        uniqueArtists: 0,
        totalMs: 0,
        topArtists: [],
        topGenres: [],
      );

  final int totalPlays;
  final int uniqueTracks;
  final int uniqueArtists;
  final int totalMs;
  final List<String> topArtists;
  final List<String> topGenres;
}
