import 'package:flutter/material.dart';
import '../feature_registry.dart';
import '../database/preferences_service.dart';
import '../theme/app_skin_manager.dart';
import '../theme/life_tokens.dart';

/// Skin-reactive, zero-blur mobile bottom navigation bar with accessible 48px
/// hit targets and semantic tooltips.
class MobileNavigationBar extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final List<FeatureItem> features;

  const MobileNavigationBar({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    required this.features,
  });

  @override
  Widget build(BuildContext context) {
    final mode = PreferencesService.navProfile.value;
    if (mode == 'Swipe' || mode == 'Dial') return const SizedBox.shrink();

    final skin = context.skin;
    final f = features.indexWhere((x) => x.title.contains('Habits'));
    final d = features.indexWhere((x) => x.title.contains('Gallery'));
    final z = features.indexWhere((x) => x.title.contains('Markdown'));
    final s = features.indexWhere((x) => x.title.contains('Settings'));

    final destinations = [
      (idx: f != -1 ? f : 0, icon: Icons.water_rounded, label: 'Habits'),
      (idx: d != -1 ? d : 0, icon: Icons.photo_library_outlined, label: 'Gallery'),
      (idx: z != -1 ? z : 0, icon: Icons.spa_outlined, label: 'Notes'),
      (idx: s != -1 ? s : 0, icon: Icons.settings_outlined, label: 'Settings'),
    ];

    return Material(
      color: skin.bg1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: skin.bg1,
          border: Border(
            top: BorderSide(color: skin.fg.withValues(alpha: 0.08), width: 0.8),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 54,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: destinations.map((dest) {
                final selected = selectedIndex == dest.idx;
                return IconButton(
                  tooltip: dest.label,
                  constraints: const BoxConstraints(
                    minWidth: LifeTokens.m3TouchTarget,
                    minHeight: LifeTokens.m3TouchTarget,
                  ),
                  icon: Icon(
                    dest.icon,
                    color: selected ? skin.accent : skin.textMuted,
                    size: selected ? 25 : 23,
                  ),
                  onPressed: () => onSelected(dest.idx),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
  }
}
