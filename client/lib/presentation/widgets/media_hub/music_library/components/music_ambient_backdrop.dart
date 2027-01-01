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
    this.intensity = 1.0,
    this.child,
  });

  final String thumbnailUrl;
  final String trackId;
  final String? filePath;
  final double sigma;
  final double intensity;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final hasArt = thumbnailUrl.trim().isNotEmpty || trackId.startsWith('phone_');
    final baseColor = skin.bg0;
    // Fold artwork opacity + optional intensity directly into the scrim alpha
    // so we avoid an expensive full-viewport Opacity saveLayer on every frame.
    final artAlpha = (skin.isOled ? 0.24 : 0.26) * intensity.clamp(0.0, 1.0);
    final topScrimAlpha =
        (1.0 - artAlpha * (1.0 - (skin.isOled ? 0.55 : 0.52))).clamp(0.0, 1.0);
    final midScrimAlpha =
        (1.0 - artAlpha * (1.0 - (skin.isOled ? 0.84 : 0.82))).clamp(0.0, 1.0);

    return ColoredBox(
      color: baseColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasArt && artAlpha > 0.005)
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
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
          // Smooth theme-matched scrim so LifeOS skin colors stay crisp and dominant.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      baseColor.withValues(alpha: topScrimAlpha),
                      baseColor.withValues(alpha: midScrimAlpha),
                      baseColor,
                    ],
                    stops: const [0.0, 0.58, 1.0],
                  ),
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
