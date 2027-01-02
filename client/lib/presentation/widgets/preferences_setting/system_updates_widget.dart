import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../../../core/update/ota_update_service.dart';
import '../../../theme/everforest_colors.dart';

class SystemUpdatesWidget extends StatefulWidget {
  const SystemUpdatesWidget({super.key});

  @override
  State<SystemUpdatesWidget> createState() => _SystemUpdatesWidgetState();
}

class _SystemUpdatesWidgetState extends State<SystemUpdatesWidget> {
  final OtaUpdateService _ota = OtaUpdateService.instance;
  LifeOSRelease? _latestRelease;
  List<LifeOSRelease> _availableReleases = const [];

  @override
  void initState() {
    super.initState();
    // Manual updates only: updates are only checked when tapping 'Check Now'.
  }

  Future<void> _checkLatest({bool force = false}) async {
    await _ota.checkSilentUpdate(forceRefresh: force);
    final rel = _ota.latestAvailableRelease.value ?? await _ota.fetchLatestRelease(forceRefresh: force);
    final all = await _ota.fetchAvailableReleases();
    if (mounted) {
      setState(() {
        _latestRelease = rel;
        _availableReleases = all;
      });
    }
  }

  Future<void> _triggerInstall() async {
    final ok = await _ota.installUpdate();
    if (!ok && mounted) {
      final msg = _ota.statusMessage.value.trim().isNotEmpty
          ? _ota.statusMessage.value.trim()
          : 'Could not launch installer. Check install permissions and try again.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: EverforestColors.red),
      );
    }
  }

  Future<void> _selectAndPrepareRelease(LifeOSRelease target) async {
    final compat = await _ota.checkCompatibility(target, confirmBackup: false);
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: EverforestColors.bg1,
          title: Text(
            '${compat.direction.toUpperCase()} -> ${target.tagName}',
            style: TextStyle(color: EverforestColors.fg, fontSize: 16, fontWeight: FontWeight.bold),
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'From ${compat.currentVersion} to ${compat.targetVersion}',
                  style: TextStyle(color: EverforestColors.grey, fontSize: 12),
                ),
                if (compat.blockers.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('Blocked:', style: TextStyle(color: EverforestColors.red, fontWeight: FontWeight.bold, fontSize: 12)),
                  for (final b in compat.blockers)
                    Text('• $b', style: TextStyle(color: EverforestColors.red, fontSize: 12)),
                ],
                if (compat.warnings.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('Warnings:', style: TextStyle(color: EverforestColors.yellow, fontWeight: FontWeight.bold, fontSize: 12)),
                  for (final w in compat.warnings)
                    Text('• $w', style: TextStyle(color: EverforestColors.fg, fontSize: 12)),
                ],
                if (compat.recoveryInstructions.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('Recovery:', style: TextStyle(color: EverforestColors.aqua, fontWeight: FontWeight.bold, fontSize: 12)),
                  Text(compat.recoveryInstructions, style: TextStyle(color: EverforestColors.grey, fontSize: 12)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel', style: TextStyle(color: EverforestColors.grey)),
            ),
            if (compat.allowed)
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: compat.direction == 'downgrade' ? EverforestColors.orange : EverforestColors.green,
                  foregroundColor: EverforestColors.bg0,
                ),
                child: Text(compat.direction == 'downgrade' ? 'Download Downgrade' : 'Download Release'),
              ),
          ],
        );
      },
    );

    if (confirmed == true && mounted) {
      final ok = await _ota.downloadReleaseInBackground(target);
      if (!ok && mounted) {
        final msg = _ota.statusMessage.value.trim().isNotEmpty
            ? _ota.statusMessage.value.trim()
            : 'Download failed for ${target.tagName}.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), backgroundColor: EverforestColors.red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: EverforestColors.bg1,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: EverforestColors.bg2),
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: EverforestColors.green.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.system_update_rounded, color: EverforestColors.green, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'System & OTA Updates',
                      style: TextStyle(
                        color: EverforestColors.fg,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Seamless 1-tap in-place updates via Server Cache & GitHub',
                      style: TextStyle(color: EverforestColors.grey, fontSize: 12),
                    ),
                  ],
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _ota.isChecking,
                builder: (context, checking, _) {
                  return OutlinedButton.icon(
                    onPressed: checking
                        ? null
                        : () => _checkLatest(force: true),
                    icon: checking
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: EverforestColors.green),
                          )
                        : Icon(Icons.refresh_rounded, size: 16, color: EverforestColors.green),
                    label: Text(
                      checking ? 'Checking...' : 'Check Now',
                      style: TextStyle(color: EverforestColors.green, fontSize: 12),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: EverforestColors.green),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Current Version Banner
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: EverforestColors.bg0,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: EverforestColors.bg2),
            ),
            child: Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('INSTALLED VERSION', style: TextStyle(color: EverforestColors.grey, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.1)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          _ota.currentVersionTag,
                          style: TextStyle(color: EverforestColors.fg, fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: EverforestColors.bg2,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            'Build #${_ota.currentBuildNumber}',
                            style: TextStyle(color: EverforestColors.grey, fontSize: 11, fontFamily: 'JetBrainsMono'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const Spacer(),
                ValueListenableBuilder<bool>(
                  valueListenable: _ota.isDownloading,
                  builder: (context, downloading, _) {
                    if (downloading) {
                      return ValueListenableBuilder<double>(
                        valueListenable: _ota.downloadProgress,
                        builder: (context, progress, _) {
                          return Row(
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(value: progress > 0 ? progress : null, strokeWidth: 2.5, color: EverforestColors.green),
                              ),
                              const SizedBox(width: 8),
                              Text('${(progress * 100).toInt()}%', style: TextStyle(color: EverforestColors.green, fontSize: 12, fontWeight: FontWeight.bold)),
                            ],
                          );
                        },
                      );
                    }
                    return ValueListenableBuilder<LifeOSRelease?>(
                      valueListenable: _ota.updateReadyRelease,
                      builder: (context, readyRelease, _) {
                        if (readyRelease != null) {
                          return ElevatedButton.icon(
                            onPressed: _triggerInstall,
                            icon: const Icon(Icons.download_done_rounded, size: 16),
                            label: Text('INSTALL ${readyRelease.tagName}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: EverforestColors.green,
                              foregroundColor: EverforestColors.bg0,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            ),
                          );
                        }

                        return Row(
                          children: [
                            Icon(Icons.check_circle_outline_rounded, color: EverforestColors.green, size: 18),
                            SizedBox(width: 6),
                            Text('Up to date', style: TextStyle(color: EverforestColors.green, fontSize: 13, fontWeight: FontWeight.w600)),
                          ],
                        );
                      },
                    );
                  },
                ),
              ],
            ),
          ),
          if (_ota.availableRollbackVersion != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: EverforestColors.bg0,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: EverforestColors.yellow.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Icon(Icons.restore_rounded, color: EverforestColors.yellow, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Rollback backup available: ${_ota.availableRollbackVersion}',
                      style: TextStyle(color: EverforestColors.fg, fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final res = await _ota.rollbackWindowsToPrevious();
                      if (!res.success && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(res.message)),
                        );
                      }
                    },
                    child: Text('Rollback', style: TextStyle(color: EverforestColors.yellow, fontSize: 12, fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
          ],
          if (_availableReleases.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _availableReleases.length > 10 ? 10 : _availableReleases.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, idx) {
                  final rel = _availableReleases[idx];
                  final isNewer = _ota.isNewer(rel);
                  final isCurrent = rel.tagName == _ota.currentVersionTag;
                  final accent = isCurrent
                      ? EverforestColors.grey
                      : (isNewer ? EverforestColors.green : EverforestColors.orange);
                  return OutlinedButton(
                    onPressed: isCurrent ? null : () => _selectAndPrepareRelease(rel),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: accent.withValues(alpha: 0.6)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: Text(
                      () {
                        final ch = rel.channel.toLowerCase();
                        final tagSuffix = (ch.isNotEmpty && ch != 'stable') ? ' · ${ch.toUpperCase()}' : '';
                        return isCurrent
                            ? '${rel.tagName}$tagSuffix (installed)'
                            : '${rel.tagName}$tagSuffix (${isNewer ? "upgrade" : "downgrade"})';
                      }(),
                      style: TextStyle(color: accent, fontSize: 11),
                    ),
                  );
                },
              ),
            ),
          ],
          const SizedBox(height: 20),
          // Latest Release Details Section
          Row(
            children: [
              Icon(Icons.new_releases_outlined, color: EverforestColors.aqua, size: 18),
              SizedBox(width: 8),
              Text(
                'Latest Available Release',
                style: TextStyle(color: EverforestColors.fg, fontSize: 14, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _latestRelease == null
                ? Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: EverforestColors.bg0,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: EverforestColors.bg2),
                    ),
                    child: Center(
                      child: Text(
                        'Tap "Check Now" above to check for updates.',
                        style: TextStyle(color: EverforestColors.grey, fontSize: 12),
                      ),
                    ),
                  )
                : Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: EverforestColors.bg0,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: EverforestColors.bg2),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              _latestRelease!.title,
                              style: TextStyle(
                                color: EverforestColors.fg,
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: EverforestColors.aqua.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                _latestRelease!.tagName,
                                style: TextStyle(color: EverforestColors.aqua, fontSize: 11, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Published: ${_latestRelease!.publishedAt.year}-${_latestRelease!.publishedAt.month.toString().padLeft(2, '0')}-${_latestRelease!.publishedAt.day.toString().padLeft(2, '0')}',
                          style: TextStyle(color: EverforestColors.grey, fontSize: 11),
                        ),
                        const SizedBox(height: 12),
                        Divider(color: EverforestColors.bg2, height: 1),
                        const SizedBox(height: 12),
                        Expanded(
                          child: SingleChildScrollView(
                            child: _latestRelease!.body.trim().isNotEmpty
                                ? MarkdownBody(
                                    data: _latestRelease!.body,
                                    selectable: true,
                                    onTapLink: (text, href, title) {
                                      if (href != null && href.isNotEmpty) {
                                        launchUrlString(href, mode: LaunchMode.externalApplication);
                                      }
                                    },
                                    styleSheet: MarkdownStyleSheet(
                                      p: TextStyle(color: EverforestColors.fg, fontSize: 12.5, height: 1.55),
                                      h1: TextStyle(color: EverforestColors.green, fontSize: 16, fontWeight: FontWeight.bold),
                                      h2: TextStyle(color: EverforestColors.aqua, fontSize: 14, fontWeight: FontWeight.bold),
                                      h3: TextStyle(color: EverforestColors.yellow, fontSize: 13, fontWeight: FontWeight.w600),
                                      h4: TextStyle(color: EverforestColors.fg, fontSize: 12.5, fontWeight: FontWeight.w600),
                                      code: TextStyle(
                                        color: EverforestColors.orange,
                                        backgroundColor: EverforestColors.bg1,
                                        fontFamily: 'monospace',
                                        fontSize: 11.5,
                                      ),
                                      codeblockDecoration: BoxDecoration(
                                        color: EverforestColors.bg1,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(color: EverforestColors.bg2),
                                      ),
                                      blockquote: TextStyle(color: EverforestColors.grey, fontStyle: FontStyle.italic, fontSize: 12),
                                      blockquoteDecoration: BoxDecoration(
                                        border: Border(left: BorderSide(color: EverforestColors.aqua, width: 3)),
                                        color: EverforestColors.bg1.withValues(alpha: 0.5),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      listBullet: TextStyle(color: EverforestColors.aqua, fontSize: 12),
                                      strong: TextStyle(color: EverforestColors.fg, fontWeight: FontWeight.bold),
                                      em: TextStyle(color: EverforestColors.fg, fontStyle: FontStyle.italic),
                                      a: TextStyle(color: EverforestColors.blue, decoration: TextDecoration.underline),
                                      horizontalRuleDecoration: BoxDecoration(
                                        border: Border(top: BorderSide(color: EverforestColors.bg2, width: 1)),
                                      ),
                                    ),
                                  )
                                : Text(
                                    'No detailed changelog provided for this release.',
                                    style: TextStyle(color: EverforestColors.grey, fontSize: 12, fontStyle: FontStyle.italic),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
