import 'package:flutter/material.dart';
import '../../../../../core/domain_repositories.dart';
import '../../../../../core/music_playback/direct_youtube_stream_resolver.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../music_formatters.dart';
import 'lossless_sources_modal.dart';

/// Plain-language download picker clearly separating offline device saves from
/// permanent home server library downloads.
class DownloadQualitySheet extends StatelessWidget {
  final MusicTrack track;

  const DownloadQualitySheet({
    super.key,
    required this.track,
  });

  static Future<String?> show(BuildContext context, {required MusicTrack track}) {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => DownloadQualitySheet(track: track),
    );
  }

  String _resolvedThumb() {
    if (track.thumbnail.trim().isNotEmpty) return track.thumbnail.trim();
    if (DirectYouTubeStreamResolver.isYouTubeVideoId(track.id)) {
      return 'https://i.ytimg.com/vi/${track.id.trim()}/hqdefault.jpg';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final thumb = _resolvedThumb();

    return Container(
      decoration: BoxDecoration(
        color: skin.bg1,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: skin.fg.withValues(alpha: 0.10), width: 1),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Drag Handle
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: skin.fg.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Track Header
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 52,
                      height: 52,
                      color: skin.bg2,
                      child: thumb.isNotEmpty
                          ? Image.network(
                              sanitizeMusicThumbnailUrl(thumb, maxSize: 120),
                              key: ValueKey('dld_${track.id}_$thumb'),
                              width: 52,
                              height: 52,
                              cacheWidth: 120,
                              fit: BoxFit.cover,
                              gaplessPlayback: false,
                              errorBuilder: (_, __, ___) => Icon(
                                Icons.music_note_rounded,
                                color: skin.accent,
                                size: 24,
                              ),
                            )
                          : Icon(
                              Icons.music_note_rounded,
                              color: skin.accent,
                              size: 24,
                            ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: skin.fg,
                            fontSize: 15.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${track.artist.isNotEmpty ? track.artist : "Unknown Artist"} · ${formatTrackDuration(track.duration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: skin.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 20),

              // Section 1: This Device (Offline)
              Text(
                'SAVE ON THIS DEVICE',
                style: TextStyle(
                  color: skin.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                ),
              ),
              const SizedBox(height: 8),
              _QualityOptionTile(
                icon: Icons.phone_android_rounded,
                iconColor: skin.aqua,
                title: 'Save for Offline Listening',
                tag: 'NO INTERNET',
                description:
                    'Downloads straight to this phone or PC so it plays even without Wi-Fi or mobile data.',
                isRecommended: false,
                skin: skin,
                onTap: () => Navigator.of(context).pop('offline'),
              ),

              const SizedBox(height: 18),

              // Section 2: Home Server Library
              Text(
                'SAVE TO HOME SERVER LIBRARY',
                style: TextStyle(
                  color: skin.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                ),
              ),
              const SizedBox(height: 8),
              _QualityOptionTile(
                icon: Icons.high_quality_rounded,
                iconColor: skin.accent,
                title: 'Best Available Quality',
                tag: 'RECOMMENDED',
                description:
                    'Stores permanently in your LifeOS library. Automatically tries the highest quality audio available with cover art.',
                isRecommended: true,
                skin: skin,
                onTap: () => Navigator.of(context).pop('best'),
              ),
              const SizedBox(height: 10),
              _QualityOptionTile(
                icon: Icons.speed_rounded,
                iconColor: skin.yellow,
                title: 'Quick Save',
                tag: 'FASTER',
                description:
                    'Saves quickly straight from YouTube Music. Uses less waiting time and smaller storage.',
                isRecommended: false,
                skin: skin,
                onTap: () => Navigator.of(context).pop('fast'),
              ),

              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => LosslessSourcesModal.show(context),
                  icon: Icon(Icons.tune_rounded, size: 15, color: skin.textMuted),
                  label: Text(
                    'Advanced quality sources',
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QualityOptionTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String tag;
  final String description;
  final bool isRecommended;
  final AppSkin skin;
  final VoidCallback onTap;

  const _QualityOptionTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.tag,
    required this.description,
    required this.isRecommended,
    required this.skin,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isRecommended
              ? skin.accent.withValues(alpha: 0.10)
              : skin.bg2.withValues(alpha: 0.68),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isRecommended
                ? skin.accent.withValues(alpha: 0.45)
                : skin.fg.withValues(alpha: 0.08),
            width: isRecommended ? 1.4 : 1.0,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.16),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: skin.fg,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: iconColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          tag,
                          style: TextStyle(
                            color: iconColor,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    description,
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: skin.textMuted, size: 20),
          ],
        ),
      ),
    );
  }
}
