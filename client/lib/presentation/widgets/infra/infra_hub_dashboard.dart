import 'package:flutter/material.dart';
import '../common/compact_hub_tab_bar.dart';
import 'terminal/terminal_logs.dart';
import 'virtual_machine/vm_management_dashboard.dart';
import 'cloud/cloud_backup_dashboard.dart';
import 'darkweb/torrent_dashboard_view.dart';
import '../maps_live_tracking/maps_dashboard_widget.dart';
import '../home_management/smart_home_dashboard.dart';

import '../../../theme/app_skin_manager.dart';

class InfraHubDashboard extends StatelessWidget {
  const InfraHubDashboard({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppSkinManager.currentSkinNotifier,
      builder: (context, _) {
        final skin = context.skin;
        return DefaultTabController(
          length: 6,
          child: Scaffold(
            backgroundColor: skin.bg0,
            body: Column(
              children: [
                const CompactHubTabBar(
                  hubIcon: Icons.dns_rounded,
                  hubLabel: 'Infrastructure Hub',
                  tabs: [
                    Tab(text: 'Monitor'),
                    Tab(text: 'VMs'),
                    Tab(text: 'Backup'),
                    Tab(text: 'Torrents'),
                    Tab(text: 'Maps'),
                    Tab(text: 'Home'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    children: [
                      KeyedSubtree(key: ValueKey('infra_terminal_${skin.id}'), child: const TerminalLogs()),
                      KeyedSubtree(key: ValueKey('infra_vm_${skin.id}'), child: const VMManagementDashboard()),
                      KeyedSubtree(key: ValueKey('infra_cloud_${skin.id}'), child: const CloudBackupDashboard()),
                      KeyedSubtree(key: ValueKey('infra_torrent_${skin.id}'), child: const TorrentDashboardView()),
                      KeyedSubtree(key: ValueKey('infra_maps_${skin.id}'), child: const MapsDashboardWidget()),
                      KeyedSubtree(key: ValueKey('infra_smarthome_${skin.id}'), child: const SmartHomeDashboard()),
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
