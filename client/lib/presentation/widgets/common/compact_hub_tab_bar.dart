import 'package:flutter/material.dart';
import '../../../theme/app_skin_manager.dart';

/// Minimalist single-row hub tab bar that replaces bloated double-row
/// AppBar + TabBar headers across LifeOS hubs (~44px total content height).
class CompactHubTabBar extends StatelessWidget {
  const CompactHubTabBar({
    super.key,
    required this.tabs,
    this.controller,
    this.accentColor,
    this.hubIcon,
    this.hubLabel,
    this.isScrollable = true,
  });

  final List<Widget> tabs;
  final TabController? controller;
  final Color? accentColor;
  final IconData? hubIcon;
  final String? hubLabel;
  final bool isScrollable;

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final accent = accentColor ?? skin.accent;

    return Material(
      color: skin.bg0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: skin.bg0,
          border: Border(
            bottom: BorderSide(
              color: skin.bg2.withValues(alpha: 0.75),
              width: 0.8,
            ),
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                if (hubIcon != null) ...[
                  Padding(
                    padding: const EdgeInsets.only(left: 14, right: 6),
                    child: Tooltip(
                      message: hubLabel ?? '',
                      child: Icon(
                        hubIcon,
                        size: 17,
                        color: accent.withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 18,
                    color: skin.bg2,
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: TabBar(
                    controller: controller,
                    isScrollable: isScrollable,
                    tabAlignment: isScrollable ? TabAlignment.start : TabAlignment.fill,
                    dividerColor: Colors.transparent,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                    indicatorSize: TabBarIndicatorSize.label,
                    indicator: UnderlineTabIndicator(
                      borderSide: BorderSide(color: accent, width: 2.2),
                      borderRadius: BorderRadius.circular(2),
                      insets: const EdgeInsets.only(bottom: 2),
                    ),
                    labelColor: skin.fg,
                    unselectedLabelColor: skin.textMuted,
                    labelStyle: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.1,
                    ),
                    unselectedLabelStyle: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.1,
                    ),
                    splashBorderRadius: BorderRadius.circular(10),
                    tabs: tabs,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
