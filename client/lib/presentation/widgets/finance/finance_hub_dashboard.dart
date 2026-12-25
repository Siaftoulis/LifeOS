import 'package:flutter/material.dart';
import '../common/compact_hub_tab_bar.dart';
import 'accounting/accounting_view.dart';
import 'banking/banking_dashboard_view.dart';

import '../../../theme/app_skin_manager.dart';

class FinanceHubDashboard extends StatelessWidget {
  const FinanceHubDashboard({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppSkinManager.currentSkinNotifier,
      builder: (context, _) {
        final skin = context.skin;
        return DefaultTabController(
          length: 2,
          child: Scaffold(
            backgroundColor: skin.bg0,
            body: Column(
              children: [
                const CompactHubTabBar(
                  hubIcon: Icons.account_balance_wallet_rounded,
                  hubLabel: 'Finance Hub',
                  tabs: [
                    Tab(text: 'Banking & Ledger'),
                    Tab(text: 'Accounting & Tax'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    children: [
                      KeyedSubtree(
                        key: ValueKey('banking_${skin.id}'),
                        child: const BankingDashboardView(),
                      ),
                      KeyedSubtree(
                        key: ValueKey('accounting_${skin.id}'),
                        child: const AccountingView(),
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
