import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:on_audio_query/on_audio_query.dart';
import '../../../../api_client.dart';
import '../../../../core/audio_dsp_service.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../core/music_playback/playback_controller.dart';
import '../../../../core/music_playback/playback_models.dart';
import '../../../../core/telemetry/telemetry_reporter.dart';
import '../../../../database/database.dart' hide MusicTrack, Playlist;
import '../../../../theme/app_skin_manager.dart';
import 'components/download_quality_dialog.dart';
import 'components/download_queue_sheet.dart';
import 'components/music_ambient_backdrop.dart';
import 'components/music_mini_player.dart';
import 'components/music_stats_sheet.dart';
import 'components/poweramp_bottom_nav_bar.dart';
import 'components/poweramp_menu_sheet.dart';
import 'components/poweramp_motion.dart';
import 'lyrics_sync_viewer.dart';
import 'pages/album_detail_page.dart';
import 'pages/artist_detail_page.dart';
import 'playlists/add_to_playlist_sheet.dart';
import 'playlists/playlist_detail_sheet.dart';
import 'poweramp_equalizer_modal.dart';
import 'poweramp_now_playing_sheet.dart';
import 'poweramp_queue_sheet.dart';
import 'poweramp_search_view.dart';
import 'track_metadata_modal.dart';
import 'tabs/all_tracks_sliver.dart';
import 'tabs/artists_and_genres_slivers.dart';
import 'tabs/feed_home_sliver.dart';
import 'tabs/history_sliver.dart';
import 'tabs/liked_songs_sliver.dart';
import 'tabs/offline_tracks_sliver.dart';
import 'tabs/playlists_tab_sliver.dart';
import 'tabs/smart_mixes_sliver.dart';

export 'components/download_queue_sheet.dart';
export 'components/heart_button.dart';
export 'components/music_mini_player.dart';
export 'components/music_search_bar.dart';
export 'components/music_stats_sheet.dart';
export 'playlists/add_to_playlist_sheet.dart';
export 'playlists/create_playlist_dialog.dart';
export 'playlists/playlist_detail_sheet.dart';
export 'tabs/all_tracks_sliver.dart';
export 'tabs/artists_and_genres_slivers.dart';
export 'tabs/feed_home_sliver.dart';
export 'tabs/history_sliver.dart';
export 'tabs/liked_songs_sliver.dart';
export 'tabs/offline_tracks_sliver.dart';
export 'tabs/playlists_tab_sliver.dart';
export 'tabs/smart_mixes_sliver.dart';

class MusicDashboardWidget extends StatefulWidget {
  const MusicDashboardWidget({super.key});

  /// Cache for track genre classification
  static final Map<String, String> _trackGenreCache = {};

  /// Static helper for testing and track-level memoized genre classification.
  static String classifyTrackGenre(MusicTrack t) {
    final cacheKey = '${t.id}:${t.title}:${t.artist}:${t.album}';
    final cached = _trackGenreCache[cacheKey];
    if (cached != null) return cached;

    final combined = '${t.title} ${t.artist} ${t.album}'.toLowerCase();
    final greekRegex = RegExp(r'[\u0370-\u03FF]');

    String genre;
    if (greekRegex.hasMatch(t.title) ||
        greekRegex.hasMatch(t.artist) ||
        combined.contains('parios') ||
        combined.contains('mitropanos') ||
        combined.contains('sfakianakis') ||
        combined.contains('remos') ||
        combined.contains('argiros') ||
        combined.contains('vertis') ||
        combined.contains('pantelidis') ||
        combined.contains('papakonstantinou') ||
        combined.contains('laiko') ||
        combined.contains('zeimbekiko')) {
      genre = '🏛️ Greek / Ελληνικά';
    } else if (combined.contains('rock') ||
        combined.contains('metal') ||
        combined.contains('queen') ||
        combined.contains('metallica') ||
        combined.contains('nirvana') ||
        combined.contains('scorpions') ||
        combined.contains('pink floyd') ||
        combined.contains('guitar') ||
        combined.contains('punk') ||
        combined.contains('linkin park')) {
      genre = '🎸 Rock & Metal';
    } else if (combined.contains('rap') ||
        combined.contains('hip hop') ||
        combined.contains('hip-hop') ||
        combined.contains('trap') ||
        combined.contains('eminem') ||
        combined.contains('drake') ||
        combined.contains('kanye') ||
        combined.contains('tupac') ||
        combined.contains('snoop') ||
        combined.contains('kendrick') ||
        combined.contains('light') ||
        combined.contains('snik') ||
        combined.contains('toquel') ||
        combined.contains('trannos')) {
      genre = '🎤 Hip-Hop & Rap';
    } else if (combined.contains('edm') ||
        combined.contains('house') ||
        combined.contains('dance') ||
        combined.contains('techno') ||
        combined.contains('club') ||
        combined.contains('remix') ||
        combined.contains('tiesto') ||
        combined.contains('guetta') ||
        combined.contains('avicii') ||
        combined.contains('calvin') ||
        combined.contains('garrix')) {
      genre = '⚡ Electronic & Club';
    } else if (combined.contains('acoustic') ||
        combined.contains('ballad') ||
        combined.contains('unplugged') ||
        combined.contains('piano') ||
        combined.contains('slow') ||
        combined.contains('love') ||
        combined.contains('romantic')) {
      genre = '🌙 Acoustic & Ballads';
    } else if (combined.contains('chill') ||
        combined.contains('lofi') ||
        combined.contains('lo-fi') ||
        combined.contains('ambient') ||
        combined.contains('jazz') ||
        combined.contains('relax') ||
        combined.contains('focus') ||
        combined.contains('blues')) {
      genre = '☕ Chill & Relax';
    } else {
      genre = '✨ Pop & Chart Hits';
    }

    _trackGenreCache[cacheKey] = genre;
    return genre;
  }

  static void clearGenreCache() {
    _trackGenreCache.clear();
  }

  static _MusicDashboardWidgetState? activeInstance;

  static void openNowPlayingGlobal([MusicTrack? track]) {
    activeInstance?._openNowPlaying(track);
  }

  @override
  State<MusicDashboardWidget> createState() => _MusicDashboardWidgetState();
}

class _MusicDashboardWidgetState extends State<MusicDashboardWidget> {
  final OnAudioQuery _audioQuery = OnAudioQuery();
  final TextEditingController _searchCtrl = TextEditingController();

  List<MusicTrack> _results = [];
  List<ArtistSummary> _richArtists = [];
  List<AlbumSummary> _richAlbums = [];
  MusicTrack? _richTopHit;
  final List<_MusicDetailRoute> _detailStack = [];
  List<SongModel> _phoneSongs = [];
  bool _isSearching = false;
  String? _searchError;
  Timer? _debounceTimer;
  // Answers arrive out of order when the user types fast. Only the newest
  // query is allowed to write the results.
  int _searchSeq = 0;

  String _currentTitle = '';
  String _currentArtist = '';
  String _currentAlbum = '';
  String _currentTrackId = '';
  String _currentStreamUrl = '';
  String _currentThumbnail = '';

