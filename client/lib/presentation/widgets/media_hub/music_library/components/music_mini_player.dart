import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'music_cover_art.dart';
import 'poweramp_motion.dart';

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
        final effectiveTrackId = activeItem?.id.isNotEmpty == true ? activeItem!.id : currentTrackId;
        final effectiveTitle = activeItem?.title.isNotEmpty == true ? activeItem!.title : currentTitle;
        final effectiveArtist = activeItem?.artist.isNotEmpty == true ? activeItem!.artist : currentArtist;
        final effectiveThumbnail = activeItem?.thumbnail.isNotEmpty == true ? activeItem!.thumbnail : currentThumbnail;
        final slideDir = playbackController.lastSkipDirection >= 0 ? 1.0 : -1.0;

        if (player == null || effectiveTrackId.isEmpty || activeItem == null) {
          return const SizedBox.shrink();
        }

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
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: Container(
            decoration: BoxDecoration(
              color: (skin.isOled ? Colors.black : const Color(0xFF15191F))
                  .withValues(alpha: 0.74),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: playbackController.isCrossfading
                    ? skin.accent.withValues(alpha: 0.55)
                    : Colors.white.withValues(alpha: 0.10),
                width: playbackController.isCrossfading ? 1.2 : 0.8,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.42),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                )
              ],
            ),
            child: StreamBuilder<PlayerState>(
              stream: player.playerStateStream,
              builder: (context, snapshot) {
                final playing = playbackController.isPlaying;
                final loading = playbackController.isLoading;

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (playbackController.isCrossfading)
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(
                          begin: 0.0,
                          end: playbackController.crossfadeProgress.clamp(0.05, 1.0),
                        ),
                        duration: const Duration(milliseconds: 120),
                        builder: (context, value, _) {
                          return LinearProgressIndicator(
                            value: value,
                            minHeight: 2.5,
                            backgroundColor: Colors.transparent,
                            color: skin.accent,
                          );
                        },
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                      child: Row(
                        children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 280),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, anim) => FadeTransition(
                              opacity: anim,
                              child: ScaleTransition(
                                scale: Tween<double>(begin: 0.9, end: 1.0).animate(anim),
                                child: child,
                              ),
                            ),
                            child: Hero(
                              key: ValueKey('mini_art_$effectiveTrackId'),
                              tag:
                                  'now_playing_artwork_${effectiveTrackId.isEmpty ? "empty" : effectiveTrackId}',
                              child: MusicCoverArt(
                                url: effectiveThumbnail,
                                trackId: effectiveTrackId,
                                filePath: activeItem.filePath,
                                size: 42,
                                borderRadius: 6,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 260),
                              switchInCurve: Curves.easeOutCubic,
                              transitionBuilder: (child, anim) => FadeTransition(
                                opacity: anim,
                                child: SlideTransition(
                                  position: Tween<Offset>(
                                    begin: Offset(0.14 * slideDir, 0),
                                    end: Offset.zero,
                                  ).animate(anim),
                                  child: child,
                                ),
                              ),
                              child: Column(
                                key: ValueKey('mini_meta_$effectiveTrackId'),
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    effectiveTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: skin.fg,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  if (playbackController.playbackError != null)
                                    Row(
                                      children: [
                                        Icon(Icons.error_outline_rounded,
                                            size: 13, color: skin.red),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            playbackController.playbackError!,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: skin.red,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ],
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
                                                  : 'LifeOS Audio',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: skin.textMuted,
                                                fontSize: 12,
                                                decoration: TextDecoration.underline,
                                                decorationColor: skin.textMuted.withValues(alpha: 0.25),
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (playbackController.isCrossfading) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1.5),
                                            decoration: BoxDecoration(
                                              color: skin.accent.withValues(alpha: 0.24),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              'AUTOMIX',
                                              style: TextStyle(
                                                color: skin.accent,
                                                fontSize: 8.5,
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                          ),
                                        ] else if (playbackController.activeStreamType.isNotEmpty) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 5, vertical: 1.5),
                                            decoration: BoxDecoration(
                                              color: skin.accent.withValues(alpha: 0.15),
                                              borderRadius: BorderRadius.circular(4),
                                              border: Border.all(
                                                color: skin.accent.withValues(alpha: 0.35),
                                                width: 0.5,
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.bolt_rounded, size: 10, color: skin.accent),
                                                const SizedBox(width: 2),
                                                Text(
                                                  '${playbackController.activeStreamType.toUpperCase()}${playbackController.activeBitrate > 0 ? " ${playbackController.activeBitrate ~/ 1000}K" : ""}',
                                                  style: TextStyle(
                                                    color: skin.accent,
                                                    fontSize: 8.5,
                                                    fontWeight: FontWeight.w700,
                                                    letterSpacing: 0.2,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            iconSize: 32,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                            tooltip: playing ? 'Pause' : 'Play',
                            icon: Stack(
                              alignment: Alignment.center,
                              children: [
                                if (loading)
                                  SizedBox(
                                    width: 28,
                                    height: 28,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: skin.accent.withValues(alpha: 0.5),
                                    ),
                                  ),
                                Icon(
                                  playing
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  color: skin.fg,
                                  size: 30,
                                ),
                              ],
                            ),
                            onPressed: playbackController.togglePlayPause,
                          ),
                        ],
                      ),
                    ),
                    // Inset smooth progress bar (prevents thumb clipping over rounded pill corners)
                    StreamBuilder<Duration>(
                      stream: player.positionStream,
                      builder: (context, posSnap) {
                        final pos = posSnap.data ?? Duration.zero;
                        final dur = player.duration ?? Duration.zero;
                        final totalMs = dur.inMilliseconds.toDouble();
                        final ratio = totalMs > 0
                            ? (pos.inMilliseconds.toDouble() / totalMs).clamp(0.0, 1.0)
                            : 0.0;
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 7),
                          child: LayoutBuilder(
                            builder: (ctx, constraints) {
                              void seekAt(double dx) {
                                if (totalMs <= 0 || constraints.maxWidth <= 0) return;
                                final pct = (dx / constraints.maxWidth).clamp(0.0, 1.0);
                                playbackController.seek(
                                  Duration(milliseconds: (pct * totalMs).round()),
                                );
                              }

                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapDown: (d) => seekAt(d.localPosition.dx),
                                onHorizontalDragUpdate: (d) => seekAt(d.localPosition.dx),
                                child: SizedBox(
                                  height: 10,
                                  child: Center(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(2),
                                      child: SizedBox(
                                        height: 2.8,
                                        width: double.infinity,
                                        child: Stack(
                                          children: [
                                            Container(color: Colors.white.withValues(alpha: 0.14)),
                                            FractionallySizedBox(
                                              widthFactor: ratio,
                                              child: Container(
                                                color: Colors.white.withValues(alpha: 0.90),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        );
                      },
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
        );
      },
    );
  }
}
