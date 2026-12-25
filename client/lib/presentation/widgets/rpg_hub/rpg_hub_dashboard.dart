import 'package:flutter/material.dart';
import '../common/compact_hub_tab_bar.dart';
import 'points/point_star_dashboard.dart';
import 'quests/quest_board.dart';
import 'rpg_player/rpg_dashboard.dart';

import '../../../theme/app_skin_manager.dart';

class RpgHubDashboard extends StatelessWidget {
  const RpgHubDashboard({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppSkinManager.currentSkinNotifier,
      builder: (context, _) {
        final skin = context.skin;
        return DefaultTabController(
          length: 5,
          child: Scaffold(
            backgroundColor: skin.bg0,
            body: Column(
              children: [
                CompactHubTabBar(
                  hubIcon: Icons.military_tech_rounded,
                  hubLabel: 'RPG & Star Economy',
                  accentColor: skin.yellow,
                  tabs: const [
                    Tab(text: 'Profile'),
                    Tab(text: 'Quests'),
                    Tab(text: 'Stars'),
                    Tab(text: 'Rewards'),
                    Tab(text: 'Leaderboard'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    children: [
                      KeyedSubtree(key: ValueKey('rpg_dashboard_${skin.id}'), child: const RpgDashboard()),
                      KeyedSubtree(key: ValueKey('rpg_quests_${skin.id}'), child: const QuestBoard()),
                      KeyedSubtree(key: ValueKey('rpg_points_${skin.id}'), child: const PointStarDashboard()),
                      KeyedSubtree(
                        key: ValueKey('rpg_vouchers_${skin.id}'),
                        child: const SingleChildScrollView(
                          padding: EdgeInsets.all(16),
                          child: VoucherRedeemerPanel(),
                        ),
                      ),
                      KeyedSubtree(
                        key: ValueKey('rpg_ledger_${skin.id}'),
                        child: const SingleChildScrollView(
                          padding: EdgeInsets.all(16),
                          child: Column(
                            children: [
                              LeaderboardList(),
                              SizedBox(height: 20),
                              PointsLedgerPanel(),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
