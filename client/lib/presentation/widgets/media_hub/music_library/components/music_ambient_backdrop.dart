import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'music_cover_art.dart';

/// Lightweight ambient artwork backdrop derived from the active track's cover.
/// Decodes the cover at ~20x20px and stretches it bilinearly under a smooth
/// dark scrim so it achieves the same soft ambient diffusion as a heavy blur
/// shader at near-zero GPU cost (60/120 fps on mobile).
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
    final baseColor = skin.isOled ? Colors.black : const Color(0xFF0E1115);

    return DecoratedBox(
      decoration: BoxDecoration(color: baseColor),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasArt)
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 420),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: Opacity(
                    key: ValueKey('amb_${trackId}_$thumbnailUrl'),
                    opacity: skin.isOled ? 0.34 : 0.48,
                    child: FittedBox(
                      fit: BoxFit.cover,
                      clipBehavior: Clip.hardEdge,
                      child: MusicCoverArt(
                        url: thumbnailUrl,
                        trackId: trackId,
                        filePath: filePath,
                        size: 20,
                        decodeSize: 20,
                        borderRadius: 0,
                        showShadow: false,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // Smooth dark scrim for crisp contrast and readability.
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    baseColor.withValues(alpha: skin.isOled ? 0.45 : 0.36),
                    baseColor.withValues(alpha: skin.isOled ? 0.78 : 0.70),
                    baseColor.withValues(alpha: skin.isOled ? 0.94 : 0.90),
                  ],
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
