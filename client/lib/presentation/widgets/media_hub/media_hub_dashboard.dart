import 'package:flutter/material.dart';
import '../../../theme/app_skin_manager.dart';
import '../common/compact_hub_tab_bar.dart';
import 'music_library/music_dashboard_widget.dart';
import 'movie_library/movie_library_dashboard.dart';
import 'youtube_client/youtube_client_dashboard.dart';
import '../../../plugins/gallery/gallery_home_view.dart';

class MediaHubDashboard extends StatefulWidget {
  const MediaHubDashboard({super.key});

  static final ValueNotifier<int> activeTabNotifier = ValueNotifier<int>(0);

  static void switchTab(int index) {
    if (index >= 0 && index < 4) {
      activeTabNotifier.value = index;
    }
  }

  @override
  State<MediaHubDashboard> createState() => _MediaHubDashboardState();
}

class _MediaHubDashboardState extends State<MediaHubDashboard>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 4,
      vsync: this,
      initialIndex: MediaHubDashboard.activeTabNotifier.value.clamp(0, 3),
    );
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) {
        MediaHubDashboard.activeTabNotifier.value = _tabController.index;
      }
    });
    MediaHubDashboard.activeTabNotifier.addListener(_onExternalTabChange);
  }

  void _onExternalTabChange() {
    final target = MediaHubDashboard.activeTabNotifier.value.clamp(0, 3);
    if (_tabController.index != target && mounted) {
      _tabController.animateTo(target);
    }
  }

  @override
  void dispose() {
    MediaHubDashboard.activeTabNotifier.removeListener(_onExternalTabChange);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppSkinManager.currentSkinNotifier,
      builder: (context, _) {
        final skin = context.skin;
        return Scaffold(
          backgroundColor: skin.bg0,
          body: Column(
            children: [
              CompactHubTabBar(
                controller: _tabController,
                hubIcon: Icons.perm_media_rounded,
                hubLabel: 'Media Hub',
                tabs: const [
                  Tab(text: 'Music'),
                  Tab(text: 'Movies'),
                  Tab(text: 'Gallery'),
                  Tab(text: 'YouTube'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  children: [
                    _KeepAliveTab(
                      key: ValueKey('media_music_${skin.id}'),
                      child: const MusicDashboardWidget(),
                    ),
                    _KeepAliveTab(
                      key: ValueKey('media_movies_${skin.id}'),
                      child: const MovieLibraryDashboard(),
                    ),
                    _KeepAliveTab(
                      key: ValueKey('media_gallery_${skin.id}'),
                      child: const GalleryHomeView(),
                    ),
                    _KeepAliveTab(
                      key: ValueKey('media_youtube_${skin.id}'),
                      child: const YoutubeClientDashboard(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _KeepAliveTab extends StatefulWidget {
  const _KeepAliveTab({super.key, required this.child});

  final Widget child;

  @override
  State<_KeepAliveTab> createState() => _KeepAliveTabState();
}

class _KeepAliveTabState extends State<_KeepAliveTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RepaintBoundary(child: widget.child);
  }
}
