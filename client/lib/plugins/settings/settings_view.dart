import 'package:flutter/material.dart';
import '../../api_client.dart';
import '../../core/repositories/music_repository.dart';
import '../../core/update/ota_update_service.dart';
import '../../database/preferences_service.dart';
import '../../diagnostics_panel.dart';
import '../../presentation/widgets/common/google_account_sheet.dart';
import '../../theme/app_skin_manager.dart';
import '../../theme/life_tokens.dart';

class SettingsView extends StatefulWidget {
  final dynamic db;
  final ApiClient api;
  const SettingsView({super.key, required this.db, required this.api});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  YtmSyncStatus _googleStatus = const YtmSyncStatus();
  bool _loadingGoogle = true;

  @override
  void initState() {
    super.initState();
    _loadGoogleStatus();
  }

  Future<void> _loadGoogleStatus() async {
    final st = await MusicRepository.instance.getYtmSyncStatus();
    if (!mounted) return;
    setState(() {
      _googleStatus = st;
      _loadingGoogle = false;
    });
  }

  Future<void> _openGoogleAccount() async {
    await GoogleAccountSheet.show(context);
    if (mounted) {
      await _loadGoogleStatus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        PreferencesService.activeProfileRole,
        AppSkinManager.currentSkinNotifier,
      ]),
      builder: (context, _) {
        final skin = context.skin;
        final isChild = PreferencesService.activeProfileRole.value == 'CHILD';
        final connected = _googleStatus.connected && _googleStatus.authValid;
        final expired = _googleStatus.connected && !_googleStatus.authValid;
        final googleColor =
            connected ? skin.green : (expired ? skin.orange : skin.red);

        return Scaffold(
          backgroundColor: skin.bg0,
          appBar: AppBar(
            title: Text(
              'SETTINGS',
              style: TextStyle(
                color: skin.fg,
                fontSize: 13,
                fontWeight: FontWeight.bold,
                letterSpacing: 2,
              ),
            ),
            backgroundColor: skin.bg0,
            elevation: 0,
            centerTitle: true,
          ),
          body: ListView(
            padding: const EdgeInsets.symmetric(
              horizontal: LifeTokens.s16,
              vertical: LifeTokens.s12,
            ),
            children: [
              // Unified Google Account card (powers BOTH YouTube & YouTube Music)
              Container(
                decoration: BoxDecoration(
                  color: isChild ? skin.bg1.withValues(alpha: 0.5) : skin.bg1,
                  borderRadius: BorderRadius.circular(LifeTokens.r16),
                  border: Border.all(
                    color: connected
                        ? skin.green.withValues(alpha: 0.35)
                        : skin.fg.withValues(alpha: 0.08),
                  ),
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: LifeTokens.s16,
                    vertical: LifeTokens.s8,
                  ),
                  leading: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: googleColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(LifeTokens.r12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      isChild
                          ? Icons.lock_rounded
                          : (connected
                              ? Icons.verified_user_rounded
                              : Icons.account_circle_rounded),
                      color: isChild ? skin.textMuted : googleColor,
                      size: 22,
                    ),
                  ),
                  title: Text(
                    isChild
                        ? 'Google Account (LOCKED)'
                        : 'Google Account (YouTube & Music)',
                    style: TextStyle(
                      color: isChild ? skin.textMuted : skin.fg,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    isChild
                        ? 'Managed from parent profile'
                        : (_loadingGoogle
                            ? 'Checking connection status...'
                            : (connected
                                ? '${_googleStatus.accountLabel.isNotEmpty ? _googleStatus.accountLabel : "Connected"} · Active for YouTube & YTM'
                                : (expired
                                    ? 'Session expired — tap to reconnect'
                                    : 'Connect once to unlock YouTube feeds & YTM sync'))),
                    style: TextStyle(
                      color: expired && !isChild ? skin.orange : skin.textMuted,
                      fontSize: 12,
                    ),
                  ),
                  trailing: isChild
                      ? null
                      : Icon(Icons.chevron_right_rounded, color: skin.textMuted),
                  onTap: isChild ? null : _openGoogleAccount,
                ),
              ),
              const SizedBox(height: LifeTokens.s12),

              // OTA Update card
              Container(
                decoration: BoxDecoration(
                  color: isChild ? skin.bg1.withValues(alpha: 0.5) : skin.bg1,
                  borderRadius: BorderRadius.circular(LifeTokens.r16),
                  border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: LifeTokens.s16,
                    vertical: LifeTokens.s4,
                  ),
                  leading: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: (isChild ? skin.textMuted : skin.accent)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(LifeTokens.r12),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      isChild ? Icons.lock_rounded : Icons.system_update_rounded,
                      color: isChild ? skin.textMuted : skin.accent,
                      size: 22,
                    ),
                  ),
                  title: Text(
                    isChild
                        ? 'Check & Install OTA Update (LOCKED)'
                        : 'Check & Install OTA Update',
                    style: TextStyle(
                      color: isChild ? skin.textMuted : skin.fg,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    isChild
                        ? 'Locked for child profile access'
                        : 'Fetch latest build from local host or GitHub',
                    style: TextStyle(color: skin.textMuted, fontSize: 12),
                  ),
                  onTap: isChild
                      ? null
                      : () async {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Checking for system updates...'),
                              duration: Duration(seconds: 2),
                            ),
                          );
                          await OtaUpdateService.instance
                              .checkSilentUpdate(forceRefresh: true);
                        },
                ),
              ),
              const SizedBox(height: LifeTokens.s12),

              if (!isChild) ...[
                Container(
                  height: 260,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: skin.bg1,
                    borderRadius: BorderRadius.circular(LifeTokens.r16),
                    border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
                  ),
                  child: DiagnosticsPanel(db: widget.db, api: widget.api),
                ),
              ] else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: LifeTokens.s24),
                  child: Center(
                    child: Text(
                      'Diagnostics panel restricted under child permissions.',
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
