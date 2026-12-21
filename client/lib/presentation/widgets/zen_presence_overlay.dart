import 'package:flutter/material.dart';
import '../../core/obsidian/zen_collab_service.dart';

class ZenPresenceOverlay extends StatelessWidget {
  final Map<String, RemotePresence> presences;

  const ZenPresenceOverlay({
    super.key,
    required this.presences,
  });

  @override
  Widget build(BuildContext context) {
    final activeUsers = presences.values.where(
      (p) => DateTime.now().difference(p.lastSeen).inSeconds < 30,
    ).toList();

    if (activeUsers.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white24, width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ...activeUsers.map((presence) {
            final color = _parseColor(presence.colorHex);
            return Padding(
              padding: const EdgeInsets.only(right: 6.0),
              child: Tooltip(
                message: '${presence.userName} editing',
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: color, width: 1.0),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        presence.userName,
                        style: TextStyle(
                          color: color,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Color _parseColor(String hex) {
    try {
      final buffer = StringBuffer();
      if (hex.length == 6 || hex.length == 7) buffer.write('ff');
      buffer.write(hex.replaceFirst('#', ''));
      return Color(int.parse(buffer.toString(), radix: 16));
    } catch (_) {
      return const Color(0xFF7E57C2);
    }
  }
}
