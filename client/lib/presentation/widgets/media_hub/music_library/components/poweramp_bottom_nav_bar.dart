import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';

/// Compact opaque skin-matched 4-destination bottom navigation bar for Music.
class PowerampBottomNavBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;

  const PowerampBottomNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;

    final destinations = [
      (icon: Icons.grid_view_rounded, tooltip: 'Library Hub'),
      (icon: Icons.equalizer_rounded, tooltip: 'Equalizer & Tone'),
      (icon: Icons.search_rounded, tooltip: 'Search Library'),
      (icon: Icons.menu_rounded, tooltip: 'Music Menu'),
    ];

    return Material(
      color: skin.bg1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: skin.bg1,
          border: Border(
            top: BorderSide(
              color: skin.bg2.withValues(alpha: 0.9),
              width: 0.8,
            ),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 50,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: List.generate(destinations.length, (i) {
                final isSelected = currentIndex == i;
                final d = destinations[i];
                return Expanded(
                  child: InkWell(
                    onTap: () => onTap(i),
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? skin.accent.withValues(alpha: 0.16)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(
                          d.icon,
                          size: isSelected ? 23 : 21,
                          color: isSelected ? skin.accent : skin.textMuted,
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}
