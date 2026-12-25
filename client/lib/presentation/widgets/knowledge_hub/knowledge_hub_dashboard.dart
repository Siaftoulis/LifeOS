import 'package:flutter/material.dart';
import '../../../theme/app_skin_manager.dart';
import '../common/compact_hub_tab_bar.dart';
import '../book_library/book_library_dashboard.dart';
import '../flashcards/flashcards_dashboard.dart';
import '../knowledge_base/knowledge_base_dashboard.dart';
import '../project_infinity/project_infinity_dashboard.dart';
import '../zen_workspace.dart';

class KnowledgeHubDashboard extends StatelessWidget {
  const KnowledgeHubDashboard({super.key});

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
                const CompactHubTabBar(
                  hubIcon: Icons.menu_book_rounded,
                  hubLabel: 'Knowledge Hub',
                  tabs: [
                    Tab(text: 'Base'),
                    Tab(text: 'Books'),
                    Tab(text: 'Flashcards'),
                    Tab(text: 'Infinity'),
                    Tab(text: 'Zen'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    children: [
                      const KnowledgeBaseDashboard(),
                      const BookLibraryDashboard(),
                      const FlashcardsDashboard(),
                      const ProjectInfinityDashboard(),
                      ZenWorkspace(),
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
