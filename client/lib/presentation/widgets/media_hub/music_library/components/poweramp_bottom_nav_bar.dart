import 'package:flutter/material.dart';
import '../../../../../theme/app_skin_manager.dart';

/// YouTube Music-style labeled 4-destination bottom navigation bar
/// (Home, Explore, Library, EQ). Keeps the historical class name for
/// backwards compatibility with existing imports.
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
    final barBg = skin.isDark ? const Color(0xFF0F0F0F) : skin.bg1;
    final activeColor = skin.isDark ? Colors.white : skin.fg;
    final inactiveColor = skin.isDark ? const Color(0xFFAAAAAA) : skin.textMuted;

    const destinations = [
      (
        icon: Icons.home_outlined,
        activeIcon: Icons.home_filled,
        label: 'Home',
      ),
      (
        icon: Icons.explore_outlined,
        activeIcon: Icons.explore_rounded,
        label: 'Explore',
      ),
      (
        icon: Icons.library_music_outlined,
        activeIcon: Icons.library_music_rounded,
        label: 'Library',
      ),
      (
        icon: Icons.equalizer_outlined,
        activeIcon: Icons.equalizer_rounded,
        label: 'EQ',
      ),
    ];

    return Material(
      color: barBg,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: barBg,
          border: Border(
            top: BorderSide(
              color: skin.isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : skin.bg2,
              width: 0.6,
            ),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 58,
            child: Row(
              children: List.generate(destinations.length, (i) {
                final isSelected = currentIndex == i;
                final d = destinations[i];
                final color = isSelected ? activeColor : inactiveColor;
                return Expanded(
                  child: Semantics(
                    button: true,
                    selected: isSelected,
                    label: d.label,
                    child: InkWell(
                      onTap: () => onTap(i),
                      splashColor: Colors.white.withValues(alpha: 0.08),
                      highlightColor: Colors.transparent,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            isSelected ? d.activeIcon : d.icon,
                            size: 24,
                            color: color,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            d.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: color,
                              fontSize: 10.5,
                              fontWeight:
                                  isSelected ? FontWeight.w600 : FontWeight.w400,
                              letterSpacing: 0.1,
                            ),
                          ),
                        ],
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
