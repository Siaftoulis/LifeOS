import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'music_cover_art.dart';

/// Lightweight theme-matched ambient artwork backdrop derived from the active
/// track's cover. Decodes the cover at ~24x24px and expands it edge-to-edge
/// under a smooth [AppSkin.bg0] gradient scrim so the active LifeOS theme
/// remains dominant at near-zero GPU cost (60/120 fps on mobile).
class MusicAmbientBackdrop extends StatelessWidget {
  const MusicAmbientBackdrop({
    super.key,
    required this.thumbnailUrl,
    required this.trackId,
    this.filePath,
    this.sigma = 46,
    this.child,
  });

  final String thumbnailUrl;
  final String trackId;
  final String? filePath;
  final double sigma;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final hasArt = thumbnailUrl.trim().isNotEmpty || trackId.startsWith('phone_');
    final baseColor = skin.bg0;

    return ColoredBox(
      color: baseColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasArt)
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 420),
                  layoutBuilder: (currentChild, previousChildren) {
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        ...previousChildren,
                        if (currentChild != null) currentChild,
                      ],
                    );
                  },
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: SizedBox.expand(
                    key: ValueKey('amb_${trackId}_$thumbnailUrl'),
                    child: Opacity(
                      opacity: skin.isOled ? 0.24 : 0.26,
                      child: FittedBox(
                        fit: BoxFit.cover,
                        clipBehavior: Clip.hardEdge,
                        child: MusicCoverArt(
                          url: thumbnailUrl,
                          trackId: trackId,
                          filePath: filePath,
                          size: 24,
                          decodeSize: 24,
                          borderRadius: 0,
                          showShadow: false,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // Smooth theme-matched scrim so LifeOS skin colors stay crisp and dominant.
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    baseColor.withValues(alpha: skin.isOled ? 0.55 : 0.52),
                    baseColor.withValues(alpha: skin.isOled ? 0.84 : 0.82),
                    baseColor,
                  ],
                  stops: const [0.0, 0.58, 1.0],
                ),
              ),
            ),
          ),
          if (child != null) child!,
        ],
      ),
    );
  }
}
