import 'package:flutter/material.dart';
import '../../../../../core/update/ota_update_service.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../../../../../theme/life_tokens.dart';
import '../../../common/release_notes_sheet.dart';
import '../poweramp_equalizer_modal.dart';
import 'download_queue_sheet.dart';
import 'music_stats_sheet.dart';
import 'poweramp_settings_sheet.dart';

/// Clean, skin-reactive LifeOS Music menu bottom sheet.
class PowerampMenuSheet extends StatelessWidget {
  const PowerampMenuSheet({super.key});

  static void show(BuildContext context) {
    final skin = context.skin;
    showModalBottomSheet(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(LifeTokens.r28)),
      ),
      builder: (_) => const PowerampMenuSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          LifeTokens.s20,
          LifeTokens.s12,
          LifeTokens.s20,
          LifeTokens.s16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: skin.fg.withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: LifeTokens.s16),
            Text(
              'Music',
              style: TextStyle(
                color: skin.fg,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: LifeTokens.s12),
            ListTile(
              leading: Icon(Icons.settings_outlined, color: skin.fg, size: 22),
              title: Text(
                'Settings',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                'Theme, audio quality, lossless sources & home layout',
                style: TextStyle(color: skin.textMuted, fontSize: 12),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: skin.textMuted,
                size: 20,
              ),
              onTap: () {
                Navigator.pop(context);
                PowerampSettingsSheet.show(context);
              },
            ),
            ListTile(
              leading: Icon(Icons.equalizer_rounded, color: skin.fg, size: 22),
              title: Text(
                'Equalizer & Automix',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                '10-band EQ, Tone, Spatial 3D & crossfade',
                style: TextStyle(color: skin.textMuted, fontSize: 12),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: skin.textMuted,
                size: 20,
              ),
              onTap: () {
                Navigator.pop(context);
                PowerampEqualizerModal.show(context, initialMode: 0);
              },
            ),
            ListTile(
              leading: Icon(Icons.insights_rounded, color: skin.fg, size: 22),
              title: Text(
                'Listening stats',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                'Top artists, plays & listening time',
                style: TextStyle(color: skin.textMuted, fontSize: 12),
              ),
              onTap: () {
                Navigator.pop(context);
                MusicStatsSheet.show(context);
              },
            ),
            ListTile(
              leading: Icon(Icons.download_outlined, color: skin.fg, size: 22),
              title: Text(
                'Downloads',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              subtitle: Text(
                'Manage active server downloads',
                style: TextStyle(color: skin.textMuted, fontSize: 12),
              ),
              onTap: () {
                Navigator.pop(context);
                DownloadQueueSheet.show(context);
              },
            ),
            ListTile(
              leading: Icon(Icons.new_releases_outlined, color: skin.fg, size: 22),
              title: Text(
                'Release notes',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                'Latest LifeOS release notes & updates',
                style: TextStyle(color: skin.textMuted, fontSize: 12),
              ),
              onTap: () async {
                Navigator.pop(context);
                final rel = await OtaUpdateService.instance.fetchLatestRelease();
                if (!context.mounted) return;
                if (rel != null) {
                  ReleaseNotesSheet.show(context, rel);
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('No changelog available')),
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}
