import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:on_audio_query/on_audio_query.dart';
import '../../../../api_client.dart';
import '../../../../core/audio_dsp_service.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../core/music_playback/local_library_organizer.dart';
import '../../../../core/music_playback/playback_controller.dart';
import '../../../../core/music_playback/playback_models.dart';
import '../../../../core/telemetry/telemetry_reporter.dart';
import '../../../../database/database.dart' hide MusicTrack, Playlist;
import '../../../../theme/app_skin_manager.dart';
import '../../common/google_account_sheet.dart';
import 'components/download_quality_dialog.dart';
import 'components/music_ambient_backdrop.dart';
import 'components/music_cover_art.dart';
import 'components/music_mini_player.dart';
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
    final cacheKey = '${t.id}:${t.title}:${t.artist}:${t.album}:${t.filePath}';
    final cached = _trackGenreCache[cacheKey];
    if (cached != null) return cached;

    final genre = LocalLibraryOrganizer.classifyGenre(
      title: t.title,
      artist: t.artist,
      album: t.album,
      filePath: t.filePath,
      defaultToPop: true,
    );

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
  final ValueNotifier<List<_MusicDetailRoute>> _detailStackNotifier =
      ValueNotifier<List<_MusicDetailRoute>>(const []);
  List<SongModel> _phoneSongs = [];
  bool _isSearching = false;
  bool _showSearchOverlay = false;
  YoutubeAccountStatus _account = const YoutubeAccountStatus();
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

  int _libraryTab = -1; // -1 = All Library, 1..9 = filtered category
  int _bottomNavIndex = 0; // 0 = Home, 1 = Explore, 2 = Library, 3 = EQ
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

  void _pushDetailRoute(_MusicDetailRoute route) {
    _detailStackNotifier.value = [..._detailStackNotifier.value, route];
  }

  void _popDetailRoute() {
    final cur = _detailStackNotifier.value;
    if (cur.isEmpty) return;
    _detailStackNotifier.value = cur.sublist(0, cur.length - 1);
  }

  void _clearDetailStack() {
    if (_detailStackNotifier.value.isNotEmpty) {
      _detailStackNotifier.value = const [];
    }
  }

  @override
  void initState() {
    super.initState();
    MusicDashboardWidget.activeInstance = this;
    MusicNavigation.onOpenArtist = ({artistId, required artistName, thumbnailHint}) {
      if (!mounted) return;
      MusicNavigation.dismissKeyboard();
      _pushDetailRoute(_MusicDetailRoute.artist(
        artistId: artistId,
        artistName: artistName,
        thumbnailHint: thumbnailHint,
      ));
    };
    MusicNavigation.onOpenAlbum = ({required albumId, required albumTitle, artistName, artistId, thumbnailHint}) {
      if (!mounted) return;
      MusicNavigation.dismissKeyboard();
      _pushDetailRoute(_MusicDetailRoute.album(
        albumId: albumId,
        albumTitle: albumTitle,
        artistName: artistName,
        artistId: artistId,
        thumbnailHint: thumbnailHint,
      ));
    };
    _pageController = PageController(initialPage: 0);
    unawaited(AudioDspService.instance.init());
    unawaited(_pc.ensureInitialized());
    unawaited(_loadAccountStatus());
    _loadPhoneSongs();
    MusicRepository.instance.refresh();
    MusicRepository.instance.loadOffline();
    MusicRepository.instance.tracks.addListener(_tracksChanged);
    MusicRepository.instance.downloadQueue.addListener(_downloadQueueChanged);
    _pc.addListener(_playbackChanged);
    _playbackChanged();
    _triggerSmartMixesPrecache(MusicRepository.instance.tracks.value);
  }

  Future<void> _loadAccountStatus() async {
    final st = await YoutubeRepository.instance.accountStatus();
    if (mounted) setState(() => _account = st);
  }

  Future<void> _openGoogleAccount() async {
    final prev = _account;
    await GoogleAccountSheet.show(context);
    if (!mounted) return;
    await _loadAccountStatus();
    if (!mounted) return;
    final changed = prev.connected != _account.connected ||
        prev.authValid != _account.authValid ||
        prev.accountLabel != _account.accountLabel;
    if (changed) {
      await MusicRepository.instance.refresh();
    }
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
          content: Row(
            children: [
              Expanded(
                child: Text(
                  err,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.skin.fg, fontSize: 13),
                ),
              ),
              if (_pc.queue.length > 1)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: context.skin.textMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    messenger.hideCurrentSnackBar();
                    _pc.next();
                  },
                  child: const Text('Skip'),
                ),
            ],
          ),
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: 'Retry',
            textColor: context.skin.accent,
            onPressed: () {
              _pc.retryCurrentTrack();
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
    final trackChanged = item.id != _currentTrackId;
    final metaChanged = item.thumbnail != _currentThumbnail ||
        item.title != _currentTitle ||
        item.artist != _currentArtist ||
        item.album != _currentAlbum ||
        item.url != _currentStreamUrl;
    if (!trackChanged && !metaChanged) return;
    setState(() {
      _currentTrackId = item.id;
      _currentStreamUrl = item.url;
      _currentTitle = item.title;
      _currentArtist = item.artist;
      _currentAlbum = item.album;
      _currentThumbnail = item.thumbnail;
    });
    if (trackChanged) {
      TelemetryReporter.instance
          .track('music', 'track_streamed', {'track_id': item.id});
    }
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
    _detailStackNotifier.dispose();
    super.dispose();
  }

  void _onBottomNavTap(int index) {
    _clearDetailStack();
    setState(() {
      _showSearchOverlay = false;
      _bottomNavIndex = index;
    });
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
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
      builder: (_) => ListenableBuilder(
        listenable: _pc,
        builder: (_, __) => PowerampQueueSheet(
          queue: _pc.queue,
          currentIndex: _pc.currentIndex,
          onPlayIndex: _pc.playIndex,
          onRemove: _pc.removeAt,
          onClear: _pc.clearQueue,
          onReorder: _pc.reorderQueue,
        ),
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

  Widget _buildYtmTopBar(
    AppSkin skin, {
    required bool isHome,
    String title = 'Music',
  }) {
    final accountActive = _account.connected && _account.authValid;
    final accountExpired = _account.connected && !_account.authValid;

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: Row(
        children: [
          // Top-left Profile button with live connection status dot
          Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                tooltip: accountActive
                    ? 'Profile · ${_account.accountLabel}'
                    : 'Connect Account',
                icon: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accountActive
                        ? skin.accent.withValues(alpha: 0.22)
                        : skin.bg1,
                    border: Border.all(
                      color: accountActive
                          ? skin.accent.withValues(alpha: 0.65)
                          : (accountExpired
                              ? skin.orange.withValues(alpha: 0.65)
                              : skin.bg2),
                      width: 1.2,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    accountActive
                        ? Icons.person_rounded
                        : Icons.person_outline_rounded,
                    color: accountActive
                        ? skin.accent
                        : (accountExpired ? skin.orange : skin.fg),
                    size: 19,
                  ),
                ),
                onPressed: _openGoogleAccount,
              ),
              if (accountActive || accountExpired)
                Positioned(
                  right: 7,
                  bottom: 7,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: accountActive ? skin.green : skin.orange,
                      shape: BoxShape.circle,
                      border: Border.all(color: skin.bg0, width: 1.6),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 2),
          Text(
            isHome ? 'Music' : title,
            style: TextStyle(
              color: skin.fg,
              fontSize: isHome ? 21 : 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Search',
            icon: Icon(
              Icons.search_rounded,
              color: skin.fg,
              size: 24,
            ),
            onPressed: () {
              setState(() {
                _showSearchOverlay = true;
              });
            },
          ),
          IconButton(
            tooltip: 'More',
            icon: Icon(
              Icons.more_vert_rounded,
              color: skin.fg,
              size: 22,
            ),
            onPressed: () => PowerampMenuSheet.show(context),
          ),
        ],
      ),
    );
  }

  List<MusicTrack> _homeTracksSource(List<MusicTrack> downloaded) {
    return [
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
    ];
  }

  Widget _buildHomePage(AppSkin skin) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        MusicRepository.instance.tracks,
        MusicRepository.instance.likedTracks,
        MusicRepository.instance.playlists,
        MusicRepository.instance.listeningHistory,
        MusicRepository.instance.ytmArtists,
        MusicRepository.instance.ytmHomeShelves,
        MusicRepository.instance.offlineTracks,
      ]),
      builder: (context, _) {
        final tracks = MusicRepository.instance.tracks.value;
        final downloaded = tracks
            .where((t) => t.album.isNotEmpty || t.duration > 0)
            .toList();
        return RefreshIndicator(
          color: skin.accent,
          backgroundColor: skin.bg1,
          onRefresh: () async {
            await MusicRepository.instance.refresh();
            await _loadAccountStatus();
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverToBoxAdapter(
                child: SafeArea(
                  top: false,
                  bottom: false,
                  child: _buildYtmTopBar(skin, isHome: true),
                ),
              ),
              FeedHomeSliver(
                tracks: _homeTracksSource(downloaded),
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
                    url: t.filePath.isNotEmpty &&
                            (t.id.startsWith('phone_') ||
                                MusicRepository.instance.isOffline(t.id))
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
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: (_hasActivePlayback ? 136 : 74) +
                      MediaQuery.paddingOf(context).bottom,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildExplorePage(AppSkin skin) {
    final isDark = skin.isDark;
    return ListenableBuilder(
      listenable: Listenable.merge([
        MusicRepository.instance.tracks,
        MusicRepository.instance.listeningHistory,
        MusicRepository.instance.offlineTracks,
      ]),
      builder: (context, _) {
        final tracks = MusicRepository.instance.tracks.value;
        final downloaded = tracks
            .where((t) => t.album.isNotEmpty || t.duration > 0)
            .toList();
        final list = downloaded.isNotEmpty ? downloaded : tracks;
        final genreGroups = _groupTracksByGenre(list);
        final smartMixes = _generateSmartMixes(list, skin);

        final quickTiles = <({String label, IconData icon, int targetTab})>[
          (label: 'History', icon: Icons.history_rounded, targetTab: 9),
          (label: 'Mixes', icon: Icons.auto_awesome_rounded, targetTab: 6),
          (label: 'Offline', icon: Icons.download_done_rounded, targetTab: 7),
        ];

        final genreColors = <Color>[
          const Color(0xFF4285F4),
          const Color(0xFFEA4335),
          const Color(0xFFFBBC04),
          const Color(0xFF34A853),
          const Color(0xFFA142F4),
          const Color(0xFFFF6D00),
          const Color(0xFF24C1E0),
        ];
        final genres = genreGroups.keys.toList();

        return CustomScrollView(
          physics: const BouncingScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: SafeArea(
                top: false,
                bottom: false,
                child: _buildYtmTopBar(skin, isHome: false, title: 'Explore'),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                child: Row(
                  children: List.generate(quickTiles.length, (i) {
                    final q = quickTiles[i];
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(left: i > 0 ? 10 : 0),
                        child: Material(
                          color: skin.bg1,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              setState(() {
                                _libraryTab = q.targetTab;
                                _selectedArtist = null;
                                _selectedGenre = null;
                              });
                              _onBottomNavTap(2);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 14,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(q.icon, color: skin.fg, size: 22),
                                  const SizedBox(height: 8),
                                  Text(
                                    q.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: skin.fg,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
            ),
            if (genres.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    'Moods & genres',
                    style: TextStyle(
                      color: skin.fg,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 2.8,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, idx) {
                      final g = genres[idx];
                      final count = genreGroups[g]?.length ?? 0;
                      final stripe = genreColors[idx % genreColors.length];
                      final cleanName = g.replaceFirst(RegExp(r'^[^\w\u0370-\u03FF]+\s*'), '');
                      return Material(
                        color: isDark
                            ? const Color(0xFF1F1F1F)
                            : skin.bg1,
                        borderRadius: BorderRadius.circular(8),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              _libraryTab = 5;
                              _selectedGenre = g;
                              _selectedArtist = null;
                            });
                            _onBottomNavTap(2);
                          },
                          child: Row(
                            children: [
                              Container(width: 5, color: stripe),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        cleanName.isNotEmpty ? cleanName : g,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: skin.fg,
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        '$count tracks',
                                        style: TextStyle(
                                          color: skin.textMuted,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                    childCount: genres.length,
                  ),
                ),
              ),
            ],
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  'Mixes for you',
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
            ),
            SmartMixesSliver(
              smartMixes: smartMixes,
              canPlay: _canPlay,
              onPlayTrackList: _playTrackList,
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: (_hasActivePlayback ? 136 : 74) +
                    MediaQuery.paddingOf(context).bottom,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLibraryTabs(
    int trackCount,
    int artistCount,
    int genreCount,
    int mixCount,
    AppSkin skin,
  ) {
    final chips = <(String label, int tab)>[
      ('Playlists', 3),
      ('Songs', 1),
      ('Likes', 2),
      ('History', 9),
      ('Artists', 4),
      ('Offline', 7),
      if (!kIsWeb && Platform.isAndroid) ('Phone', 8),
      ('Genres', 5),
      ('Mixes', 6),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: chips.map((c) {
          final isSelected = _libraryTab == c.$2;
          final bg = isSelected ? skin.accent : skin.bg1;
          final fg = isSelected ? skin.accentContrast : skin.fg;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                setState(() {
                  _libraryTab = isSelected ? -1 : c.$2;
                  _selectedArtist = null;
                  _selectedGenre = null;
                });
                if (c.$2 == 6 && !isSelected) {
                  final currentTracks = MusicRepository.instance.tracks.value;
                  final mixes = _generateSmartMixes(currentTracks, skin);
                  for (final mix in mixes.values.take(2)) {
                    for (final track
                        in mix.list.where((x) => x.duration > 0 && x.duration <= 600).take(1)) {
                      PlaybackController.instance.precacheTrack(track.id);
                    }
                  }
                }
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isSelected ? Colors.transparent : skin.bg2,
                    width: 0.8,
                  ),
                ),
                child: Text(
                  c.$1,
                  style: TextStyle(
                    color: fg,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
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
    final playlists = MusicRepository.instance.playlists.value;
    final historyCount = MusicRepository.instance.listeningHistory.value.length;
    final isDark = skin.isDark;
    final tileBg = isDark ? const Color(0xFF1E1E1E) : skin.bg2;

    Widget leadingSquare(Widget child, {Gradient? gradient, Color? bg}) {
      return Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          color: bg ?? tileBg,
          gradient: gradient,
        ),
        alignment: Alignment.center,
        child: child,
      );
    }

    Widget libraryRow({
      required Widget leading,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
    }) {
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: skin.textMuted.withValues(alpha: 0.45),
                size: 20,
              ),
            ],
          ),
        ),
      );
    }

    return SliverList(
      delegate: SliverChildListDelegate([
        const SizedBox(height: 6),
        libraryRow(
          leading: leadingSquare(
            const Icon(Icons.thumb_up_rounded, color: Colors.white, size: 22),
            gradient: const LinearGradient(
              colors: [Color(0xFF450AF5), Color(0xFFC4EFD9)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          title: 'Liked Music',
          subtitle: 'Auto playlist · $likedCount songs',
          onTap: () => setState(() => _libraryTab = 2),
        ),
        libraryRow(
          leading: leadingSquare(
            Icon(Icons.history_rounded, color: skin.fg, size: 24),
          ),
          title: 'History',
          subtitle: 'Recently played · $historyCount items',
          onTap: () => setState(() => _libraryTab = 9),
        ),
        libraryRow(
          leading: leadingSquare(
            Icon(Icons.download_done_rounded, color: skin.fg, size: 24),
          ),
          title: 'Downloads',
          subtitle: 'Offline on device · $offlineCount songs',
          onTap: () => setState(() => _libraryTab = 7),
        ),
        libraryRow(
          leading: leadingSquare(
            Icon(Icons.music_note_rounded, color: skin.fg, size: 24),
          ),
          title: 'Songs',
          subtitle: 'Library vault · $trackCount songs',
          onTap: () => setState(() => _libraryTab = 1),
        ),
        if (!kIsWeb && Platform.isAndroid)
          libraryRow(
            leading: leadingSquare(
              Icon(Icons.smartphone_rounded, color: skin.fg, size: 24),
            ),
            title: 'Device files',
            subtitle: 'Phone audio · ${_phoneSongs.length} songs',
            onTap: () => setState(() => _libraryTab = 8),
          ),
        if (playlists.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
            child: Text(
              'Playlists',
              style: TextStyle(
                color: skin.textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final pl in playlists)
            libraryRow(
              leading: pl.coverArtUrl.isNotEmpty
                  ? MusicCoverArt(
                      url: pl.coverArtUrl,
                      trackId: 'pl_${pl.id}',
                      size: 52,
                      borderRadius: 4,
                      showShadow: false,
                    )
                  : leadingSquare(
                      Icon(Icons.queue_music_rounded, color: skin.fg, size: 24),
                    ),
              title: pl.name,
              subtitle: 'Playlist · ${pl.trackCount} track${pl.trackCount == 1 ? '' : 's'}',
              onTap: () => _openPlaylistDetail(pl),
            ),
        ],
      ]),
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
        MusicRepository.instance.offlineTracks,
      ]),
      builder: (context, _) {
        final tracks = MusicRepository.instance.tracks.value;
        final subscribedArtists = MusicRepository.instance.ytmArtists.value;
        final downloaded = tracks
            .where((t) => t.album.isNotEmpty || t.duration > 0)
            .toList();
        final list = downloaded.isNotEmpty ? downloaded : tracks;

        final offlineRaw = MusicRepository.instance.offlineTracks.value;
        final seenIds = <String>{for (final t in list) t.id};
        final combinedForGrouping = <MusicTrack>[...list];
        final genreOverrides = <String, String>{};

        for (final o in offlineRaw) {
          if (seenIds.contains(o.id)) continue;
          seenIds.add(o.id);
          final title = LocalLibraryOrganizer.normalizeTitle(
            rawTitle: o.title,
            filePath: o.filePath,
          );
          final artist = LocalLibraryOrganizer.normalizeArtist(
            rawArtist: o.artist,
            rawTitle: o.title,
            filePath: o.filePath,
          );
          final album = LocalLibraryOrganizer.normalizeAlbum(o.album);
          final t = MusicTrack(
            id: o.id,
            title: title,
            artist: artist,
            album: album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : album,
            thumbnail: o.thumbnail ?? '',
            thumbnailUrl: o.thumbnail ?? '',
            filePath: o.filePath,
            duration: o.duration.toDouble(),
          );
          combinedForGrouping.add(t);
          genreOverrides[o.id] = LocalLibraryOrganizer.classifyGenre(
            title: title,
            artist: artist,
            album: t.album,
            filePath: o.filePath,
            defaultToPop: true,
          );
        }

        for (final s in _phoneSongs) {
          final id = 'phone_${s.id}';
          if (seenIds.contains(id)) continue;
          seenIds.add(id);
          final path = s.data.isNotEmpty ? s.data : (s.uri ?? '');
          final title = LocalLibraryOrganizer.normalizeTitle(
            rawTitle: s.title,
            filePath: path,
          );
          final artist = LocalLibraryOrganizer.normalizeArtist(
            rawArtist: s.artist,
            rawTitle: s.title,
            filePath: path,
          );
          final album = LocalLibraryOrganizer.normalizeAlbum(s.album);
          final thumb = s.data.isNotEmpty ? s.data : id;
          final t = MusicTrack(
            id: id,
            title: title,
            artist: artist,
            album: album == LocalLibraryOrganizer.unknownAlbumLabel ? '' : album,
            thumbnail: thumb,
            thumbnailUrl: thumb,
            filePath: path,
            duration: (s.duration ?? 0) / 1000.0,
          );
          combinedForGrouping.add(t);
          genreOverrides[id] = LocalLibraryOrganizer.classifyGenre(
            title: title,
            artist: artist,
            album: t.album,
            explicitGenre: s.genre,
            filePath: path,
            defaultToPop: true,
          );
        }

        final artistGroups = _groupTracksByArtist(combinedForGrouping);
        final localArtistNames = artistGroups.keys.map((n) => n.toLowerCase()).toSet();
        final totalArtistCount = artistGroups.length +
            subscribedArtists
                .where((a) =>
                    a.name.trim().isNotEmpty &&
                    !localArtistNames.contains(a.name.trim().toLowerCase()))
                .length;
        final baseGenres = _groupTracksByGenre(list);
        final genreGroups = <String, List<MusicTrack>>{
          for (final e in baseGenres.entries) e.key: List<MusicTrack>.from(e.value),
        };
        for (final t in combinedForGrouping.skip(list.length)) {
          final g = genreOverrides[t.id] ?? MusicDashboardWidget.classifyTrackGenre(t);
          genreGroups.putIfAbsent(g, () => []).add(t);
        }
        final smartMixes = _generateSmartMixes(list, skin);

        return RefreshIndicator(
          color: skin.accent,
          backgroundColor: skin.bg1,
          onRefresh: () => MusicRepository.instance.refresh(),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverToBoxAdapter(
                child: SafeArea(
                  top: false,
                  bottom: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildYtmTopBar(skin, isHome: false, title: 'Library'),
                      const SizedBox(height: 2),
                      _buildLibraryTabs(
                        list.length,
                        totalArtistCount,
                        genreGroups.length,
                        smartMixes.length,
                        skin,
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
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
              else if (_libraryTab == 1) ...[
                SliverToBoxAdapter(
                  child: AllTracksFilterBar(
                    controller: _localFilterCtrl,
                    sortOption: _trackSortOption,
                    onQueryChanged: (q) => setState(() => _localTrackFilter = q),
                    onSortOptionChanged: (opt) =>
                        setState(() => _trackSortOption = opt),
                    totalCount: list.length,
                    filteredCount: filterAndSortTracks(
                      list,
                      query: _localTrackFilter,
                      sortOption: _trackSortOption,
                    ).length,
                    onClearQuery: () {
                      _localFilterCtrl.clear();
                      setState(() => _localTrackFilter = '');
                    },
                  ),
                ),
                AllTracksSliver(
                  tracks: filterAndSortTracks(
                    list,
                    query: _localTrackFilter,
                    sortOption: _trackSortOption,
                  ),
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
              ] else if (_libraryTab == 2)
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
                  onClearArtist: () => setState(() => _selectedArtist = null),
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
                  onClearGenre: () => setState(() => _selectedGenre = null),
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
                  height: (_hasActivePlayback ? 136 : 74) +
                      MediaQuery.paddingOf(context).bottom,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSearchOverlay(AppSkin skin) {
    return ColoredBox(
      color: skin.bg0,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: (_hasActivePlayback ? 118.0 : 58.0) +
                MediaQuery.paddingOf(context).bottom,
          ),
          child: PowerampSearchView(
            controller: _searchCtrl,
            remoteResults: _results,
            richArtists: _richArtists,
            richAlbums: _richAlbums,
            richTopHit: _richTopHit,
            isSearching: _isSearching,
            searchError: _searchError,
            onBack: () {
              setState(() {
                _showSearchOverlay = false;
                _searchCtrl.clear();
                _onSearchChanged('');
              });
            },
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
                final target = (index >= 0 && index < list.length)
                    ? list[index]
                    : list.first;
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
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppSkinManager.currentSkinNotifier,
      builder: (context, _) {
        final skin = AppSkinManager.currentSkin;
        final bgCanvas = skin.bg0;
        final mainPages = PageView(
          controller: _pageController,
          onPageChanged: (idx) {
            if (_bottomNavIndex != idx) {
              setState(() => _bottomNavIndex = idx);
            }
          },
          children: [
            _buildHomePage(skin),
            _buildExplorePage(skin),
            _buildLibrary(skin),
            SafeArea(
              top: false,
              bottom: false,
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: (_hasActivePlayback ? 118.0 : 58.0) +
                      MediaQuery.paddingOf(context).bottom,
                ),
                child: Column(
                  children: [
                    _buildYtmTopBar(
                      skin,
                      isHome: false,
                      title: 'Equalizer',
                    ),
                    const Expanded(
                      child: PowerampEqualizerModal(
                        isEmbedded: true,
                        initialMode: 0,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );

        final scaffold = Scaffold(
          backgroundColor: bgCanvas,
          body: Stack(
            children: [
              // Subtle ambient tint behind YouTube Music dark canvas (zero Opacity saveLayer)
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
                      intensity: 0.45,
                    );
                  },
                ),
              ),

              // Main 4 YouTube Music pages: 0 = Home, 1 = Explore, 2 = Library, 3 = EQ
              RepaintBoundary(
                child: ValueListenableBuilder<List<_MusicDetailRoute>>(
                  valueListenable: _detailStackNotifier,
                  child: mainPages,
                  builder: (context, stack, child) => ExcludeFocus(
                    excluding: stack.isNotEmpty || _showSearchOverlay,
                    child: child!,
                  ),
                ),
              ),

              // Full-screen Search Overlay (keeps Mini Player + Bottom Nav alive)
              if (_showSearchOverlay)
                Positioned.fill(child: _buildSearchOverlay(skin)),

              // Persistent Artist / Album Detail Pages (isolated from dashboard rebuilds)
              Positioned.fill(
                child: ValueListenableBuilder<List<_MusicDetailRoute>>(
                  valueListenable: _detailStackNotifier,
                  builder: (context, stack, _) {
                    return IgnorePointer(
                      ignoring: stack.isEmpty,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, anim) {
                          return FadeTransition(
                            opacity: anim,
                            child: SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(0.06, 0),
                                end: Offset.zero,
                              ).animate(anim),
                              child: child,
                            ),
                          );
                        },
                        child: stack.isEmpty
                            ? const SizedBox.shrink(
                                key: ValueKey('detail_empty'),
                              )
                            : _buildDetailRoute(stack.last, stack.length),
                      ),
                    );
                  },
                ),
              ),

              // Edge-to-edge YouTube Music bottom dock: Mini Player + 4-tab Bottom Nav
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_hasActivePlayback)
                      GestureDetector(
                        onVerticalDragEnd: (details) {
                          if (details.primaryVelocity != null &&
                              details.primaryVelocity! < -200) {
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
                          currentThumbnail:
                              _pc.currentItem?.thumbnail.isNotEmpty == true
                                  ? _pc.currentItem!.thumbnail
                                  : _currentThumbnail,
                          onTap: _openNowPlaying,
                          onOpenLyrics: _openLyrics,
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

        return ValueListenableBuilder<List<_MusicDetailRoute>>(
          valueListenable: _detailStackNotifier,
          child: scaffold,
          builder: (context, stack, child) => PopScope(
            canPop: !_showSearchOverlay && stack.isEmpty,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              if (_detailStackNotifier.value.isNotEmpty) {
                _popDetailRoute();
              } else if (_showSearchOverlay) {
                setState(() {
                  _showSearchOverlay = false;
                  _searchCtrl.clear();
                  _onSearchChanged('');
                });
              }
            },
            child: child!,
          ),
        );
      },
    );
  }

  Widget _buildDetailRoute(_MusicDetailRoute route, int stackDepth) {
    if (route.isArtist) {
      return ArtistDetailPage(
        key: ValueKey('artist_${route.artistId}_${route.artistName}_$stackDepth'),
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
        onBack: _popDetailRoute,
        onOpenAlbum: (album) {
          MusicNavigation.dismissKeyboard();
          _pushDetailRoute(_MusicDetailRoute.album(
            albumId: album.id,
            albumTitle: album.title,
            artistName: album.artist,
            artistId: album.artistId,
            thumbnailHint: album.thumbnail,
          ));
        },
        onOpenArtist: (artist) {
          MusicNavigation.dismissKeyboard();
          _pushDetailRoute(_MusicDetailRoute.artist(
            artistId: artist.id,
            artistName: artist.name,
            thumbnailHint: artist.thumbnail,
          ));
        },
      );
    }

    return AlbumDetailPage(
      key: ValueKey('album_${route.albumId}_${route.albumTitle}_$stackDepth'),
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
      onBack: _popDetailRoute,
      onOpenArtist: (artistId, artistName) {
        MusicNavigation.dismissKeyboard();
        _pushDetailRoute(_MusicDetailRoute.artist(
          artistId: artistId,
          artistName: artistName,
        ));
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