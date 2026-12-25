import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'heart_button.dart';
import 'music_cover_art.dart';
import 'poweramp_motion.dart';

/// Edge-to-edge flat YouTube Music mini player docked directly above the
/// bottom navigation bar with square artwork, like toggle, play/pause, and a
/// flush 2px progress bar along the bottom edge.
class MusicMiniPlayer extends StatelessWidget {
  const MusicMiniPlayer({
    super.key,
    required this.playbackController,
    required this.currentTrackId,
    required this.currentTitle,
    required this.currentArtist,
    required this.currentThumbnail,
    required this.onTap,
    required this.onOpenLyrics,
  });

  final PlaybackController playbackController;
  final String currentTrackId;
  final String currentTitle;
  final String currentArtist;
  final String currentThumbnail;
  final VoidCallback onTap;
  final VoidCallback onOpenLyrics;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: playbackController,
      builder: (context, _) {
        final skin = context.skin;
        final player = playbackController.player;
        final activeItem = playbackController.currentItem;
        final effectiveTrackId =
            activeItem?.id.isNotEmpty == true ? activeItem!.id : currentTrackId;
        final effectiveTitle =
            activeItem?.title.isNotEmpty == true ? activeItem!.title : currentTitle;
        final effectiveArtist =
            activeItem?.artist.isNotEmpty == true ? activeItem!.artist : currentArtist;
        final effectiveThumbnail = activeItem?.thumbnail.isNotEmpty == true
            ? activeItem!.thumbnail
            : currentThumbnail;
        final slideDir = playbackController.lastSkipDirection >= 0 ? 1.0 : -1.0;

        if (player == null || effectiveTrackId.isEmpty || activeItem == null) {
          return const SizedBox.shrink();
        }

        final surface = skin.isDark ? const Color(0xFF212121) : skin.bg1;
        final fg = skin.isDark ? Colors.white : skin.fg;
        final muted = skin.isDark ? const Color(0xFFAAAAAA) : skin.textMuted;
        final progressFill = skin.isDark ? Colors.white : skin.accent;
        final progressTrack = skin.isDark
            ? Colors.white.withValues(alpha: 0.16)
            : skin.bg2;

        final trackObj = MusicTrack(
          id: effectiveTrackId,
          title: effectiveTitle,
          artist: effectiveArtist,
          album: activeItem.album,
          thumbnail: effectiveThumbnail,
          thumbnailUrl: effectiveThumbnail,
          duration: (player.duration?.inSeconds ?? 0).toDouble(),
        );

        return GestureDetector(
          onTap: onTap,
          onVerticalDragEnd: (details) {
            if (details.primaryVelocity != null && details.primaryVelocity! < -150) {
              onTap();
            }
          },
          onHorizontalDragEnd: (details) {
            if (details.primaryVelocity != null) {
              if (details.primaryVelocity! < -200) {
                playbackController.next();
              } else if (details.primaryVelocity! > 200) {
                playbackController.previous();
              }
            }
          },
          child: RepaintBoundary(
            child: Material(
              color: surface,
              child: StreamBuilder<PlayerState>(
                stream: player.playerStateStream,
                builder: (context, snapshot) {
                  final playing = playbackController.isPlaying;
                  final loading = playbackController.isLoading;

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 58,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
                          child: Row(
                            children: [
                              AnimatedSwitcher(
                                duration: const Duration(milliseconds: 220),
                                child: Hero(
                                  key: ValueKey('mini_art_$effectiveTrackId'),
                                  tag: 'now_playing_artwork_$effectiveTrackId',
                                  child: MusicCoverArt(
                                    url: effectiveThumbnail,
                                    trackId: effectiveTrackId,
                                    filePath: activeItem.filePath,
                                    size: 44,
                                    borderRadius: 4,
                                    showShadow: false,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 220),
                                  transitionBuilder: (child, anim) => FadeTransition(
                                    opacity: anim,
                                    child: SlideTransition(
                                      position: Tween<Offset>(
                                        begin: Offset(0.10 * slideDir, 0),
                                        end: Offset.zero,
                                      ).animate(anim),
                                      child: child,
                                    ),
                                  ),
                                  child: Column(
                                    key: ValueKey('mini_meta_$effectiveTrackId'),
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        effectiveTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: fg,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                          height: 1.2,
                                        ),
                                      ),
                                      const SizedBox(height: 1.5),
                                      if (playbackController.playbackError != null)
                                        Text(
                                          playbackController.playbackError!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: skin.red,
                                            fontSize: 12,
                                          ),
                                        )
                                      else
                                        Row(
                                          children: [
                                            Flexible(
                                              child: GestureDetector(
                                                behavior: HitTestBehavior.opaque,
                                                onTap: () => MusicNavigation.openArtist(
                                                  context,
                                                  artistId: activeItem.artistId,
                                                  artistName: effectiveArtist,
                                                  thumbnailHint: effectiveThumbnail,
                                                ),
                                                child: Text(
                                                  effectiveArtist.isNotEmpty
                                                      ? effectiveArtist
                                                      : 'YouTube Music',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: muted,
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w400,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            if (playbackController.isCrossfading) ...[
                                              const SizedBox(width: 6),
                                              Text(
                                                '· Automix',
                                                style: TextStyle(
                                                  color: skin.accent,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              HeartButton(track: trackObj, size: 22),
                              IconButton(
                                iconSize: 28,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                tooltip: playing ? 'Pause' : 'Play',
                                icon: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    if (loading)
                                      SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: fg.withValues(alpha: 0.55),
                                        ),
                                      ),
                                    Icon(
                                      playing
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      color: fg,
                                      size: 28,
                                    ),
                                  ],
                                ),
                                onPressed: playbackController.togglePlayPause,
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Flush 2px YouTube Music bottom progress bar
                      RepaintBoundary(
                        child: StreamBuilder<Duration>(
                          stream: player.positionStream,
                          builder: (context, posSnap) {
                            final pos = posSnap.data ?? Duration.zero;
                            final dur = player.duration ?? Duration.zero;
                            final totalMs = dur.inMilliseconds.toDouble();
                            final ratio = totalMs > 0
                                ? (pos.inMilliseconds.toDouble() / totalMs)
                                    .clamp(0.0, 1.0)
                                : 0.0;
                            return SizedBox(
                              height: 2,
                              width: double.infinity,
                              child: Stack(
                                children: [
                                  Container(color: progressTrack),
                                  FractionallySizedBox(
                                    widthFactor: playbackController.isCrossfading
                                        ? playbackController.crossfadeProgress
                                            .clamp(0.05, 1.0)
                                        : ratio,
                                    child: Container(
                                      color: playbackController.isCrossfading
                                          ? skin.accent
                                          : progressFill,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}
