import 'package:flutter/material.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import '../music_library/music_formatters.dart';
import 'youtube_playback_coordinator.dart';
import 'youtube_player_screen.dart';
import 'youtube_revanced_settings.dart';
import 'youtube_shorts_viewer.dart';

/// Full YouTube Channel Page (banner, avatar, handle, subscriber count,
/// Subscribe toggle, Videos / Shorts / Live / Playlists tabs, pagination).
class YoutubeChannelPage extends StatefulWidget {
  const YoutubeChannelPage({
    super.key,
    required this.channelId,
    this.initialTitle = '',
    this.initialAvatar = '',
  });

  final String channelId;
  final String initialTitle;
  final String initialAvatar;

  @override
  State<YoutubeChannelPage> createState() => _YoutubeChannelPageState();
}

class _YoutubeChannelPageState extends State<YoutubeChannelPage> {
  static const _tabs = <({String key, String label})>[
    (key: 'videos', label: 'Videos'),
    (key: 'shorts', label: 'Shorts'),
    (key: 'live', label: 'Live'),
    (key: 'playlists', label: 'Playlists'),
  ];

  final ScrollController _scrollCtrl = ScrollController();
  String _selectedTab = 'videos';
  bool _loading = true;
  bool _loadingMore = false;
  bool _subscribed = false;
  YoutubeChannelPageData? _header;
  List<YoutubeVideo> _items = const [];
  String _continuation = '';

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _loadTab('videos');
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore || _continuation.isEmpty) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 360) {
      _loadMore();
    }
  }

  Future<void> _loadTab(String tab) async {
    setState(() {
      _selectedTab = tab;
      _loading = true;
      _continuation = '';
    });
    final data = await YoutubeRepository.instance
        .fetchChannel(widget.channelId, tab: tab);
    if (!mounted || _selectedTab != tab) return;
    setState(() {
      if (data != null) {
        if (_header == null || data.title.isNotEmpty) {
          _header = data;
          _subscribed = data.isSubscribed;
        }
        _items = data.items;
        _continuation = data.continuation;
      } else {
        _items = const [];
      }
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _continuation.isEmpty) return;
    setState(() => _loadingMore = true);
    final data = await YoutubeRepository.instance.fetchChannel(
      widget.channelId,
      tab: _selectedTab,
      continuation: _continuation,
    );
    if (!mounted) return;
    setState(() {
      if (data != null && data.items.isNotEmpty) {
        final existing = _items.map((e) => e.id).toSet();
        _items = [
          ..._items,
          ...data.items.where((v) => !existing.contains(v.id)),
        ];
        _continuation = data.continuation;
      } else {
        _continuation = '';
      }
      _loadingMore = false;
    });
  }

  Future<void> _toggleSubscribe() async {
    final next = !_subscribed;
    setState(() => _subscribed = next);
    final synced = await YoutubeRepository.instance.performAction(
      next ? 'subscribe' : 'unsubscribe',
      widget.channelId,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            next
                ? (synced ? 'Subscribed' : 'Subscribed (connect Google to sync)')
                : 'Unsubscribed',
          ),
        ),
      );
    }
  }

  void _openVideo(YoutubeVideo v, int index) {
    final source = _items
        .where((it) => !YoutubeRevancedSettings.instance
            .shouldHideVideo(it, context: 'channel'))
        .toList();
    final safeList = source.isNotEmpty ? source : [v];
    final safeIdx = safeList.indexWhere((it) => it.id == v.id);
    final idx = safeIdx >= 0 ? safeIdx : index.clamp(0, safeList.length - 1);
    if (_selectedTab == 'shorts' || v.isShort) {
      Navigator.of(context).push(
        buildYoutubeSlideUpRoute<void>(
          YoutubeShortsViewer(shorts: safeList, initialIndex: idx),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      buildYoutubeSlideUpRoute<void>(
        YoutubePlayerScreen(
          video: v,
          playlist: safeList,
          initialIndex: idx,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final settings = YoutubeRevancedSettings.instance;
    final bg0 = settings.amoledBlack ? Colors.black : skin.bg0;
    final bg1 = settings.amoledBlack ? const Color(0xFF0E0E0E) : skin.bg1;
    final bg2 = settings.amoledBlack ? const Color(0xFF1A1A1A) : skin.bg2;
    final title = (_header?.title.isNotEmpty ?? false)
        ? _header!.title
        : (widget.initialTitle.isNotEmpty ? widget.initialTitle : 'Channel');
    final avatar = (_header?.avatar.isNotEmpty ?? false)
        ? _header!.avatar
        : widget.initialAvatar;
    final banner = _header?.banner ?? '';
    final width = MediaQuery.of(context).size.width;
    final isWide = width >= 720;
    final isShortsTab = _selectedTab == 'shorts';
    final visibleItems = _items
        .where((v) => !settings.shouldHideVideo(v, context: 'channel'))
        .toList();

    return Scaffold(
      backgroundColor: bg0,
      appBar: AppBar(
        backgroundColor: bg0,
        elevation: 0,
        iconTheme: IconThemeData(color: skin.fg),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: skin.fg,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          color: skin.accent,
          onRefresh: () => _loadTab(_selectedTab),
          child: CustomScrollView(
            controller: _scrollCtrl,
            slivers: [
              // Banner + Channel Header
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (banner.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(LifeTokens.r12),
                          child: AspectRatio(
                            aspectRatio: isWide ? 6.0 : 3.8,
                            child: Image.network(
                              banner,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  Container(color: bg2),
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          CircleAvatar(
                            radius: 34,
                            backgroundColor: bg2,
                            backgroundImage: avatar.isNotEmpty
                                ? NetworkImage(
                                    sanitizeMusicThumbnailUrl(avatar,
                                        maxSize: 160))
                                : null,
                            child: avatar.isEmpty
                                ? Text(
                                    title.isNotEmpty
                                        ? title[0].toUpperCase()
                                        : 'C',
                                    style: TextStyle(
                                      color: skin.fg,
                                      fontSize: 22,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  )
                                : null,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: TextStyle(
                                    color: skin.fg,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  [
                                    if ((_header?.handle ?? '').isNotEmpty)
                                      _header!.handle,
                                    if ((_header?.subscribers ?? '').isNotEmpty)
                                      _header!.subscribers,
                                    if ((_header?.videoCount ?? '').isNotEmpty)
                                      _header!.videoCount,
                                  ].join(' · '),
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 12,
                                  ),
                                ),
                                if ((_header?.description ?? '').isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    _header!.description,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: skin.textMuted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: _subscribed ? bg2 : skin.fg,
                              foregroundColor: _subscribed
                                  ? skin.fg
                                  : LifeTokens.contrastOn(skin.fg),
                              shape: const StadiumBorder(),
                            ),
                            onPressed: _toggleSubscribe,
                            icon: Icon(
                              _subscribed
                                  ? Icons.notifications_active_rounded
                                  : Icons.subscriptions_outlined,
                              size: 16,
                            ),
                            label: Text(_subscribed ? 'Subscribed' : 'Subscribe'),
                          ),
                        ],
                      ),
                    ),

                    // Channel Tabs
                    Builder(
                      builder: (context) {
                        final visibleTabs = (settings.hideShorts ||
                                settings.hideShortsOnChannels)
                            ? _tabs.where((t) => t.key != 'shorts').toList()
                            : _tabs;
                        return SizedBox(
                          height: 42,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            itemCount: visibleTabs.length,
                            separatorBuilder: (_, __) => const SizedBox(width: 8),
                            itemBuilder: (context, i) {
                              final t = visibleTabs[i];
                              final sel = _selectedTab == t.key;
                              return ChoiceChip(
                                label: Text(
                                  t.label,
                                  style: TextStyle(
                                    color: sel
                                        ? LifeTokens.contrastOn(skin.accent)
                                        : skin.fg,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12.5,
                                  ),
                                ),
                                selected: sel,
                                selectedColor: skin.accent,
                                backgroundColor: bg1,
                                side: BorderSide(
                                    color: skin.fg.withValues(alpha: 0.08)),
                                onSelected: (_) => _loadTab(t.key),
                              );
                            },
                          ),
                        );
                      },
                    ),
                    Divider(
                      height: 16,
                      color: skin.fg.withValues(alpha: 0.08),
                    ),
                  ],
                ),
              ),

              if (_loading)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(color: skin.accent),
                  ),
                )
              else if (visibleItems.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text(
                      'No $_selectedTab available on this channel',
                      style: TextStyle(color: skin.textMuted, fontSize: 13.5),
                    ),
                  ),
                )
              else if (isShortsTab)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                  sliver: SliverGrid(
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _buildShortCard(visibleItems[i], i, skin),
                      childCount: visibleItems.length,
                    ),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount:
                          width >= 1200 ? 5 : (width >= 900 ? 4 : (width >= 600 ? 3 : 2)),
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 12,
                      childAspectRatio: 0.58,
                    ),
                  ),
                )
              else if (isWide)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                  sliver: SliverGrid(
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _buildGridCard(visibleItems[i], i, skin),
                      childCount: visibleItems.length,
                    ),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount:
                          width >= 1200 ? 4 : (width >= 920 ? 3 : 2),
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 16,
                      childAspectRatio: 1.08,
                    ),
                  ),
                )
              else
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => _buildMobileCard(visibleItems[i], i, skin),
                    childCount: visibleItems.length,
                  ),
                ),

              if (_loadingMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: skin.accent,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShortCard(YoutubeVideo v, int index, AppSkin skin) {
    final s = YoutubeRevancedSettings.instance;
    final bg2 = s.amoledBlack ? const Color(0xFF1A1A1A) : skin.bg2;
    final thumbUrl = v.thumbnail.isNotEmpty
        ? sanitizeMusicThumbnailUrl(v.thumbnail, maxSize: 480)
        : 'https://i.ytimg.com/vi/${v.id}/oar2.jpg';

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openVideo(v, index),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: bg2,
              child: Image.network(
                thumbUrl,
                fit: BoxFit.cover,
                cacheWidth: 320,
                errorBuilder: (_, __, ___) => Image.network(
                  'https://i.ytimg.com/vi/${v.id}/hqdefault.jpg',
                  fit: BoxFit.cover,
                  cacheWidth: 320,
                  errorBuilder: (_, __, ___) => Icon(
                    Icons.bolt_rounded,
                    color: skin.red,
                    size: 32,
                  ),
                ),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0.0, 0.55, 1.0],
                  colors: [
                    Colors.transparent,
                    Colors.transparent,
                    Color(0xDD000000),
                  ],
                ),
              ),
            ),
            if (!s.hideShortsBadge)
              Positioned(
                left: 7,
                top: 7,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: skin.red.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'SHORTS',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    v.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (v.views.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      v.views,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGridCard(YoutubeVideo v, int index, AppSkin skin) {
    final badge = v.live
        ? 'LIVE'
        : (v.duration > 0 ? formatTrackDuration(v.duration.toDouble()) : '');
    final s = YoutubeRevancedSettings.instance;
    final progress = s.getProgressRatio(v.id);
    final barColor = s.seekbarColor(skin.red, skin.accent);

    return InkWell(
      borderRadius: BorderRadius.circular(LifeTokens.r12),
      onTap: () => _openVideo(v, index),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(LifeTokens.r12),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(
                    v.thumbnail.isNotEmpty
                        ? v.thumbnail
                        : 'https://i.ytimg.com/vi/${v.id}/hqdefault.jpg',
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(color: skin.bg2),
                  ),
                  if (badge.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: v.live ? skin.red : Colors.black87,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          badge,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  if (s.showThumbnailProgress && progress > 0.02)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: s.thumbnailProgressHeight,
                        backgroundColor: Colors.white24,
                        valueColor: AlwaysStoppedAnimation<Color>(barColor),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            v.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: skin.fg,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            [
              if (v.views.isNotEmpty) v.views,
              if (v.published.isNotEmpty) v.published,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: skin.textMuted, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileCard(YoutubeVideo v, int index, AppSkin skin) {
    final badge = v.live
        ? 'LIVE'
        : (v.duration > 0 ? formatTrackDuration(v.duration.toDouble()) : '');
    final progress = YoutubeRevancedSettings.instance.getProgressRatio(v.id);

    return InkWell(
      onTap: () => _openVideo(v, index),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 156,
                height: 88,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.network(
                      v.thumbnail.isNotEmpty
                          ? v.thumbnail
                          : 'https://i.ytimg.com/vi/${v.id}/hqdefault.jpg',
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(color: skin.bg2),
                    ),
                    if (badge.isNotEmpty)
                      Positioned(
                        right: 5,
                        bottom: 5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 2),
                          decoration: BoxDecoration(
                            color: v.live ? skin.red : Colors.black87,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            badge,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    if (progress > 0.02)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 3,
                          backgroundColor: Colors.white24,
                          valueColor: AlwaysStoppedAnimation<Color>(skin.red),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    v.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: skin.fg,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    [
                      if (v.views.isNotEmpty) v.views,
                      if (v.published.isNotEmpty) v.published,
                    ].join(' · '),
                    style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
