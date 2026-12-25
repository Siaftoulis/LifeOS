import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../components/heart_button.dart';
import '../components/music_cover_art.dart';
import '../components/poweramp_motion.dart';
import '../components/poweramp_track_context_sheet.dart';
import '../music_formatters.dart';

/// YouTube Music x Poweramp Album Detail Page.
class AlbumDetailPage extends StatefulWidget {
  const AlbumDetailPage({
    super.key,
    required this.albumId,
    required this.albumTitle,
    this.artistName,
    this.artistId,
    this.thumbnailHint,
    required this.onPlayTrackList,
    required this.onBack,
    required this.onOpenArtist,
  });

  final String albumId;
  final String albumTitle;
  final String? artistName;
  final String? artistId;
  final String? thumbnailHint;
  final void Function(List<MusicTrack> tracks, int index) onPlayTrackList;
  final VoidCallback onBack;
  final void Function(String? artistId, String artistName) onOpenArtist;

  @override
  State<AlbumDetailPage> createState() => _AlbumDetailPageState();
}

class _AlbumDetailPageState extends State<AlbumDetailPage> {
  AlbumDetail? _detail;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await MusicRepository.instance.getAlbumDetail(
      widget.albumId,
      fallbackTitle: widget.albumTitle,
      fallbackArtist: widget.artistName,
    );
    if (!mounted) return;
    setState(() {
      _detail = res;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final detail = _detail;
    final title = (detail?.title.isNotEmpty == true)
        ? detail!.title
        : widget.albumTitle;
    final artist = (detail?.artist.isNotEmpty == true)
        ? detail!.artist
        : (widget.artistName ?? '');
    final artistId = (detail?.artistId.isNotEmpty == true)
        ? detail!.artistId
        : (widget.artistId ?? '');
    final cover = (detail?.thumbnail.isNotEmpty == true)
        ? detail!.thumbnail
        : (widget.thumbnailHint ?? '');
    final tracks = detail?.tracks ?? const <MusicTrack>[];

    return Container(
      color: skin.bg0,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          SliverAppBar(
            expandedHeight: 280,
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
              background: Stack(
                fit: StackFit.expand,
                children: [
                  if (cover.isNotEmpty)
                    Image.network(
                      cover,
                      key: ValueKey('album_bg_$cover'),
                      fit: BoxFit.cover,
                      cacheWidth: 24,
                      filterQuality: FilterQuality.medium,
                      gaplessPlayback: false,
                      errorBuilder: (_, __, ___) =>
                          Container(color: skin.bg1),
                    )
                  else
                    Container(color: skin.bg1),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.3),
                          skin.bg0.withValues(alpha: 0.72),
                          skin.bg0,
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 20,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Container(
                          width: 124,
                          height: 124,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.55),
                                blurRadius: 24,
                                offset: const Offset(0, 10),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: MusicCoverArt(
                              url: cover,
                              size: 124,
                              borderRadius: 14,
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                (detail?.type ?? 'Album').toUpperCase(),
                                style: TextStyle(
                                  color: skin.accent,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.9,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  height: 1.15,
                                ),
                              ),
                              if (artist.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                GestureDetector(
                                  onTap: () =>
                                      widget.onOpenArtist(artistId, artist),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: Colors.white
                                                .withValues(alpha: 0.9),
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            decoration:
                                                TextDecoration.underline,
                                            decorationColor: Colors.white38,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(Icons.chevron_right_rounded,
                                          size: 16,
                                          color: Colors.white
                                              .withValues(alpha: 0.7)),
                                    ],
                                  ),
                                ),
                              ],
                              const SizedBox(height: 4),
                              Text(
                                [
                                  if (detail?.year.isNotEmpty == true)
                                    detail!.year,
                                  if (tracks.isNotEmpty)
                                    '${tracks.length} song${tracks.length == 1 ? '' : 's'}',
                                ].join(' · '),
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.6),
                                  fontSize: 12,
                                ),
                              ),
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

          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: PowerampPressScale(
                      onTap: tracks.isEmpty
                          ? null
                          : () => widget.onPlayTrackList(tracks, 0),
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
                              'Play Album',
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
                      onTap: tracks.isEmpty
                          ? null
                          : () {
                              final shuffled = List<MusicTrack>.from(tracks)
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
                ],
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

          if (!_loading && tracks.isNotEmpty)
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final t = tracks[i];
                  final isPlaying =
                      PlaybackController.instance.currentItem?.id == t.id;
                  return PowerampStaggeredEntrance(
                    index: i,
                    child: MouseRegion(
                      onEnter: (_) =>
                          PlaybackController.instance.precacheTrack(t.id),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 2),
                        leading: SizedBox(
                          width: 34,
                          child: Center(
                            child: isPlaying
                                ? Icon(Icons.graphic_eq_rounded,
                                    color: skin.accent, size: 20)
                                : Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      color: skin.textMuted,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                          ),
                        ),
                        title: Text(
                          t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isPlaying ? skin.accent : skin.fg,
                            fontWeight:
                                isPlaying ? FontWeight.w800 : FontWeight.w600,
                            fontSize: 14.5,
                          ),
                        ),
                        subtitle: Text(
                          [
                            if (t.artist.isNotEmpty) t.artist,
                            if (t.duration > 0) formatTrackDuration(t.duration),
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(color: skin.textMuted, fontSize: 12),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            HeartButton(track: t, size: 19),
                            IconButton(
                              icon: Icon(Icons.more_vert_rounded,
                                  color: skin.textMuted, size: 20),
                              onPressed: () => PowerampTrackContextSheet.show(
                                  context,
                                  track: t),
                            ),
                          ],
                        ),
                        onTap: () => widget.onPlayTrackList(tracks, i),
                        onLongPress: () =>
                            PowerampTrackContextSheet.show(context, track: t),
                      ),
                    ),
                  );
                },
                childCount: tracks.length,
              ),
            ),

          if (!_loading && tracks.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    'No tracks found in this album.',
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
}
