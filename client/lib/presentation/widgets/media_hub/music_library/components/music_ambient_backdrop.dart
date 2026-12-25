import 'dart:ui';
import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'music_cover_art.dart';

/// Soft blurred ambient background derived from the active track's artwork,
/// rendered behind Library/Search/EQ using Flutter's built-in ImageFiltered
/// with zero extra dependencies.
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
                  duration: const Duration(milliseconds: 500),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: ClipRect(
                    key: ValueKey('amb_${trackId}_$thumbnailUrl'),
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(
                        sigmaX: sigma,
                        sigmaY: sigma,
                        tileMode: TileMode.mirror,
                      ),
                      child: Transform.scale(
                        scale: 1.18,
                        child: Opacity(
                          opacity: skin.isOled ? 0.34 : 0.48,
                          child: SizedBox.expand(
                            child: MusicCoverArt(
                              url: thumbnailUrl,
                              trackId: trackId,
                              filePath: filePath,
                              size: 160,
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
                    baseColor.withValues(alpha: skin.isOled ? 0.45 : 0.35),
                    baseColor.withValues(alpha: skin.isOled ? 0.78 : 0.68),
                    baseColor.withValues(alpha: skin.isOled ? 0.94 : 0.88),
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
