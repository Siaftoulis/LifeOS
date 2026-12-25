import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../components/heart_button.dart';
import '../components/music_cover_art.dart';
import '../components/poweramp_motion.dart';
import '../components/poweramp_track_context_sheet.dart';
import '../music_formatters.dart';

/// YouTube Music x Poweramp Artist Detail Page.
/// Displays full YouTube Music artist metadata: hero artwork, monthly audience,
/// subscribers, total channel views, Play/Shuffle/Radio actions, quick-jump
/// section chips, Top Songs (expandable), Albums, Singles & EPs, Videos,
/// Live Performances, Playlists by Artist, Featured On, Fans Might Also Like,
/// About biography card, and matching local library tracks.
class ArtistDetailPage extends StatefulWidget {
  const ArtistDetailPage({
    super.key,
    this.artistId,
    required this.artistName,
    this.thumbnailHint,
    required this.onPlayTrackList,
    required this.onStartRadio,
    required this.onBack,
    required this.onOpenAlbum,
    required this.onOpenArtist,
  });

  final String? artistId;
  final String artistName;
  final String? thumbnailHint;
  final void Function(List<MusicTrack> tracks, int index) onPlayTrackList;
  final void Function(MusicTrack seed) onStartRadio;
  final VoidCallback onBack;
  final void Function(AlbumSummary album) onOpenAlbum;
  final void Function(ArtistSummary artist) onOpenArtist;

  @override
  State<ArtistDetailPage> createState() => _ArtistDetailPageState();
}

class _ArtistDetailPageState extends State<ArtistDetailPage> {
  ArtistDetail? _detail;
  bool _loading = true;
  bool _bioExpanded = false;
  bool _showAllSongs = false;

