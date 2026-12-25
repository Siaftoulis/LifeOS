import 'package:flutter/material.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import '../../common/google_account_sheet.dart';
import '../music_library/music_formatters.dart';
import 'active_session_timer_overlay.dart';
import 'youtube_player_screen.dart';

class YoutubeClientDashboard extends StatefulWidget {
  const YoutubeClientDashboard({super.key});

  @override
  State<YoutubeClientDashboard> createState() => _YoutubeClientDashboardState();
}

class _YoutubeClientDashboardState extends State<YoutubeClientDashboard> {
  static const _tabs = <({String key, String label, IconData icon})>[
    (key: 'home', label: 'Home', icon: Icons.home_rounded),
    (key: 'subscriptions', label: 'Subscriptions', icon: Icons.subscriptions_rounded),
    (key: 'history', label: 'History', icon: Icons.history_rounded),
    (key: 'watch_later', label: 'Watch Later', icon: Icons.watch_later_outlined),
    (key: 'liked', label: 'Liked', icon: Icons.thumb_up_outlined),
    (key: 'downloads', label: 'Downloads', icon: Icons.download_done_rounded),
  ];

  final TextEditingController _searchCtrl = TextEditingController();
  String _selectedTab = 'home';
  String _query = '';
  bool _searching = false;
  bool _searchLoading = false;
  bool _feedLoading = false;
  bool _feedAuthRequired = false;
  String? _feedError;