  final Set<String> _downloading = {};
  final Set<String> _offlineDownloading = {};

  bool get _canPlay => _pc.isAvailable;
  bool get _hasActivePlayback => _canPlay && _pc.currentItem != null;
  PlaybackController get _pc => PlaybackController.instance;

  int _libraryTab = -1; // -1 = Library Hub, 0..8 = category views
  int _bottomNavIndex = 0;
  late final PageController _pageController;
  String? _selectedArtist;
  String? _selectedGenre;
  String _localTrackFilter = '';
  TrackSortOption _trackSortOption = TrackSortOption.titleAsc;
  final TextEditingController _localFilterCtrl = TextEditingController();

  bool _hasPrecachedMixesOnLaunch = false;
  List<MusicTrack> _recommendedTracks = [];
  List<MusicTrack> _dailyMixTracks = [];
  String? _lastShownPlaybackError;

  @override
  void initState() {
    super.initState();
    MusicDashboardWidget.activeInstance = this;
    MusicNavigation.onOpenArtist = ({artistId, required artistName, thumbnailHint}) {
      if (!mounted) return;
      MusicNavigation.dismissKeyboard();
      setState(() {
        _detailStack.add(_MusicDetailRoute.artist(
          artistId: artistId,
          artistName: artistName,
          thumbnailHint: thumbnailHint,
        ));
      });
    };
    MusicNavigation.onOpenAlbum = ({required albumId, required albumTitle, artistName, artistId, thumbnailHint}) {
      if (!mounted) return;
      MusicNavigation.dismissKeyboard();
      setState(() {
        _detailStack.add(_MusicDetailRoute.album(
          albumId: albumId,
          albumTitle: albumTitle,
          artistName: artistName,
          artistId: artistId,
          thumbnailHint: thumbnailHint,
        ));
      });
    };
    _pageController = PageController(initialPage: 0);
    unawaited(AudioDspService.instance.init());
    unawaited(_pc.ensureInitialized());
    _loadPhoneSongs();
    MusicRepository.instance.refresh();
    MusicRepository.instance.loadOffline();
    MusicRepository.instance.tracks.addListener(_tracksChanged);
    MusicRepository.instance.downloadQueue.addListener(_downloadQueueChanged);
    _pc.addListener(_playbackChanged);
    _playbackChanged();
    _triggerSmartMixesPrecache(MusicRepository.instance.tracks.value);
  }

