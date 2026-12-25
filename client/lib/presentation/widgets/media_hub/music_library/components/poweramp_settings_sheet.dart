import 'package:flutter/material.dart';
import '../../../../../core/music_playback/playback_controller.dart';
import '../../../../../core/update/ota_update_service.dart';
import '../../../../../theme/app_skin_manager.dart';
import '../../../../../theme/app_skin_registry.dart';
import '../../../../../theme/life_tokens.dart';
import '../../../common/release_notes_sheet.dart';
import '../poweramp_equalizer_modal.dart';
import 'home_widget_customizer_sheet.dart';
import 'lossless_sources_modal.dart';
import 'poweramp_motion.dart';
import 'ytm_sync_sheet.dart';

/// Clean, skin-reactive LifeOS Music Settings screen with working actions only
/// and an accessible skin picker (fixes candidate text contrast bug).
class PowerampSettingsSheet extends StatelessWidget {
  const PowerampSettingsSheet({super.key});

  static void show(BuildContext context) {
    Navigator.of(context).push(
      MusicMotionRoutes.slideFromRightRoute(
        const Material(
          color: Colors.transparent,
          child: PowerampSettingsSheet(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;

    final settingsItems = [
      (
        icon: Icons.account_circle_rounded,
        iconColor: skin.red,
        title: 'Google Account (YouTube & Music)',
        desc: 'Single account shared by YouTube feeds, YTM playlists, likes & history',
        onTap: () => YtmSyncSheet.show(context),
      ),
      (
        icon: Icons.palette_rounded,
        iconColor: skin.accent,
        title: 'Look & Feel',
        desc: 'Active skin: ${skin.name} (13 WCAG-tuned themes)',
        onTap: () => _showSkinPicker(context, skin),
      ),
      (
        icon: Icons.equalizer_rounded,
        iconColor: skin.green,
        title: 'Equalizer & Tone DSP',
        desc: '10-band curve sculpting, Auto-Preamp, Bass/Treble & Limiter',
        onTap: () => PowerampEqualizerModal.show(context, initialMode: 0),
      ),
      (
        icon: Icons.auto_mode_rounded,
        iconColor: skin.aqua,
        title: 'Spatial & Automix Transitions',
        desc: 'Hybrid BPM/cue Automix, bass-swap, smooth crossfade & gapless',
        onTap: () => PowerampEqualizerModal.show(context, initialMode: 2),
      ),
      (
        icon: Icons.widgets_rounded,
        iconColor: skin.blue,
        title: 'Home Screen Widget',
        desc: 'Artwork preview, transparency, theme style & tap destination',
        onTap: () => HomeWidgetCustomizerSheet.show(context),
      ),
      (
        icon: Icons.hub_rounded,
        iconColor: skin.yellow,
        title: 'Lossless Sources & Integrations',
        desc: 'Soulseek (slskd) P2P, Tidal & Deezer HiFi credentials',
        onTap: () => LosslessSourcesModal.show(context),
      ),
      (
        icon: Icons.new_releases_outlined,
        iconColor: skin.orange,
        title: 'About & Changelog',
        desc: 'View latest LifeOS version and release notes',
        onTap: () async {
          final rel = await OtaUpdateService.instance.fetchLatestRelease();
          if (!context.mounted) return;
          if (rel != null) {
            ReleaseNotesSheet.show(context, rel);
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Unable to load release notes right now')),
            );
          }
        },
      ),
    ];

    return Material(
      color: skin.bg0,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Single-row compact header (matches CompactHubTabBar rhythm)
            Container(
              height: 52,
              padding: const EdgeInsets.symmetric(horizontal: LifeTokens.s8),
              decoration: BoxDecoration(
                color: skin.bg0,
                border: Border(
                  bottom: BorderSide(color: skin.fg.withValues(alpha: 0.08)),
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: Icon(Icons.arrow_back_rounded, color: skin.fg),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: LifeTokens.s4),
                  Expanded(
                    child: Text(
                      'Music Settings',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: Icon(Icons.close_rounded, color: skin.textMuted),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),

            Expanded(
              child: ListenableBuilder(
                listenable: PlaybackController.instance,
                builder: (context, _) {
                  final dataSaver = PlaybackController.instance.dataSaver;
                  return ListView.separated(
                    padding: const EdgeInsets.all(LifeTokens.s12),
                    itemCount: settingsItems.length + 1,
                    separatorBuilder: (_, __) => const SizedBox(height: LifeTokens.s6),
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Material(
                          color: skin.bg1,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(LifeTokens.r16),
                            side: BorderSide(
                              color: dataSaver
                                  ? skin.accent.withValues(alpha: 0.45)
                                  : skin.fg.withValues(alpha: 0.07),
                            ),
                          ),
                          child: SwitchListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: LifeTokens.s16,
                              vertical: LifeTokens.s6,
                            ),
                            secondary: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: skin.aqua.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(LifeTokens.r12),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.data_saver_on_rounded,
                                color: skin.aqua,
                                size: 22,
                              ),
                            ),
                            title: Text(
                              'Data Saver (Mobile Data)',
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                dataSaver
                                    ? 'On: ~70 kbps Opus, smaller covers, no background preloading'
                                    : 'Save cellular data when away from Wi-Fi',
                                style: TextStyle(
                                  color: skin.textMuted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                            value: dataSaver,
                            activeThumbColor: skin.accent,
                            onChanged: (v) =>
                                PlaybackController.instance.setDataSaver(v),
                          ),
                        );
                      }
                      final item = settingsItems[i - 1];
                      return Material(
                        color: skin.bg1,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(LifeTokens.r16),
                          side: BorderSide(color: skin.fg.withValues(alpha: 0.07)),
                        ),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: LifeTokens.s16,
                            vertical: LifeTokens.s6,
                          ),
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: item.iconColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(LifeTokens.r12),
                            ),
                            alignment: Alignment.center,
                            child: Icon(item.icon, color: item.iconColor, size: 22),
                          ),
                          title: Text(
                            item.title,
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              item.desc,
                              style: TextStyle(
                                color: skin.textMuted,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: skin.textMuted,
                            size: 20,
                          ),
                          onTap: item.onTap,
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showSkinPicker(BuildContext context, AppSkin activeSkin) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          height: MediaQuery.sizeOf(ctx).height * 0.75,
          decoration: BoxDecoration(
            color: activeSkin.bg0,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(LifeTokens.r28),
            ),
            border: Border.all(color: activeSkin.fg.withValues(alpha: 0.10)),
          ),
          child: Column(
            children: [
              const SizedBox(height: LifeTokens.s12),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: activeSkin.fg.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: LifeTokens.s16),
              Text(
                'Select LifeOS Skin',
                style: TextStyle(
                  color: activeSkin.fg,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: LifeTokens.s8),
              Divider(color: activeSkin.fg.withValues(alpha: 0.08)),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: LifeTokens.s6),
                  itemCount: AppSkinRegistry.allSkins.length,
                  itemBuilder: (context, i) {
                    final candidate = AppSkinRegistry.allSkins[i];
                    final isCurrent = candidate.id == activeSkin.id;
                    // Use activeSkin text colors against activeSkin.bg0 so
                    // light skins never become invisible on dark sheets (or vice versa).
                    return ListTile(
                      leading: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: candidate.bg0,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isCurrent
                                ? activeSkin.accent
                                : activeSkin.fg.withValues(alpha: 0.22),
                            width: isCurrent ? 2.4 : 1.0,
                          ),
                        ),
                        child: Center(
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: candidate.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                      title: Text(
                        candidate.name,
                        style: TextStyle(
                          color: isCurrent ? activeSkin.accent : activeSkin.fg,
                          fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        candidate.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: activeSkin.textMuted,
                          fontSize: 12,
                        ),
                      ),
                      trailing: isCurrent
                          ? Icon(
                              Icons.check_circle_rounded,
                              color: activeSkin.accent,
                            )
                          : null,
                      onTap: () async {
                        await AppSkinManager.setSkin(candidate.id);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
