import 'package:flutter/material.dart';
import '../../../core/update/ota_update_service.dart';
import '../../../theme/everforest_colors.dart';
import 'release_notes_sheet.dart';

class UpdateReadyBanner extends StatelessWidget {
  const UpdateReadyBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final ota = OtaUpdateService.instance;

    return ValueListenableBuilder<LifeOSRelease?>(
      valueListenable: ota.updateReadyRelease,
      builder: (context, release, _) {
        if (release == null) return const SizedBox.shrink();

        return Positioned(
          bottom: 24,
          left: 20,
          right: 20,
          child: Material(
            elevation: 8,
            borderRadius: BorderRadius.circular(14),
            color: EverforestColors.bg1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: EverforestColors.green.withValues(alpha: 0.5), width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: EverforestColors.green.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.system_update_alt_rounded,
                      color: EverforestColors.green,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => ReleaseNotesSheet.show(context, release),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Text(
                                'Update Ready',
                                style: TextStyle(
                                  color: EverforestColors.fg,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: EverforestColors.green,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  release.tagName,
                                  style: TextStyle(
                                    color: EverforestColors.bg0,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(Icons.info_outline_rounded, size: 14, color: EverforestColors.aqua),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Tap to view notes & changelog',
                            style: TextStyle(
                              color: EverforestColors.grey.withValues(alpha: 0.9),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () async {
                      final ok = await ota.installUpdate();
                      if (!ok && context.mounted) {
                        final msg = ota.statusMessage.value.trim().isNotEmpty
                            ? ota.statusMessage.value.trim()
                            : 'Could not launch installer. Check permissions and retry.';
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(msg), backgroundColor: EverforestColors.red),
                        );
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: EverforestColors.green,
                      foregroundColor: EverforestColors.bg0,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: const Text(
                      'INSTALL',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 0.5),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: Icon(Icons.close_rounded, size: 18, color: EverforestColors.grey),
                    onPressed: () => ota.dismissUpdateNotification(),
                    tooltip: 'Dismiss',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