  final _songsKey = GlobalKey();
  final _albumsKey = GlobalKey();
  final _singlesKey = GlobalKey();
  final _videosKey = GlobalKey();
  final _liveKey = GlobalKey();
  final _playlistsKey = GlobalKey();
  final _featuredKey = GlobalKey();
  final _relatedKey = GlobalKey();
  final _aboutKey = GlobalKey();
  final _libraryKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await MusicRepository.instance.getArtistDetail(
      id: widget.artistId,
      name: widget.artistName,
    );
    if (!mounted) return;
    setState(() {
      _detail = res;
      _loading = false;
    });
  }

  void _jumpTo(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  List<MusicTrack> _libraryMatches() {
    final needle = (widget.artistName.isNotEmpty
            ? widget.artistName
            : (_detail?.name ?? ''))
        .trim()
        .toLowerCase();
    if (needle.isEmpty) return const [];
    return MusicRepository.instance.tracks.value
        .where((t) => t.artist.toLowerCase().contains(needle))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final detail = _detail;
    final heroName = (detail?.name.isNotEmpty == true)
        ? detail!.name
        : widget.artistName;
    final heroThumb = (detail?.thumbnail.isNotEmpty == true)
        ? detail!.thumbnail
        : (widget.thumbnailHint ?? '');
    final topSongs = detail?.topSongs ?? const <MusicTrack>[];
    final albums = detail?.albums ?? const <AlbumSummary>[];
    final singles = detail?.singles ?? const <AlbumSummary>[];
    final videos = detail?.videos ?? const <MusicTrack>[];
    final live = detail?.livePerformances ?? const <MusicTrack>[];
    final playlists = detail?.playlists ?? const <PlaylistSummary>[];
    final featuredOn = detail?.featuredOn ?? const <PlaylistSummary>[];
    final related = detail?.relatedArtists ?? const <ArtistSummary>[];
    final libTracks = _libraryMatches();
    final playable = topSongs.isNotEmpty ? topSongs : libTracks;
    final visibleSongs = (!_showAllSongs && topSongs.length > 5)
        ? topSongs.take(5).toList()
        : topSongs;

    final sectionChips = <(String, GlobalKey)>[
      if (topSongs.isNotEmpty) ('Songs', _songsKey),
      if (albums.isNotEmpty) ('Albums', _albumsKey),
      if (singles.isNotEmpty) ('Singles & EPs', _singlesKey),
      if (videos.isNotEmpty) ('Videos', _videosKey),
      if (live.isNotEmpty) ('Live', _liveKey),
      if (playlists.isNotEmpty) ('Playlists', _playlistsKey),
      if (featuredOn.isNotEmpty) ('Featured On', _featuredKey),
      if (related.isNotEmpty) ('Related', _relatedKey),
      if (detail?.description.isNotEmpty == true ||
          detail?.totalViews.isNotEmpty == true)
        ('About', _aboutKey),
      if (libTracks.isNotEmpty && detail?.source != 'library')
        ('Library', _libraryKey),
    ];

    final statsLine = [
      if (detail?.monthlyAudience.isNotEmpty == true) detail!.monthlyAudience,
      if (detail?.subscribers.isNotEmpty == true)
        '${detail!.subscribers} subscribers',
    ].join(' · ');

    return Container(
      color: skin.bg0,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          SliverAppBar(
            expandedHeight: 300,
            pinned: true,
            stretch: true,
            backgroundColor: skin.bg0,
            leading: Padding(
              padding: const EdgeInsets.all(8.0),
              child: CircleAvatar(
                backgroundColor: Colors.black45,
                child: IconButton(
                  icon: const Icon(Icons.arrow_back_rounded,
                      color: Colors.white, size: 20),
                  onPressed: widget.onBack,
                ),
              ),
            ),
            flexibleSpace: FlexibleSpaceBar(
              titlePadding: const EdgeInsets.fromLTRB(56, 0, 16, 14),
              title: Text(
                heroName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 20,
                  letterSpacing: -0.3,
                  shadows: [
                    Shadow(blurRadius: 12, color: Colors.black87),
                  ],
                ),
              ),
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (heroThumb.isNotEmpty)
                    Image.network(
                      heroThumb,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      cacheWidth: 720,
                      filterQuality: FilterQuality.medium,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => Container(color: skin.bg1),
                    )
                  else
                    Container(color: skin.bg1),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.2),
                          skin.bg0.withValues(alpha: 0.55),
                          skin.bg0,
                        ],
                        stops: const [0.0, 0.65, 1.0],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 54,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Hero(
                          tag: 'artist_avatar_${widget.artistId ?? heroName}',
                          child: Container(
                            width: 100,
                            height: 100,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.22),
                                  width: 2),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.5),
                                  blurRadius: 24,
                                  offset: const Offset(0, 10),
                                ),
                              ],
                            ),
                            child: ClipOval(
                              child: heroThumb.isNotEmpty
                                  ? MusicCoverArt(
                                      url: heroThumb,
                                      size: 100,
                                      borderRadius: 50,
                                    )
                                  : Container(
                                      color: skin.bg2,
                                      child: Icon(Icons.person_rounded,
                                          size: 46, color: skin.aqua),
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: skin.accent.withValues(alpha: 0.24),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color:
                                          skin.accent.withValues(alpha: 0.5)),
                                ),
                                child: Text(
                                  detail?.source == 'library'
                                      ? 'LIBRARY ARTIST'
                                      : 'YOUTUBE MUSIC',
                                  style: TextStyle(
                                    color: skin.accent,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                              ),
                              if (statsLine.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  statsLine,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.9),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                              if (detail?.totalViews.isNotEmpty == true) ...[
                                const SizedBox(height: 2),
                                Text(
                                  detail!.totalViews,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.72),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ] else if (playable.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '${playable.length} tracks ready',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.65),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Action Row: Play / Shuffle / Radio
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: PowerampPressScale(
                      onTap: playable.isEmpty
                          ? null
                          : () => widget.onPlayTrackList(playable, 0),
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: skin.accent,
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.play_arrow_rounded,
                                color: skin.accentContrast, size: 24),
                            const SizedBox(width: 6),
                            Text(
                              'Play',
                              style: TextStyle(
                                color: skin.accentContrast,
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: PowerampPressScale(
                      onTap: playable.isEmpty
                          ? null
                          : () {
                              final shuffled = List<MusicTrack>.from(playable)
                                ..shuffle();
                              widget.onPlayTrackList(shuffled, 0);
                            },
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: skin.bg1,
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                              color: Colors.white.withValues(alpha: 0.12)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.shuffle_rounded,
                                color: skin.fg, size: 20),
                            const SizedBox(width: 6),
                            Text(
                              'Shuffle',
                              style: TextStyle(
                                color: skin.fg,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  PowerampPressScale(
                    onTap: playable.isEmpty
                        ? null
                        : () => widget.onStartRadio(playable.first),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      decoration: BoxDecoration(
                        color: skin.bg1,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                            color: skin.aqua.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.sensors_rounded,
                              color: skin.aqua, size: 19),
                          const SizedBox(width: 6),
                          Text(
                            'Radio',
                            style: TextStyle(
                              color: skin.aqua,
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Quick-jump section chips
          if (!_loading && sectionChips.length > 1)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 38,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  scrollDirection: Axis.horizontal,
                  itemCount: sectionChips.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final chip = sectionChips[i];
                    return ActionChip(
                      label: Text(
                        chip.$1,
                        style: TextStyle(
                          color: skin.fg,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      backgroundColor: skin.bg1,
                      side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.08)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      onPressed: () => _jumpTo(chip.$2),
                    );
                  },
                ),
              ),
            ),

          if (_loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),

          // Top Songs
          if (!_loading && topSongs.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                key: _songsKey,
                padding: const EdgeInsets.only(top: 10),
                child: _sectionHeader(
                  'Top Songs',
                  skin,
                  trailing: topSongs.length > 5
                      ? TextButton(
                          onPressed: () => setState(
                              () => _showAllSongs = !_showAllSongs),
                          child: Text(
                            _showAllSongs
                                ? 'Show less'
                                : 'Show all (${topSongs.length})',
                            style: TextStyle(
                              color: skin.accent,
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final t = visibleSongs[i];
                  return PowerampStaggeredEntrance(
                    index: i,
                    child: _buildTrackRow(context, t, topSongs, i, skin),
                  );
                },
                childCount: visibleSongs.length,
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 18)),
          ],

          // Albums Carousel
          if (!_loading && albums.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _albumsKey,
                child: _sectionHeader('Albums', skin),
              ),
            ),
            SliverToBoxAdapter(child: _buildAlbumCarousel(albums, skin)),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // Singles & EPs Carousel
          if (!_loading && singles.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _singlesKey,
                child: _sectionHeader('Singles & EPs', skin),
              ),
            ),
            SliverToBoxAdapter(child: _buildAlbumCarousel(singles, skin)),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // Videos Carousel (16:9 widescreen like YouTube Music)
          if (!_loading && videos.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _videosKey,
                child: _sectionHeader('Videos', skin),
              ),
            ),
            SliverToBoxAdapter(
              child: _buildVideoCarousel(videos, skin, isLive: false),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // Live Performances Carousel
          if (!_loading && live.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _liveKey,
                child: _sectionHeader('Live Performances', skin),
              ),
            ),
            SliverToBoxAdapter(
              child: _buildVideoCarousel(live, skin, isLive: true),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // Playlists by Artist
          if (!_loading && playlists.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _playlistsKey,
                child: _sectionHeader('Playlists by $heroName', skin),
              ),
            ),
            SliverToBoxAdapter(child: _buildPlaylistCarousel(playlists, skin)),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // Featured On
          if (!_loading && featuredOn.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _featuredKey,
                child: _sectionHeader('Featured On', skin),
              ),
            ),
            SliverToBoxAdapter(
                child: _buildPlaylistCarousel(featuredOn, skin)),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // Related Artists Carousel
          if (!_loading && related.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Container(
                key: _relatedKey,
                child: _sectionHeader('Fans Might Also Like', skin),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 158,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  scrollDirection: Axis.horizontal,
                  itemCount: related.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 14),
                  itemBuilder: (context, i) {
                    final a = related[i];
                    return PowerampStaggeredEntrance(
                      index: i,
                      child: PowerampPressScale(
                        onTap: () => widget.onOpenArtist(a),
                        child: SizedBox(
                          width: 96,
                          child: Column(
                            children: [
                              ClipOval(
                                child: a.thumbnail.isNotEmpty
                                    ? MusicCoverArt(
                                        url: a.thumbnail,
                                        size: 92,
                                        borderRadius: 46,
                                      )
                                    : Container(
                                        width: 92,
                                        height: 92,
                                        color: skin.bg2,
                                        child: Icon(Icons.person_rounded,
                                            color: skin.aqua, size: 38),
                                      ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                a.name,
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (a.subscribers.isNotEmpty)
                                Text(
                                  a.subscribers,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 10.5,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 22)),
          ],

          // About Card (total views + expandable bio)
          if (!_loading &&
              (detail?.description.isNotEmpty == true ||
                  detail?.totalViews.isNotEmpty == true))
            SliverToBoxAdapter(
              child: Padding(
                key: _aboutKey,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 22),
                child: GestureDetector(
                  onTap: detail?.description.isNotEmpty == true
                      ? () => setState(() => _bioExpanded = !_bioExpanded)
                      : null,
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: skin.bg1,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: Colors.white.withValues(alpha: 0.06)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'About',
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (detail?.totalViews.isNotEmpty == true)
                              Text(
                                detail!.totalViews,
                                style: TextStyle(
                                  color: skin.accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                          ],
                        ),
                        if (detail?.description.isNotEmpty == true) ...[
                          const SizedBox(height: 8),
                          Text(
                            detail!.description,
                            maxLines: _bioExpanded ? 40 : 4,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: skin.textMuted,
                              fontSize: 12.5,
                              height: 1.48,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _bioExpanded ? 'Show less' : 'Read more',
                            style: TextStyle(
                              color: skin.accent,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // In Your Library
          if (!_loading && libTracks.isNotEmpty && detail?.source != 'library') ...[
            SliverToBoxAdapter(
              child: Container(
                key: _libraryKey,
                child: _sectionHeader('In Your Library', skin),
              ),
            ),
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) => PowerampStaggeredEntrance(
                  index: i,
                  child:
                      _buildTrackRow(context, libTracks[i], libTracks, i, skin),
                ),
                childCount: libTracks.length,
              ),
            ),
          ],

          if (!_loading && playable.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    'No songs found for "$heroName".',
                    style: TextStyle(color: skin.textMuted, fontSize: 14),
                  ),
                ),
              ),
            ),

          const SliverToBoxAdapter(child: SizedBox(height: 150)),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, AppSkin skin, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 12, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: skin.fg,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _buildAlbumCarousel(List<AlbumSummary> items, AppSkin skin) {
    return SizedBox(
      height: 196,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final alb = items[i];
          return PowerampStaggeredEntrance(
            index: i,
            child: PowerampPressScale(
              onTap: () => widget.onOpenAlbum(alb),
              child: SizedBox(
                width: 138,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: MusicCoverArt(
                        url: alb.thumbnail,
                        size: 138,
                        borderRadius: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      alb.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [alb.type, if (alb.year.isNotEmpty) alb.year].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPlaylistCarousel(List<PlaylistSummary> items, AppSkin skin) {
    return SizedBox(
      height: 200,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final pl = items[i];
          final sub = [
            if (pl.author.isNotEmpty) pl.author,
            if (pl.views.isNotEmpty) pl.views,
          ].join(' · ');
          return PowerampStaggeredEntrance(
            index: i,
            child: PowerampPressScale(
              onTap: () => widget.onOpenAlbum(
                AlbumSummary(
                  id: pl.id,
                  title: pl.title,
                  artist: pl.author,
                  type: 'Playlist',
                  thumbnail: pl.thumbnail,
                ),
              ),
              child: SizedBox(
                width: 138,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: MusicCoverArt(
                            url: pl.thumbnail,
                            size: 138,
                            borderRadius: 12,
                          ),
                        ),
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Icon(Icons.playlist_play_rounded,
                                color: Colors.white, size: 16),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      pl.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub.isNotEmpty ? sub : 'Playlist',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildVideoCarousel(
    List<MusicTrack> items,
    AppSkin skin, {
    required bool isLive,
  }) {
    return SizedBox(
      height: 178,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final v = items[i];
          final thumb = v.thumbnail.isNotEmpty ? v.thumbnail : v.thumbnailUrl;
          return PowerampStaggeredEntrance(
            index: i,
            child: PowerampPressScale(
              onTap: () => widget.onPlayTrackList(items, i),
              child: SizedBox(
                width: 214,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: SizedBox(
                        width: 214,
                        height: 120,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (thumb.isNotEmpty)
                              Image.network(
                                thumb,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                  color: skin.bg2,
                                  child: Icon(Icons.music_video_rounded,
                                      color: skin.textMuted, size: 32),
                                ),
                              )
                            else
                              Container(
                                color: skin.bg2,
                                child: Icon(Icons.music_video_rounded,
                                    color: skin.textMuted, size: 32),
                              ),
                            Positioned(
                              right: 8,
                              bottom: 8,
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.65),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.play_arrow_rounded,
                                    color: Colors.white, size: 18),
                              ),
                            ),
                            if (isLive)
                              Positioned(
                                left: 8,
                                top: 8,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: skin.red.withValues(alpha: 0.9),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text(
                                    'LIVE',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      v.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      v.subtitle.isNotEmpty ? v.subtitle : v.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTrackRow(
    BuildContext context,
    MusicTrack t,
    List<MusicTrack> list,
    int index,
    AppSkin skin,
  ) {
    final isPlaying = PlaybackController.instance.currentItem?.id == t.id;
    return MouseRegion(
      onEnter: (_) => PlaybackController.instance.precacheTrack(t.id),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        leading: Stack(
          alignment: Alignment.center,
          children: [
            MusicCoverArt(
              url: t.thumbnail.isNotEmpty ? t.thumbnail : t.thumbnailUrl,
              size: 48,
              borderRadius: 8,
            ),
            if (isPlaying)
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.graphic_eq_rounded,
                    color: skin.accent, size: 22),
              ),
          ],
        ),
        title: Text(
          t.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isPlaying ? skin.accent : skin.fg,
            fontWeight: isPlaying ? FontWeight.w800 : FontWeight.w600,
            fontSize: 14.5,
          ),
        ),
        subtitle: Text(
          [
            if (t.album.isNotEmpty) t.album,
            if (t.duration > 0) formatTrackDuration(t.duration),
            if (t.viewsHint.isNotEmpty) t.viewsHint,
          ].where((s) => s.isNotEmpty).join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: skin.textMuted, fontSize: 12),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            HeartButton(track: t, size: 19),
            IconButton(
              icon: Icon(Icons.more_vert_rounded,
                  color: skin.textMuted, size: 20),
              onPressed: () => PowerampTrackContextSheet.show(context, track: t),
            ),
          ],
        ),
        onTap: () => widget.onPlayTrackList(list, index),
        onLongPress: () => PowerampTrackContextSheet.show(context, track: t),
      ),
    );
  }
}

extension _MusicTrackSubtitleHint on MusicTrack {
  String get viewsHint => subtitle.contains('play') || subtitle.contains('view')
      ? subtitle.split('•').last.trim()
      : '';
}