  void _playbackChanged() {
    final item = _pc.currentItem;
    if (!mounted) return;

    final err = _pc.playbackError;
    if (err != null && err != _lastShownPlaybackError) {
      _lastShownPlaybackError = err;
      final bottomMargin = (_hasActivePlayback ? 128.0 : 58.0) +
          MediaQuery.paddingOf(context).bottom;
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.fromLTRB(14, 0, 14, bottomMargin),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: context.skin.red.withValues(alpha: 0.6)),
          ),
          backgroundColor: context.skin.bg1,
          content: Text(
            err,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.skin.fg, fontSize: 13),
          ),
          duration: const Duration(seconds: 3),
          action: SnackBarAction(
            label: 'Retry',
            textColor: context.skin.accent,
            onPressed: () {
              final idx = _pc.currentIndex;
              if (idx >= 0 && idx < _pc.queue.length) {
                _pc.playAt(idx);
              }
            },
          ),
        ),
      );
    } else if (err == null) {
      _lastShownPlaybackError = null;
    }

    if (item == null) {
      if (_currentTrackId.isNotEmpty) {
        setState(() {
          _currentTrackId = '';
          _currentStreamUrl = '';
          _currentTitle = '';
          _currentArtist = '';
          _currentAlbum = '';
          _currentThumbnail = '';
        });
      }
      return;
    }
    if (item.id == _currentTrackId) return;
    setState(() {
      _currentTrackId = item.id;
      _currentStreamUrl = item.url;
      _currentTitle = item.title;
      _currentArtist = item.artist;
      _currentAlbum = item.album;
      _currentThumbnail = item.thumbnail;
    });
    TelemetryReporter.instance
        .track('music', 'track_streamed', {'track_id': item.id});
  }

  void _tracksChanged() {
    _lastGroupedTracks = null;
    _cachedGenreGroups = null;
    _lastArtistTracks = null;
    _cachedArtistGroups = null;
    _lastShuffleSource = null;
    _cachedShuffledTracks = null;
    final currentTracks = MusicRepository.instance.tracks.value;
    final libraryIds = currentTracks.map((t) => t.id).toSet();
    final done = _downloading.intersection(libraryIds);
    if (done.isNotEmpty) {
      setState(() => _downloading.removeAll(done));
    }
    if (currentTracks.isNotEmpty) {
      _triggerSmartMixesPrecache(currentTracks);
    }
  }

  void _triggerSmartMixesPrecache(List<MusicTrack> tracks) {
    if (tracks.isEmpty || _hasPrecachedMixesOnLaunch) return;
    _hasPrecachedMixesOnLaunch = true;

    if (!PlaybackController.instance.dataSaver) {
      // Immediately pre-cache top items from instant smart playlists
      final quick = tracks.where((t) => t.duration > 0 && t.duration <= 210).take(1);
      final recent = tracks.where((t) => t.duration > 0 && t.duration <= 600).toList().reversed.take(1);
      for (final t in [...quick, ...recent]) {
        PlaybackController.instance.precacheTrack(t.id);
      }
    }

    // Eagerly fetch remote recommendations and daily mix from host daemon
    _loadRecommendationsAndDailyMix(tracks);
  }

  Future<void> _loadRecommendationsAndDailyMix(List<MusicTrack> tracks) async {
    try {
      final recs = await MusicRepository.instance.getRecommendations(limit: 12);
      if (mounted && recs.isNotEmpty) {
        setState(() => _recommendedTracks = recs);
        if (!PlaybackController.instance.dataSaver) {
          for (final t in recs.where((t) => t.duration > 0 && t.duration <= 600).take(1)) {
            PlaybackController.instance.precacheTrack(t.id);
          }
        }
      }
    } catch (e) {
      debugPrint('Precache recommendations error: $e');
    }

    try {
      String? topArtist;
      if (tracks.isNotEmpty) {
        final counts = <String, int>{};
        for (final t in tracks) {
          final a = t.artist.trim();
          if (a.isNotEmpty && a.toLowerCase() != 'unknown' && a.toLowerCase() != 'unknown artist') {
            counts[a] = (counts[a] ?? 0) + 1;
          }
        }
        if (counts.isNotEmpty) {
          topArtist = counts.entries.reduce((a, b) => a.value > b.value ? a : b).key;
        }
      }

      if (topArtist != null && topArtist.isNotEmpty) {
        final daily = await MusicRepository.instance.getDailyMix(seed: topArtist, limit: 20);
        if (mounted && daily.isNotEmpty) {
          setState(() => _dailyMixTracks = daily);
          for (final t in daily.where((t) => t.duration > 0 && t.duration <= 600).take(1)) {
            PlaybackController.instance.precacheTrack(t.id);
          }
        }
      }
    } catch (e) {
      debugPrint('Precache daily mix error: $e');
    }
  }

  void _downloadQueueChanged() {
    if (!mounted) return;
    final queue = MusicRepository.instance.downloadQueue.value;
    final finishedOrFailed = queue
        .where((q) {
          final s = q.status.toUpperCase();
          return s == 'COMPLETED' || s == 'FAILED' || s == 'CANCELLED';
        })
        .map((q) => q.trackId)
        .toSet();

    if (_downloading.any(finishedOrFailed.contains)) {
      setState(() {
        _downloading.removeWhere(finishedOrFailed.contains);
      });
    }
  }

  @override
  void dispose() {
    if (MusicDashboardWidget.activeInstance == this) {
      MusicDashboardWidget.activeInstance = null;
      MusicNavigation.onOpenArtist = null;
      MusicNavigation.onOpenAlbum = null;
    }
    _debounceTimer?.cancel();
    MusicRepository.instance.tracks.removeListener(_tracksChanged);
    MusicRepository.instance.downloadQueue.removeListener(_downloadQueueChanged);
    _pc.removeListener(_playbackChanged);
    _searchCtrl.dispose();
    _localFilterCtrl.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onBottomNavTap(int index) {
    if (index == 3) {
      PowerampMenuSheet.show(context);
    } else {
      setState(() {
        _detailStack.clear();
        _bottomNavIndex = index;
      });
      _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeInOutCubic,
      );
    }
  }

  Future<void> _loadPhoneSongs() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _audioQuery.checkAndRequest();
      final songs = await _audioQuery.querySongs(sortType: SongSortType.TITLE);
      if (mounted) setState(() => _phoneSongs = songs);
    } catch (_) {}
  }

  void _onSearchChanged(String val) {
    _debounceTimer?.cancel();
    if (val.trim().isEmpty) {
      _searchSeq++;
      setState(() {
        _results = [];
        _richArtists = [];
        _richAlbums = [];
        _richTopHit = null;
        _isSearching = false;
        _searchError = null;
      });
      return;
    }
    _debounceTimer = Timer(const Duration(milliseconds: 200), () {
      _search(val.trim());
    });
  }

  Future<void> _search(String q) async {
    if (q.isEmpty) return;
    final seq = ++_searchSeq;
    setState(() {
      _isSearching = true;
      _searchError = null;
    });
    try {
      final rich = await MusicRepository.instance.searchRich(q);
      if (seq != _searchSeq) return; // a newer query already answered
      if (mounted) {
        final tracks = rich.tracks;
        setState(() {
          _results = tracks;
          _richArtists = rich.artists;
          _richAlbums = rich.albums;
          _richTopHit = rich.topHit;
          _isSearching = false;
          _searchError = (tracks.isEmpty && rich.artists.isEmpty && rich.albums.isEmpty)
              ? 'No results found'
              : null;
        });
        if (tracks.isNotEmpty) {
          final top = tracks.first;
          if (top.duration > 0 && top.duration <= 900) {
            PlaybackController.instance.precacheTrack(top.id);
          }
        }
      }
    } catch (e) {
      debugPrint('Music search error: $e');
      if (mounted && seq == _searchSeq) {
        setState(() {
          _results = [];
          _richArtists = [];
          _richAlbums = [];
          _richTopHit = null;
          _isSearching = false;
          _searchError = 'Search failed. Check your connection and try again.';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Search failed: $e'),
            backgroundColor: context.skin.red,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
  }

  Future<void> _download(MusicTrack track, [String? qualityMode]) async {
    String mode = qualityMode ?? 'best';
    if (qualityMode == null) {
      final selected = await DownloadQualitySheet.show(context, track: track);
      if (selected == null) return;
      if (selected == 'offline') {
        await _downloadOffline(track);
        return;
      }
      mode = selected;
    }
    setState(() => _downloading.add(track.id));
    try {
      await MusicRepository.instance.download(track, qualityMode: mode);
      if (mounted) {
        final modeLabel = mode == 'best' ? 'Lossless / Best' : 'Fast';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Downloading "${track.title}" ($modeLabel)...'),
            backgroundColor: context.skin.bg1,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _downloading.remove(track.id));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Download failed: $e'),
            backgroundColor: context.skin.red,
          ),
        );
      }
    }
  }

  Future<void> _downloadOffline(MusicTrack track) async {
    setState(() => _offlineDownloading.add(track.id));
    try {
      await MusicRepository.instance.downloadOffline(track);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Saved "${track.title}" for offline playback'),
            backgroundColor: context.skin.bg1,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Offline download failed: $e'),
            backgroundColor: context.skin.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _offlineDownloading.remove(track.id));
      }
    }
  }

  String _streamUrlFor(String trackId) {
    final offline = MusicRepository.instance.offlineFilePath(trackId);
    if (offline != null && offline.isNotEmpty) {
      return offline;
    }
    for (final t in MusicRepository.instance.tracks.value) {
      if (t.id == trackId && t.filePath.isNotEmpty) {
        return '${ApiClient.instance.daemonUrl}/api/v1/music/stream/?id=${Uri.encodeComponent(trackId)}';
      }
    }
    return '${ApiClient.instance.daemonUrl}/api/v1/music/ytstream/stream?id=${Uri.encodeComponent(trackId)}&proxy=true';
  }

  void _playTrackList(List<MusicTrack> list, int startIndex) {
    if (!_canPlay) {
      _webPlaybackNotice(list.isNotEmpty && startIndex >= 0 && startIndex < list.length ? list[startIndex] : null);
      return;
    }
    final queue = list
        .map((t) => PlaybackItem(
              id: t.id,
              url: _streamUrlFor(t.id),
              title: t.title,
              artist: t.artist,
              artistId: t.artistId,
              thumbnail: t.thumbnail,
              album: t.album,
              albumId: t.albumId,
            ))
        .toList();
    _pc.playQueue(queue, startIndex: startIndex);
  }

  void _webPlaybackNotice([MusicTrack? track]) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Audio playback engine is currently initializing or unavailable.',
        ),
        backgroundColor: context.skin.bg1,
        action: track != null
            ? SnackBarAction(
                label: 'Download',
                textColor: context.skin.accent,
                onPressed: () => _download(track),
              )
            : null,
      ),
    );
    if (track != null) {
      TrackMetadataModal.show(
        context,
        title: track.title,
        artist: track.artist,
        album: track.album,
        trackId: track.id,
        url: _streamUrlFor(track.id),
        duration: Duration(seconds: track.duration.round()),
        track: track,
      );
    }
  }

  void _openNowPlaying([MusicTrack? specificTrack]) {
    if (!_canPlay || _pc.player == null) {
      _webPlaybackNotice(specificTrack);
      return;
    }
    final activeItem = _pc.currentItem;
    final trackId = specificTrack?.id ?? (activeItem?.id.isNotEmpty == true ? activeItem!.id : _currentTrackId);
    final title = specificTrack?.title ?? (activeItem?.title.isNotEmpty == true ? activeItem!.title : _currentTitle);
    final artist = specificTrack?.artist ?? (activeItem?.artist.isNotEmpty == true ? activeItem!.artist : _currentArtist);
    final album = specificTrack?.album ?? (activeItem?.album.isNotEmpty == true ? activeItem!.album : _currentAlbum);
    final thumb = specificTrack?.thumbnail ?? (activeItem?.thumbnail.isNotEmpty == true ? activeItem!.thumbnail : _currentThumbnail);
    final streamUrl = specificTrack != null ? _streamUrlFor(specificTrack.id) : (activeItem?.url.isNotEmpty == true ? activeItem!.url : _currentStreamUrl);

    final curTrack = specificTrack ?? MusicRepository.instance.tracks.value.firstWhere(
      (t) => t.id == trackId,
      orElse: () => MusicTrack(
        id: trackId,
        title: title,
        artist: artist,
        album: album,
        thumbnail: thumb,
        duration: 0,
      ),
    );

    final isDesktop = MediaQuery.of(context).size.width >= 820;
    Navigator.of(context).push(
      MusicMotionRoutes.nowPlayingRoute(
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: isDesktop ? 1040 : double.infinity),
          child: Material(
            color: Colors.transparent,
            child: PowerampNowPlayingSheet(
              player: _pc.player!,
              title: title,
              artist: artist,
              album: album,
              trackId: trackId,
              streamUrl: streamUrl,
              thumbnailUrl: thumb,
              isDownloaded: MusicRepository.instance.tracks.value
                  .any((t) => t.id == trackId),
              isOfflineLocal: MusicRepository.instance.isOffline(trackId),
              queue: _pc.queue,
              currentIndex: _pc.currentIndex,
              onNext: _pc.next,
              onPrev: _pc.previous,
              onDownload: () => _download(curTrack),
              onDownloadOffline: () => _downloadOffline(curTrack),
              onDelete: () => _confirmDeleteTrack(curTrack),
              onDownloadTrack: (t) => _download(t),
              onDownloadOfflineTrack: (t) => _downloadOffline(t),
              onDeleteTrack: (t) => _confirmDeleteTrack(t),
              onOpenQueue: _openQueueSheet,
              onPlayIndex: _pc.playIndex,
              onRemove: _pc.removeAt,
              onClearQueue: _pc.clearQueue,
              onReorder: _pc.reorderQueue,
              repeat: _pc.repeat,
              shuffle: _pc.shuffle,
              onRepeatChanged: (mode) => _pc.setRepeat(mode),
              onShuffleChanged: (mode) => _pc.setShuffle(mode),
            ),
          ),
        ),
      ),
    );
  }

  void _openQueueSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PowerampQueueSheet(
        queue: _pc.queue,
        currentIndex: _pc.currentIndex,
        onPlayIndex: _pc.playIndex,
        onRemove: _pc.removeAt,
        onClear: _pc.clearQueue,
        onReorder: _pc.reorderQueue,
      ),
    );
  }

  void _openLyrics() {
    if (!_canPlay || _pc.player == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        height: MediaQuery.of(context).size.height * 0.7,
        decoration: BoxDecoration(
          color: context.skin.bg0,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 12),
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Expanded(
              child: LyricsSyncViewer(
                title: _currentTitle,
                artist: _currentArtist,
                player: _pc.player!,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDeleteOffline(OfflineMusicTrack o) {
    final skin = context.skin;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: skin.bg1,
        title: Row(
          children: [
            Icon(Icons.phonelink_erase_rounded,
                color: skin.yellow, size: 24),
            const SizedBox(width: 8),
            Text('Remove from Device',
                style: TextStyle(
                    color: skin.fg,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'Remove "${o.title}" from this device? The song stays in your server library.',
          style: TextStyle(color: skin.textMuted, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel',
                style: TextStyle(color: skin.textMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: skin.red.withValues(alpha: 0.2),
              foregroundColor: skin.red,
              side: BorderSide(color: skin.red, width: 1),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              await MusicRepository.instance.deleteOffline(o.id);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Removed "${o.title}" from this device'),
                    backgroundColor: skin.bg1,
                  ),
                );
              }
            },
            child: const Text('Remove'),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteTrack(MusicTrack t) {
    final skin = context.skin;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: skin.bg1,
        title: Row(
          children: [
            Icon(Icons.delete_outline_rounded,
                color: skin.red, size: 24),
            const SizedBox(width: 8),
            Text('Delete Song',
                style: TextStyle(
                    color: skin.fg,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'Delete "${t.title}" from your downloaded library and disk?',
          style: TextStyle(color: skin.textMuted, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel',
                style: TextStyle(color: skin.textMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: skin.red.withValues(alpha: 0.2),
              foregroundColor: skin.red,
              side: BorderSide(color: skin.red, width: 1),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              final ok = await MusicRepository.instance.deleteTrack(t.id);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(ok
                        ? 'Deleted "${t.title}" from library'
                        : 'Could not delete "${t.title}"'),
                    backgroundColor:
                        ok ? skin.bg1 : skin.red,
                  ),
                );
              }
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  void _addToPlaylist(MusicTrack track) {
    AddToPlaylistSheet.show(context, track);
  }

  // Memoized genre groups for library tracks
  List<MusicTrack>? _lastGroupedTracks;
  Map<String, List<MusicTrack>>? _cachedGenreGroups;

  bool _areTrackListsIdentical(List<MusicTrack> a, List<MusicTrack>? b) {
    if (b == null || a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
    }
    return true;
  }

  Map<String, List<MusicTrack>> _groupTracksByGenre(List<MusicTrack> tracks) {
    if (_cachedGenreGroups != null &&
        _areTrackListsIdentical(tracks, _lastGroupedTracks)) {
      return _cachedGenreGroups!;
    }

    final Map<String, List<MusicTrack>> genreMap = {
      '🏛️ Greek / Ελληνικά': [],
      '🎸 Rock & Metal': [],
      '✨ Pop & Chart Hits': [],
      '🎤 Hip-Hop & Rap': [],
      '⚡ Electronic & Club': [],
      '🌙 Acoustic & Ballads': [],
      '☕ Chill & Relax': [],
    };

    for (final t in tracks) {
      final genre = MusicDashboardWidget.classifyTrackGenre(t);
      genreMap[genre]?.add(t);
    }

    genreMap.removeWhere((_, list) => list.isEmpty);
    _lastGroupedTracks = List<MusicTrack>.unmodifiable(tracks);
    _cachedGenreGroups = genreMap;
    return genreMap;
  }

  List<MusicTrack>? _lastArtistTracks;
  Map<String, List<MusicTrack>>? _cachedArtistGroups;
  List<MusicTrack>? _lastShuffleSource;
  List<MusicTrack>? _cachedShuffledTracks;

  Map<String, List<MusicTrack>> _groupTracksByArtist(List<MusicTrack> tracks) {
    if (_cachedArtistGroups != null &&
        _lastArtistTracks != null &&
        listEquals(_lastArtistTracks, tracks)) {
      return _cachedArtistGroups!;
    }
    final Map<String, List<MusicTrack>> artistMap = {};
    for (final t in tracks) {
      final key = t.artist.trim().isNotEmpty ? t.artist.trim() : 'Unknown Artist';
      artistMap.putIfAbsent(key, () => []).add(t);
    }
    _lastArtistTracks = List<MusicTrack>.unmodifiable(tracks);
    _cachedArtistGroups = artistMap;
    return artistMap;
  }

  Map<String, ({String desc, IconData icon, Color color, List<MusicTrack> list})>
      _generateSmartMixes(List<MusicTrack> tracks, AppSkin skin) {
    final quick = tracks.where((t) => t.duration > 0 && t.duration <= 210).toList();
    final deep = tracks.where((t) => t.duration > 300).toList();
    if (_cachedShuffledTracks == null ||
        _lastShuffleSource == null ||
        !listEquals(_lastShuffleSource, tracks)) {
      _lastShuffleSource = List<MusicTrack>.unmodifiable(tracks);
      _cachedShuffledTracks = List<MusicTrack>.from(tracks)..shuffle();
    }
    final shuffled = _cachedShuffledTracks!;
    final recent = tracks.reversed.take(30).toList();

    final playedTracks = tracks.where((t) => t.playCount > 0).toList()
      ..sort((a, b) => b.playCount.compareTo(a.playCount));
    final dailyList = _dailyMixTracks.isNotEmpty
        ? _dailyMixTracks
        : (playedTracks.isNotEmpty ? playedTracks : recent);

    return {
      '🌅 Daily Mix': (
        desc: 'Personalized mix of your favorites & top artists',
        icon: Icons.wb_sunny_rounded,
        color: skin.orange,
        list: dailyList,
      ),
      if (_recommendedTracks.isNotEmpty)
        '✨ For You / Radar': (
          desc: 'Algorithmic recommendations tuned to your taste',
          icon: Icons.auto_awesome_rounded,
          color: skin.purple,
          list: _recommendedTracks,
        ),
      '⚡ Quick Hits': (
        desc: 'Upbeat tracks under 3.5 minutes',
        icon: Icons.bolt_rounded,
        color: skin.yellow,
        list: quick,
      ),
      '🧘 Deep Sessions': (
        desc: 'Extended tracks & deep sessions',
        icon: Icons.headphones_rounded,
        color: skin.aqua,
        list: deep,
      ),
      '🎲 Discovery Shuffle': (
        desc: 'Dynamic random library mix',
        icon: Icons.shuffle_rounded,
        color: skin.blue,
        list: shuffled,
      ),
      '📥 Recent Downloads': (
        desc: 'Newest additions to your vault',
        icon: Icons.history_rounded,
        color: skin.accent,
        list: recent,
      ),
    };
  }

  void _openPlaylistDetail(Playlist playlist) {
    PlaylistDetailSheet.show(
      context,
      playlist: playlist,
      canPlay: _canPlay,
      playbackController: _pc,
      onWebNotice: _webPlaybackNotice,
      streamUrlFor: _streamUrlFor,
    );
  }

  Widget _buildLibraryTabs(
      int trackCount, int artistCount, int genreCount, int mixCount, AppSkin skin) {
    final offlineCount =
        MusicRepository.instance.offlineTracks.value.length;
    final likedCount = MusicRepository.instance.likedTracks.value.length;
    final playlistCount = MusicRepository.instance.playlists.value.length;
    final historyCount = MusicRepository.instance.listeningHistory.value.length;

    final tabs = [
      ('Feed', Icons.explore_rounded, 0),
      ('All Songs ($trackCount)', Icons.music_note_rounded, 1),
      ('Liked ($likedCount)', Icons.favorite_rounded, 2),
      ('History ($historyCount)', Icons.history_rounded, 9),
      ('Playlists ($playlistCount)', Icons.queue_music_rounded, 3),
      ('Artists ($artistCount)', Icons.person_rounded, 4),
      ('Genres ($genreCount)', Icons.category_rounded, 5),
      ('Mixes ($mixCount)', Icons.auto_awesome_rounded, 6),
      ('Offline ($offlineCount)', Icons.download_done_rounded, 7),
      if (!kIsWeb && Platform.isAndroid)
        ('Phone (${_phoneSongs.length})', Icons.phone_android_rounded, 8),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: const Icon(Icons.arrow_back_ios_new_rounded, size: 13, color: Colors.white),
              label: const Text('Library'),
              onPressed: () {
                setState(() {
                  _libraryTab = -1;
                  _selectedArtist = null;
                  _selectedGenre = null;
                });
              },
              backgroundColor: Colors.white.withValues(alpha: 0.12),
              labelStyle: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
            ),
          ),
          ...tabs.map((t) {
            final isSelected = _libraryTab == t.$3;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                avatar: Icon(
                  t.$2,
                  size: 15,
                  color: isSelected
                      ? Colors.black
                      : (t.$3 == 2 ? skin.red : Colors.white70),
                ),
                label: Text(t.$1),
                selected: isSelected,
                onSelected: (_) {
                  setState(() {
                    _libraryTab = t.$3;
                    _selectedArtist = null;
                    _selectedGenre = null;
                  });
                  if (t.$3 == 6) {
                    final currentTracks = MusicRepository.instance.tracks.value;
                    final mixes = _generateSmartMixes(currentTracks, skin);
                    for (final mix in mixes.values.take(2)) {
                      for (final track in mix.list.where((x) => x.duration > 0 && x.duration <= 600).take(1)) {
                        PlaybackController.instance.precacheTrack(track.id);
                      }
                    }
                  }
                },
                selectedColor: skin.accent,
                backgroundColor: Colors.white.withValues(alpha: 0.08),
                labelStyle: TextStyle(
                  color: isSelected ? Colors.black : Colors.white.withValues(alpha: 0.92),
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 13,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
                side: BorderSide.none,
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildLibraryHubSliver({
    required int trackCount,
    required int artistCount,
    required int genreCount,
    required int mixCount,
    required AppSkin skin,
  }) {
    final offlineCount = MusicRepository.instance.offlineTracks.value.length;
    final likedCount = MusicRepository.instance.likedTracks.value.length;
    final playlistCount = MusicRepository.instance.playlists.value.length;
    final historyCount = MusicRepository.instance.listeningHistory.value.length;
    final queueCount = _pc.queue.length;

    final entries = <({
      String title,
      String? subtitle,
      IconData icon,
      Color color,
      int tab,
      int? count,
    })>[
      (title: 'All Songs', subtitle: 'Server vault library', icon: Icons.music_note_rounded, color: const Color(0xFF7B8CFF), tab: 1, count: trackCount),
      if (!kIsWeb && Platform.isAndroid)
        (title: 'Folders & Phone', subtitle: 'On-device audio files', icon: Icons.folder_rounded, color: const Color(0xFF56A3FF), tab: 8, count: _phoneSongs.length),
      (title: 'Offline Vault', subtitle: 'Downloaded to this device', icon: Icons.download_done_rounded, color: const Color(0xFF45D0C1), tab: 7, count: offlineCount),
      (title: 'Artists', subtitle: 'Library & YouTube Music', icon: Icons.mic_rounded, color: const Color(0xFFA07BFF), tab: 4, count: artistCount),
      (title: 'Genres', subtitle: null, icon: Icons.category_rounded, color: const Color(0xFF8C6EFF), tab: 5, count: genreCount),
      (title: 'Playlists', subtitle: 'Synced with YouTube Music', icon: Icons.queue_music_rounded, color: const Color(0xFFE07A5F), tab: 3, count: playlistCount),
      (title: 'Liked Songs', subtitle: 'Synced with YouTube Music', icon: Icons.favorite_rounded, color: const Color(0xFFFF6B81), tab: 2, count: likedCount),
      (title: 'History', subtitle: 'YouTube Music & recent plays', icon: Icons.history_rounded, color: const Color(0xFF6EA8FE), tab: 9, count: historyCount),
      (title: 'Smart Mixes', subtitle: 'Daily Mix & radio seeds', icon: Icons.auto_awesome_rounded, color: const Color(0xFF5CC8A1), tab: 6, count: mixCount),
      (title: 'Discover Feed', subtitle: 'Your playlists, likes & moods', icon: Icons.explore_rounded, color: const Color(0xFFE9A84C), tab: 0, count: null),
      (title: 'Queue', subtitle: queueCount == 0 ? 'empty' : null, icon: Icons.playlist_play_rounded, color: const Color(0xFFC2D14F), tab: -2, count: queueCount > 0 ? queueCount : null),
    ];

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
      sliver: SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (context, idx) {
          final e = entries[idx];
          return ListTile(
            dense: true,
            visualDensity: const VisualDensity(vertical: -2),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
            leading: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: e.color.withValues(alpha: 0.18),
              ),
              child: Icon(e.icon, color: e.color, size: 18),
            ),
            title: Text(
              e.title,
              style: TextStyle(
                color: skin.fg,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
              ),
            ),
            subtitle: e.subtitle != null
                ? Text(
                    e.subtitle!,
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 11.5,
                    ),
                  )
                : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (e.count != null)
                  Text(
                    '${e.count}',
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded,
                    color: skin.textMuted.withValues(alpha: 0.55), size: 18),
              ],
            ),
            onTap: () {
              if (e.tab == -2) {
                _openQueueSheet();
                return;
              }
              setState(() {
                _libraryTab = e.tab;
                _selectedArtist = null;
                _selectedGenre = null;
              });
            },
          );
        },
      ),
    );
  }

  Widget _buildLibrary(AppSkin skin) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        MusicRepository.instance.tracks,
        MusicRepository.instance.likedTracks,
        MusicRepository.instance.playlists,
        MusicRepository.instance.listeningHistory,
        MusicRepository.instance.ytmArtists,
      ]),
      builder: (context, _) {
        final tracks = MusicRepository.instance.tracks.value;
        final subscribedArtists = MusicRepository.instance.ytmArtists.value;
        final downloaded = tracks
            .where((t) => t.album.isNotEmpty || t.duration > 0)
            .toList();
        final list = downloaded.isNotEmpty ? downloaded : tracks;

        final artistGroups = _groupTracksByArtist(list);
        final localArtistNames = artistGroups.keys.map((n) => n.toLowerCase()).toSet();
        final totalArtistCount = artistGroups.length +
            subscribedArtists
                .where((a) => a.name.trim().isNotEmpty && !localArtistNames.contains(a.name.trim().toLowerCase()))
                .length;
        final genreGroups = _groupTracksByGenre(list);
        final smartMixes = _generateSmartMixes(list, skin);

        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 8, 2),
                    child: Row(
                      children: [
                        Text(
                          _libraryTab == -1 ? 'Library' : 'Music',
                          style: TextStyle(
                            color: skin.fg,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.insights_rounded,
                              color: skin.textMuted, size: 20),
                          tooltip: 'Listening Analytics',
                          onPressed: () => MusicStatsSheet.show(context),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.download_rounded,
                              color: skin.textMuted, size: 20),
                          tooltip: 'Download Manager',
                          onPressed: () => DownloadQueueSheet.show(context),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.refresh_rounded,
                              color: skin.textMuted, size: 19),
                          tooltip: 'Refresh Library',
                          onPressed: () =>
                              MusicRepository.instance.refresh(),
                        ),
                      ],
                    ),
                  ),
                  if (_libraryTab != -1) ...[
                    _buildLibraryTabs(list.length, totalArtistCount,
                        genreGroups.length, smartMixes.length, skin),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
            if (_libraryTab == -1)
              _buildLibraryHubSliver(
                trackCount: list.length,
                artistCount: totalArtistCount,
                genreCount: genreGroups.length,
                mixCount: smartMixes.length,
                skin: skin,
              )
            else if (_libraryTab == 0)
              FeedHomeSliver(
                tracks: [
                  ...downloaded,
                  ...MusicRepository.instance.offlineTracks.value.map(
                    (o) => MusicTrack(
                      id: o.id,
                      title: o.title,
                      artist: o.artist ?? '',
                      album: o.album ?? '',
                      thumbnail: o.thumbnail ?? '',
                      filePath: o.filePath,
                      duration: o.duration,
                    ),
                  ),
                  ..._phoneSongs.take(30).map(
                    (s) => MusicTrack(
                      id: 'phone_${s.id}',
                      title: s.title,
                      artist: s.artist ?? 'Unknown Artist',
                      album: s.album ?? '',
                      thumbnail: 'phone_${s.id}',
                      filePath: s.uri ?? s.data,
                      duration: (s.duration ?? 0) / 1000.0,
                    ),
                  ),
                ],
                recommendedTracks: _recommendedTracks,
                dailyMixTracks: _dailyMixTracks,
                likedTracks: MusicRepository.instance.likedTracks.value,
                canPlay: _canPlay,
                onPlayTrack: (t) {
                  if (!_canPlay) {
                    _webPlaybackNotice(t);
                    return;
                  }
                  final item = PlaybackItem(
                    id: t.id,
                    url: t.filePath.isNotEmpty && (t.id.startsWith('phone_') || MusicRepository.instance.isOffline(t.id))
                        ? t.filePath
                        : _streamUrlFor(t.id),
                    filePath: t.filePath,
                    title: t.title,
                    artist: t.artist,
                    artistId: t.artistId,
                    thumbnail: t.thumbnail,
                    album: t.album,
                    albumId: t.albumId,
                  );
                  _pc.playTrackAndStartRadio(item);
                  _openNowPlaying(t);
                },
                onPlayTrackList: (list, index) {
                  _playTrackList(list, index);
                  if (_canPlay && index >= 0 && index < list.length) {
                    _openNowPlaying(list[index]);
                  }
                },
                onDownloadTrack: (t) => _download(t),
                onAddToPlaylist: _addToPlaylist,
                onOpenPlaylist: _openPlaylistDetail,
              )
            else if (_libraryTab == 1) ...[
              SliverToBoxAdapter(
                child: AllTracksFilterBar(
                  controller: _localFilterCtrl,
                  sortOption: _trackSortOption,
                  onQueryChanged: (q) => setState(() => _localTrackFilter = q),
                  onSortOptionChanged: (opt) =>
                      setState(() => _trackSortOption = opt),
                  totalCount: list.length,
                  filteredCount: filterAndSortTracks(list,
                          query: _localTrackFilter,
                          sortOption: _trackSortOption)
                      .length,
                  onClearQuery: () {
                    _localFilterCtrl.clear();
                    setState(() => _localTrackFilter = '');
                  },
                ),
              ),
              AllTracksSliver(
                tracks: filterAndSortTracks(list,
                    query: _localTrackFilter, sortOption: _trackSortOption),
                offlineDownloading: _offlineDownloading,
                canPlay: _canPlay,
                onDownloadOffline: _downloadOffline,
                onDeleteTrack: _confirmDeleteTrack,
                onPlay: _playTrackList,
                onWebNotice: _webPlaybackNotice,
                onAddToPlaylist: _addToPlaylist,
                emptyMessage: _localTrackFilter.trim().isNotEmpty
                    ? 'No tracks match "$_localTrackFilter".\nTry clearing or adjusting your search.'
                    : null,
              ),
            ]
            else if (_libraryTab == 2)
              LikedSongsSliver(
                canPlay: _canPlay,
                offlineDownloading: _offlineDownloading,
                onDownloadOffline: _downloadOffline,
                onDeleteTrack: _confirmDeleteTrack,
                onPlayTrackList: _playTrackList,
                onWebNotice: _webPlaybackNotice,
                onAddToPlaylist: _addToPlaylist,
              )
            else if (_libraryTab == 3)
              PlaylistsTabSliver(
                canPlay: _canPlay,
                playbackController: _pc,
                onWebNotice: _webPlaybackNotice,
                streamUrlFor: _streamUrlFor,
              )
            else if (_libraryTab == 4)
              ArtistsSliver(
                artistGroups: artistGroups,
                subscribedArtists: subscribedArtists,
                selectedArtist: _selectedArtist,
                canPlay: _canPlay,
                offlineDownloading: _offlineDownloading,
                onSelectArtist: (artist) =>
                    setState(() => _selectedArtist = artist),
                onClearArtist: () =>
                    setState(() => _selectedArtist = null),
                onPlayTrackList: _playTrackList,
                onDownloadOffline: _downloadOffline,
                onDeleteTrack: _confirmDeleteTrack,
                onWebNotice: _webPlaybackNotice,
              )
            else if (_libraryTab == 5)
              GenresSliver(
                genreGroups: genreGroups,
                selectedGenre: _selectedGenre,
                canPlay: _canPlay,
                offlineDownloading: _offlineDownloading,
                onSelectGenre: (genre) =>
                    setState(() => _selectedGenre = genre),
                onClearGenre: () =>
                    setState(() => _selectedGenre = null),
                onPlayTrackList: _playTrackList,
                onDownloadOffline: _downloadOffline,
                onDeleteTrack: _confirmDeleteTrack,
                onWebNotice: _webPlaybackNotice,
              )
            else if (_libraryTab == 6)
              SmartMixesSliver(
                smartMixes: smartMixes,
                canPlay: _canPlay,
                onPlayTrackList: _playTrackList,
              )
            else if (_libraryTab == 7)
              OfflineTracksSliver(
                currentTrackId: _currentTrackId,
                canPlay: _canPlay,
                playbackController: _pc,
                onDeleteOffline: _confirmDeleteOffline,
                onWebNotice: _webPlaybackNotice,
                streamUrlFor: _streamUrlFor,
              )
            else if (_libraryTab == 8)
              PhoneSongsSliver(
                phoneSongs: _phoneSongs,
                playbackController: _pc,
              )
            else if (_libraryTab == 9)
              HistorySliver(
                canPlay: _canPlay,
                offlineDownloading: _offlineDownloading,
                onDownloadOffline: _downloadOffline,
                onDeleteTrack: _confirmDeleteTrack,
                onPlayTrackList: _playTrackList,
                onWebNotice: _webPlaybackNotice,
                onAddToPlaylist: _addToPlaylist,
              ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: (_hasActivePlayback ? 156 : 72) +
                    MediaQuery.paddingOf(context).bottom,
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppSkinManager.currentSkinNotifier,
      builder: (context, _) {
        final skin = AppSkinManager.currentSkin;
        return Scaffold(
          backgroundColor: skin.bg0,
          body: Stack(
            children: [
              // Isolated ambient artwork backdrop (zero full-screen blur shader).
              Positioned.fill(
                child: ListenableBuilder(
                  listenable: _pc,
                  builder: (context, _) {
                    final activeThumb = _pc.currentItem?.thumbnail.isNotEmpty == true
                        ? _pc.currentItem!.thumbnail
                        : _currentThumbnail;
                    final activeId = _pc.currentItem?.id.isNotEmpty == true
                        ? _pc.currentItem!.id
                        : _currentTrackId;
                    return MusicAmbientBackdrop(
                      thumbnailUrl: activeThumb,
                      trackId: activeId,
                      filePath: _pc.currentItem?.filePath,
                    );
                  },
                ),
              ),
              // Main Swipeable Views: 0 = Library, 1 = Equalizer & Tone/Reverb, 2 = 1:1 Poweramp Search
              RepaintBoundary(
                child: ExcludeFocus(
                  excluding: _detailStack.isNotEmpty,
                  child: PageView(
                  controller: _pageController,
                  onPageChanged: (idx) {
                    if (_bottomNavIndex != idx) {
                      setState(() => _bottomNavIndex = idx);
                    }
                  },
                  children: [
                  // Page 0: Library / Vault
                  _buildLibrary(skin),

                  // Page 1: Equalizer & Tone/Reverb (Embedded 1:1 Poweramp Mode)
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: _hasActivePlayback ? 140 : 70,
                      ),
                      child: const PowerampEqualizerModal(
                        isEmbedded: true,
                        initialMode: 0,
                      ),
                    ),
                  ),

                  // Page 2: 1:1 Poweramp Search & Categories (Screenshots 2 & 3)
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: _hasActivePlayback ? 140 : 70,
                      ),
                      child: PowerampSearchView(
                        controller: _searchCtrl,
                        remoteResults: _results,
                        richArtists: _richArtists,
                        richAlbums: _richAlbums,
                        richTopHit: _richTopHit,
                        isSearching: _isSearching,
                        searchError: _searchError,
                        onQueryChanged: _onSearchChanged,
                        onRetrySearch: () => _search(_searchCtrl.text.trim()),
                        onClear: () {
                          _searchCtrl.clear();
                          _onSearchChanged('');
                        },
                        onPlayTrack: (t) {
                          if (!_canPlay) {
                            _webPlaybackNotice(t);
                            return;
                          }
                          final item = PlaybackItem(
                            id: t.id,
                            url: _streamUrlFor(t.id),
                            title: t.title,
                            artist: t.artist,
                            artistId: t.artistId,
                            thumbnail: t.thumbnail,
                            album: t.album,
                            albumId: t.albumId,
                          );
                          _pc.playTrackAndStartRadio(item);
                          _openNowPlaying(t);
                        },
                        onPlayTrackList: (list, index) {
                          if (_searchCtrl.text.trim().isNotEmpty && _results.isNotEmpty) {
                            final target = (index >= 0 && index < list.length) ? list[index] : list.first;
                            if (!_canPlay) {
                              _webPlaybackNotice(target);
                              return;
                            }
                            final item = PlaybackItem(
                              id: target.id,
                              url: _streamUrlFor(target.id),
                              title: target.title,
                              artist: target.artist,
                              artistId: target.artistId,
                              thumbnail: target.thumbnail,
                              album: target.album,
                              albumId: target.albumId,
                            );
                            _pc.playTrackAndStartRadio(item);
                            _openNowPlaying(target);
                            return;
                          }
                          _playTrackList(list, index);
                          if (_canPlay && index >= 0 && index < list.length) {
                            _openNowPlaying(list[index]);
                          }
                        },
                        recommendedTracks: _recommendedTracks,
                        dailyMixTracks: _dailyMixTracks,
                        onDownloadTrack: _download,
                        onAddToPlaylist: _addToPlaylist,
                        onOpenPlaylist: _openPlaylistDetail,
                      ),
                    ),
                  ),
                ],
                ),
                ),
              ),

              // Persistent Artist / Album Detail Pages (keeps Mini Player & Bottom Nav alive!)
              if (_detailStack.isNotEmpty)
                Positioned.fill(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 260),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, anim) {
                      return FadeTransition(
                        opacity: anim,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.08, 0),
                            end: Offset.zero,
                          ).animate(anim),
                          child: child,
                        ),
                      );
                    },
                    child: _buildDetailRoute(_detailStack.last),
                  ),
                ),

              // Persistent Bottom Dock: Poweramp Mini Player + 4-Destination Bottom Nav Bar
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_hasActivePlayback)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
                        child: GestureDetector(
                          onVerticalDragEnd: (details) {
                            if (details.primaryVelocity != null && details.primaryVelocity! < -200) {
                              _openNowPlaying();
                            }
                          },
                          child: MusicMiniPlayer(
                            playbackController: _pc,
                            currentTrackId: _pc.currentItem?.id.isNotEmpty == true
                                ? _pc.currentItem!.id
                                : _currentTrackId,
                            currentTitle: _pc.currentItem?.title.isNotEmpty == true
                                ? _pc.currentItem!.title
                                : _currentTitle,
                            currentArtist: _pc.currentItem?.artist.isNotEmpty == true
                                ? _pc.currentItem!.artist
                                : _currentArtist,
                            currentThumbnail: _pc.currentItem?.thumbnail.isNotEmpty == true
                                ? _pc.currentItem!.thumbnail
                                : _currentThumbnail,
                            onTap: _openNowPlaying,
                            onOpenLyrics: _openLyrics,
                          ),
                        ),
                      ),
                    PowerampBottomNavBar(
                      currentIndex: _bottomNavIndex,
                      onTap: _onBottomNavTap,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDetailRoute(_MusicDetailRoute route) {
    if (route.isArtist) {
      return ArtistDetailPage(
        key: ValueKey('artist_${route.artistId}_${route.artistName}_${_detailStack.length}'),
        artistId: route.artistId,
        artistName: route.artistName,
        thumbnailHint: route.thumbnailHint,
        onPlayTrackList: (tracks, idx) {
          _playTrackList(tracks, idx);
          if (_canPlay && idx >= 0 && idx < tracks.length) {
            _openNowPlaying(tracks[idx]);
          }
        },
        onStartRadio: (seed) {
          if (!_canPlay) {
            _webPlaybackNotice(seed);
            return;
          }
          _pc.playTrackAndStartRadio(PlaybackItem(
            id: seed.id,
            url: _streamUrlFor(seed.id),
            title: seed.title,
            artist: seed.artist,
            artistId: seed.artistId,
            thumbnail: seed.thumbnail,
            album: seed.album,
            albumId: seed.albumId,
          ));
          _openNowPlaying(seed);
        },
        onBack: () {
          if (_detailStack.isNotEmpty) {
            setState(() => _detailStack.removeLast());
          }
        },
        onOpenAlbum: (album) {
          MusicNavigation.dismissKeyboard();
          setState(() {
            _detailStack.add(_MusicDetailRoute.album(
              albumId: album.id,
              albumTitle: album.title,
              artistName: album.artist,
              artistId: album.artistId,
              thumbnailHint: album.thumbnail,
            ));
          });
        },
        onOpenArtist: (artist) {
          MusicNavigation.dismissKeyboard();
          setState(() {
            _detailStack.add(_MusicDetailRoute.artist(
              artistId: artist.id,
              artistName: artist.name,
              thumbnailHint: artist.thumbnail,
            ));
          });
        },
      );
    }

    return AlbumDetailPage(
      key: ValueKey('album_${route.albumId}_${route.albumTitle}_${_detailStack.length}'),
      albumId: route.albumId ?? '',
      albumTitle: route.albumTitle ?? '',
      artistName: route.artistName,
      artistId: route.artistId,
      thumbnailHint: route.thumbnailHint,
      onPlayTrackList: (tracks, idx) {
        _playTrackList(tracks, idx);
        if (_canPlay && idx >= 0 && idx < tracks.length) {
          _openNowPlaying(tracks[idx]);
        }
      },
      onBack: () {
        if (_detailStack.isNotEmpty) {
          setState(() => _detailStack.removeLast());
        }
      },
      onOpenArtist: (artistId, artistName) {
        MusicNavigation.dismissKeyboard();
        setState(() {
          _detailStack.add(_MusicDetailRoute.artist(
            artistId: artistId,
            artistName: artistName,
          ));
        });
      },
    );
  }
}

class _MusicDetailRoute {
  final bool isArtist;
  final String? artistId;
  final String artistName;
  final String? albumId;
  final String? albumTitle;
  final String? thumbnailHint;

  const _MusicDetailRoute._({
    required this.isArtist,
    this.artistId,
    this.artistName = '',
    this.albumId,
    this.albumTitle,
    this.thumbnailHint,
  });

  factory _MusicDetailRoute.artist({
    String? artistId,
    required String artistName,
    String? thumbnailHint,
  }) =>
      _MusicDetailRoute._(
        isArtist: true,
        artistId: artistId,
        artistName: artistName,
        thumbnailHint: thumbnailHint,
      );

  factory _MusicDetailRoute.album({
    required String albumId,
    required String albumTitle,
    String? artistName,
    String? artistId,
    String? thumbnailHint,
  }) =>
      _MusicDetailRoute._(
        isArtist: false,
        albumId: albumId,
        albumTitle: albumTitle,
        artistName: artistName ?? '',
        artistId: artistId,
        thumbnailHint: thumbnailHint,
      );
}