  List<YoutubeVideo> _searchResults = const [];
  List<YoutubeVideo> _feedItems = const [];
  List<YoutubeChannel> _subscriptions = const [];
  YoutubeAccountStatus _account = const YoutubeAccountStatus();
  YoutubeSession _session = const YoutubeSession(active: false);

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await Future.wait([
      _loadSession(),
      _loadAccountStatus(),
      YoutubeRepository.instance.load(),
    ]);
    if (mounted) {
      await _loadFeed(_selectedTab);
    }
  }

  Future<void> _loadSession() async {
    final s = await YoutubeRepository.instance.sessionStatus();
    if (mounted) setState(() => _session = s);
  }

  Future<void> _loadAccountStatus() async {
    final st = await YoutubeRepository.instance.accountStatus();
    if (mounted) setState(() => _account = st);
  }

  Future<void> _openGoogleAccount() async {
    await GoogleAccountSheet.show(context);
    if (!mounted) return;
    await _loadAccountStatus();
    if (_selectedTab != 'downloads') {
      await _loadFeed(_selectedTab);
    }
  }

  Future<void> _loadFeed(String tab) async {
    setState(() {
      _selectedTab = tab;
      _feedError = null;
      _feedAuthRequired = false;
    });
    if (tab == 'downloads') {
      await YoutubeRepository.instance.load();
      return;
    }
    setState(() => _feedLoading = true);

    final res = await YoutubeRepository.instance.fetchFeed(tab);
    List<YoutubeChannel> channels = _subscriptions;
    if (tab == 'subscriptions' && !res.authRequired) {
      channels = await YoutubeRepository.instance.fetchSubscriptions();
    }
    if (!mounted || _selectedTab != tab) return;
    setState(() {
      _feedItems = res.items;
      _subscriptions = channels;
      _feedAuthRequired = res.authRequired;
      _feedError = res.authRequired ? null : res.error;
      _feedLoading = false;
    });
  }

  Future<void> _search(String q) async {
    final trimmed = q.trim();
    setState(() {
      _query = q;
      _searching = trimmed.isNotEmpty;
      _searchLoading = trimmed.isNotEmpty;
    });
    if (trimmed.isEmpty) {
      setState(() => _searchResults = const []);
      return;
    }
    final results = await YoutubeRepository.instance.search(trimmed);
    if (mounted && _query == q) {
      setState(() {
        _searchResults = results;
        _searchLoading = false;
      });
    }
  }

  Future<void> _play(
    YoutubeVideo v, {
    List<YoutubeVideo>? playlist,
    int initialIndex = 0,
  }) async {
    final session = await YoutubeRepository.instance.sessionStart();
    if (!mounted) return;
    setState(() => _session = session);

    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => YoutubePlayerScreen(
        video: v,
        playlist: playlist,
        initialIndex: initialIndex,
      ),
    ));
    if (!mounted) return;

    final ended = await YoutubeRepository.instance.sessionStop();
    await PointsRepository.instance.refresh();
    if (!mounted) return;
    setState(() => _session = const YoutubeSession(active: false));

    if (ended.status == 'session_ended' && ended.pointsDeducted > 0) {
      final balance = PointsRepository.instance.balance.value;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          'Watched ${ended.elapsedMinutes} min — -${ended.pointsDeducted} PTS. '
          'Balance: ${balance.points} pts (${balance.stars}★)',
        ),
      ));
    }
  }

  void _download(YoutubeVideo v) {
    YoutubeRepository.instance.download(v.id);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Downloading "${v.title}"...')),
    );
  }

  String _fmtDuration(int seconds, bool live) {
    if (live) return 'LIVE';
    if (seconds <= 0) return '';
    return formatTrackDuration(seconds.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final accountActive = _account.connected && _account.authValid;
    final accountExpired = _account.connected && !_account.authValid;

    return Scaffold(
      backgroundColor: skin.bg0,
      body: Column(
        children: [
          // Compact single-row search + account + points header (no redundant AppBar!)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              LifeTokens.s12,
              LifeTokens.s8,
              LifeTokens.s12,
              LifeTokens.s4,
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: _search,
                    textInputAction: TextInputAction.search,
                    onSubmitted: _search,
                    style: TextStyle(color: skin.fg, fontSize: 14),
                    decoration: InputDecoration(
                      hintText: 'Search YouTube...',
                      hintStyle: TextStyle(color: skin.textMuted, fontSize: 13.5),
                      prefixIcon: Icon(Icons.search_rounded, color: skin.red, size: 20),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: Icon(Icons.clear_rounded, color: skin.textMuted, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                _search('');
                              },
                            ),
                      filled: true,
                      fillColor: skin.bg1,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(LifeTokens.r12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: LifeTokens.s8),
                ValueListenableBuilder<PointsBalance>(
                  valueListenable: PointsRepository.instance.balance,
                  builder: (context, balance, _) {
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: skin.bg1,
                        borderRadius: BorderRadius.circular(LifeTokens.r12),
                        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.star_rounded, color: skin.yellow, size: 16),
                          const SizedBox(width: 4),
                          Text(
                            '${balance.points}',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(width: LifeTokens.s4),
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    IconButton(
                      tooltip: accountActive
                          ? 'Google Account (${_account.accountLabel})'
                          : 'Connect Google Account',
                      icon: Icon(
                        accountActive
                            ? Icons.account_circle_rounded
                            : Icons.account_circle_outlined,
                        color: accountActive
                            ? skin.fg
                            : (accountExpired ? skin.orange : skin.textMuted),
                        size: 24,
                      ),
                      onPressed: _openGoogleAccount,
                    ),
                    if (accountActive || accountExpired)
                      Positioned(
                        right: 9,
                        top: 9,
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: accountActive ? skin.green : skin.orange,
                            shape: BoxShape.circle,
                            border: Border.all(color: skin.bg0, width: 1.5),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // Active watch session timer
          if (_session.active && _session.started != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: ActiveSessionTimerOverlay(
                startedAt: _session.started!,
                estCost: _session.estCost,
              ),
            ),

          // Feed filter chip strip (hidden during active search)
          if (!_searching)
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: LifeTokens.s12,
                  vertical: 4,
                ),
                itemCount: _tabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, i) {
                  final t = _tabs[i];
                  final selected = _selectedTab == t.key;
                  final fg = selected
                      ? LifeTokens.contrastOn(skin.accent)
                      : skin.fg;
                  return InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => _loadFeed(t.key),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        color: selected ? skin.accent : skin.bg1,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: selected
                              ? skin.accent
                              : skin.fg.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(t.icon, size: 15, color: fg),
                          const SizedBox(width: 5),
                          Text(
                            t.label,
                            style: TextStyle(
                              color: fg,
                              fontSize: 12,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),

          Expanded(
            child: _searching
                ? _buildSearchResults(skin)
                : (_selectedTab == 'downloads'
                    ? _buildDownloads(skin)
                    : _buildFeedBody(skin)),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchResults(AppSkin skin) {
    if (_searchLoading) {
      return Center(child: CircularProgressIndicator(color: skin.accent));
    }
    if (_searchResults.isEmpty) {
      return Center(
        child: Text(
          'No results for "$_query"',
          style: TextStyle(color: skin.textMuted, fontSize: 14),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
        LifeTokens.s12,
        LifeTokens.s8,
        LifeTokens.s12,
        LifeTokens.s24,
      ),
      itemCount: _searchResults.length,
      itemBuilder: (context, i) => _buildVideoCard(
        _searchResults[i],
        skin,
        playlist: _searchResults,
        index: i,
      ),
    );
  }

  Widget _buildFeedBody(AppSkin skin) {
    if (_feedLoading) {
      return Center(child: CircularProgressIndicator(color: skin.accent));
    }
    if (_feedAuthRequired) {
      return _buildConnectPrompt(skin);
    }
    if (_feedError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(LifeTokens.s24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded, color: skin.textMuted, size: 42),
              const SizedBox(height: LifeTokens.s8),
              Text(
                _feedError!,
                textAlign: TextAlign.center,
                style: TextStyle(color: skin.textMuted, fontSize: 13),
              ),
              const SizedBox(height: LifeTokens.s12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: skin.accent,
                  foregroundColor: LifeTokens.contrastOn(skin.accent),
                ),
                onPressed: () => _loadFeed(_selectedTab),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (_feedItems.isEmpty && _subscriptions.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_display_outlined, color: skin.textMuted, size: 44),
            const SizedBox(height: LifeTokens.s8),
            Text(
              'No videos yet — search above or pull to refresh',
              style: TextStyle(color: skin.textMuted, fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: skin.accent,
      onRefresh: () => _loadFeed(_selectedTab),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          LifeTokens.s12,
          LifeTokens.s8,
          LifeTokens.s12,
          LifeTokens.s24,
        ),
        children: [
          if (_selectedTab == 'subscriptions' && _subscriptions.isNotEmpty) ...[
            SizedBox(
              height: 82,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _subscriptions.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (context, i) {
                  final ch = _subscriptions[i];
                  return SizedBox(
                    width: 62,
                    child: Column(
                      children: [
                        CircleAvatar(
                          radius: 24,
                          backgroundColor: skin.bg2,
                          backgroundImage: ch.thumbnail.isNotEmpty
                              ? NetworkImage(sanitizeMusicThumbnailUrl(ch.thumbnail, maxSize: 96))
                              : null,
                          child: ch.thumbnail.isEmpty
                              ? Text(
                                  ch.title.isNotEmpty ? ch.title[0] : 'Y',
                                  style: TextStyle(
                                    color: skin.fg,
                                    fontWeight: FontWeight.bold,
                                  ),
                                )
                              : null,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          ch.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: skin.fg, fontSize: 10.5),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: LifeTokens.s8),
          ],
          for (var i = 0; i < _feedItems.length; i++)
            _buildVideoCard(
              _feedItems[i],
              skin,
              playlist: _feedItems,
              index: i,
            ),
        ],
      ),
    );
  }

  Widget _buildConnectPrompt(AppSkin skin) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(LifeTokens.s24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          padding: const EdgeInsets.all(LifeTokens.s20),
          decoration: BoxDecoration(
            color: skin.bg1,
            borderRadius: BorderRadius.circular(LifeTokens.r16),
            border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: skin.red.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(Icons.account_circle_rounded, color: skin.red, size: 30),
              ),
              const SizedBox(height: LifeTokens.s12),
              Text(
                'Connect Your Google Account',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: LifeTokens.s8),
              Text(
                'One sign-in in LifeOS Settings unlocks your Subscriptions, History, Watch Later, and Liked Videos here — and shares the same session with YouTube Music.',
                textAlign: TextAlign.center,
                style: TextStyle(color: skin.textMuted, fontSize: 12.5),
              ),
              const SizedBox(height: LifeTokens.s16),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: skin.accent,
                  foregroundColor: LifeTokens.contrastOn(skin.accent),
                ),
                onPressed: _openGoogleAccount,
                icon: const Icon(Icons.link_rounded, size: 18),
                label: const Text('Connect Google Account'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVideoCard(
    YoutubeVideo v,
    AppSkin skin, {
    List<YoutubeVideo>? playlist,
    int index = 0,
  }) {
    final badge = _fmtDuration(v.duration, v.live);
    final metaParts = <String>[
      if (v.uploader.isNotEmpty) v.uploader,
      if (v.views.isNotEmpty) v.views,
      if (v.published.isNotEmpty) v.published,
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: LifeTokens.s12),
      child: InkWell(
        borderRadius: BorderRadius.circular(LifeTokens.r12),
        onTap: () => _play(v, playlist: playlist, initialIndex: index),
        child: Container(
          decoration: BoxDecoration(
            color: skin.bg1,
            borderRadius: BorderRadius.circular(LifeTokens.r12),
            border: Border.all(color: skin.fg.withValues(alpha: 0.06)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 16:9 thumbnail with duration/LIVE badge
              SizedBox(
                width: 148,
                height: 84,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _thumbnail(v.thumbnail, v.id, skin),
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
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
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
                      const SizedBox(height: 4),
                      if (metaParts.isNotEmpty)
                        Text(
                          metaParts.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: skin.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              PopupMenuButton<String>(
                icon: Icon(Icons.more_vert_rounded, color: skin.textMuted, size: 20),
                color: skin.bg2,
                onSelected: (action) {
                  if (action == 'play') {
                    _play(v, playlist: playlist, initialIndex: index);
                  }
                  if (action == 'download') _download(v);
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'play',
                    child: Text('Play', style: TextStyle(color: skin.fg)),
                  ),
                  PopupMenuItem(
                    value: 'download',
                    child: Text('Download', style: TextStyle(color: skin.fg)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDownloads(AppSkin skin) {
    return ValueListenableBuilder<List<YoutubeVideo>>(
      valueListenable: YoutubeRepository.instance.videos,
      builder: (context, videos, _) {
        if (videos.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.download_for_offline_outlined,
                    color: skin.textMuted, size: 44),
                const SizedBox(height: LifeTokens.s8),
                Text(
                  'No downloaded videos yet',
                  style: TextStyle(color: skin.textMuted, fontSize: 13.5),
                ),
              ],
            ),
          );
        }
        return RefreshIndicator(
          color: skin.accent,
          onRefresh: () => YoutubeRepository.instance.load(),
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(
              LifeTokens.s12,
              LifeTokens.s8,
              LifeTokens.s12,
              LifeTokens.s24,
            ),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = videos[index];
              final thumb = video.thumbnail.isNotEmpty
                  ? video.thumbnail
                  : (video.id.length == 11
                      ? 'https://i.ytimg.com/vi/${video.id}/hqdefault.jpg'
                      : '');
              return _buildVideoCard(
                YoutubeVideo(
                  id: video.id,
                  title: video.title,
                  size: video.size,
                  uploader: video.size.isNotEmpty ? 'Saved · ${video.size}' : 'Saved offline',
                  thumbnail: thumb,
                  duration: video.duration,
                  live: video.live,
                ),
                skin,
                playlist: videos,
                index: index,
              );
            },
          ),
        );
      },
    );
  }

  Widget _thumbnail(String url, String id, AppSkin skin) {
    final effective = url.isNotEmpty
        ? sanitizeMusicThumbnailUrl(url, maxSize: 320)
        : (id.length == 11
            ? 'https://i.ytimg.com/vi/$id/hqdefault.jpg'
            : '');
    if (effective.isEmpty) {
      return Container(
        color: skin.bg2,
        alignment: Alignment.center,
        child: Icon(Icons.play_arrow_rounded, color: skin.red, size: 30),
      );
    }
    return Image.network(
      effective,
      fit: BoxFit.cover,
      cacheWidth: 320,
      cacheHeight: 180,
      errorBuilder: (_, __, ___) => Container(
        color: skin.bg2,
        alignment: Alignment.center,
        child: Icon(Icons.play_arrow_rounded, color: skin.red, size: 30),
      ),
    );
  }
}