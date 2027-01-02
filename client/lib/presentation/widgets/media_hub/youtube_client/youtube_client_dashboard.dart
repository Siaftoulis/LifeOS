import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import '../../common/google_account_sheet.dart';
import '../music_library/music_formatters.dart';
import 'active_session_timer_overlay.dart';
import 'youtube_channel_page.dart';
import 'youtube_playback_coordinator.dart';
import 'youtube_player_controller_adapter.dart';
import 'youtube_player_screen.dart';
import 'youtube_revanced_settings.dart';
import 'youtube_shorts_viewer.dart';

/// 100% Authentic YouTube + YouTube ReVanced Dashboard infused with LifeOS
/// skin theming, Focus Session points chip, and Server Vault downloads.
class YoutubeClientDashboard extends StatefulWidget {
  const YoutubeClientDashboard({super.key});

  @override
  State<YoutubeClientDashboard> createState() => _YoutubeClientDashboardState();
}

class _YoutubeClientDashboardState extends State<YoutubeClientDashboard> {
  static const _fallbackTopics = <String>[
    'All',
    'Music',
    'Gaming',
    'Tech',
    'Live',
    'Podcasts',
    'Science',
  ];

  static const _searchFilters = <({String key, String label})>[
    (key: 'all', label: 'All'),
    (key: 'videos', label: 'Videos'),
    (key: 'live', label: 'Live'),
    (key: 'today', label: 'Today'),
    (key: 'week', label: 'This week'),
  ];

  static const _librarySubTabs = <({String key, String label, IconData icon})>[
    (key: 'history', label: 'History', icon: Icons.history_rounded),
    (key: 'watch_later', label: 'Watch Later', icon: Icons.watch_later_outlined),
    (key: 'liked', label: 'Liked', icon: Icons.thumb_up_outlined),
    (key: 'downloads', label: 'Downloads', icon: Icons.download_done_rounded),
  ];

  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scrollCtrl = ScrollController();

  // Primary YouTube destinations: 0 = Home, 1 = Subscriptions, 2 = You (Library)
  int _navIndex = 0;
  String _librarySubTab = 'history';
  String _activeTopic = 'All';

  // Search + live autocomplete state
  bool _searchMode = false;
  String _submittedQuery = '';
  String _searchFilter = 'all';
  bool _searchLoading = false;
  List<String> _suggestions = const [];
  List<YoutubeVideo> _searchResults = const [];
  Timer? _suggestDebounce;

  // Feed + pagination + chips state
  bool _feedLoading = false;
  bool _loadingMore = false;
  bool _feedAuthRequired = false;
  String? _feedError;
  List<YoutubeVideo> _feedItems = const [];
  List<YoutubeVideo> _feedShorts = const [];
  String _feedContinuation = '';
  List<YoutubeFeedChip> _homeChips = const [];
  List<YoutubeChannel> _subscriptions = const [];
  YoutubeAccountStatus _account = const YoutubeAccountStatus();

  // Optional LifeOS Watch Session timer (LifeOS signature integration)
  YoutubeSession _watchSession = const YoutubeSession(active: false);

  String get _currentFeedKey {
    if (_navIndex == 0) return 'home';
    if (_navIndex == 1) return 'subscriptions';
    return _librarySubTab;
  }

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _searchFocus.addListener(() {
      if (mounted) setState(() {});
    });
    _bootstrap();
  }

  @override
  void dispose() {
    _suggestDebounce?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_searchMode || _loadingMore || _feedContinuation.isEmpty) return;
    if (_currentFeedKey == 'downloads') return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 420) {
      unawaited(_loadMoreFeed());
    }
  }

  Future<void> _bootstrap() async {
    await YoutubeRevancedSettings.instance.ensureLoaded();
    final s = YoutubeRevancedSettings.instance;
    if (mounted) {
      var initialNav = 0;
      var initialLib = _librarySubTab;
      if (s.rememberLastTab) {
        initialNav = s.lastVisitedTabIndex.clamp(0, 2);
      } else {
        switch (s.startPage) {
          case 'subscriptions':
            initialNav = 1;
            break;
          case 'you':
            initialNav = 2;
            break;
          case 'downloads':
            initialNav = 2;
            initialLib = 'downloads';
            break;
          default:
            initialNav = 0;
        }
      }
      if (initialNav == 1 && s.hideSubscriptionsNavTab) initialNav = 0;
      if (initialNav == 2 && s.hideYouNavTab && initialLib != 'downloads') {
        initialNav = 0;
      }
      setState(() {
        _navIndex = initialNav;
        _librarySubTab = initialLib;
        _searchFilter = s.defaultSearchFilter;
      });
    }
    await Future.wait([
      _loadAccountStatus(),
      _loadSessionStatus(),
      YoutubeRepository.instance.load(),
    ]);
    if (mounted) {
      await _loadFeed(_currentFeedKey);
    }
  }

  Future<void> _loadAccountStatus() async {
    final st = await YoutubeRepository.instance.accountStatus();
    if (mounted) setState(() => _account = st);
  }

  Future<void> _loadSessionStatus() async {
    final s = await YoutubeRepository.instance.sessionStatus();
    if (mounted) setState(() => _watchSession = s);
  }

  Future<void> _toggleWatchSession() async {
    if (_watchSession.active) {
      final ended = await YoutubeRepository.instance.sessionStop();
      if (!mounted) return;
      setState(() => _watchSession = const YoutubeSession(active: false));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Session ended (${ended.elapsedMinutes}m · -${ended.pointsDeducted} PTS · Balance: ${ended.newBalance})',
          ),
        ),
      );
    } else {
      final started = await YoutubeRepository.instance.sessionStart();
      if (!mounted) return;
      setState(() => _watchSession = started);
    }
  }

  Future<void> _openGoogleAccount() async {
    await GoogleAccountSheet.show(context);
    if (!mounted) return;
    await _loadAccountStatus();
    if (_currentFeedKey != 'downloads') {
      await _loadFeed(_currentFeedKey);
    }
  }

  Future<void> _loadFeed(
    String tab, {
    String? chipToken,
    String topicLabel = 'All',
  }) async {
    setState(() {
      _feedError = null;
      _feedAuthRequired = false;
      _feedContinuation = '';
      if (tab == 'home') _activeTopic = topicLabel;
    });
    if (tab == 'downloads') {
      setState(() {
        _feedItems = const [];
        _feedShorts = const [];
        _feedLoading = false;
      });
      await YoutubeRepository.instance.load();
      return;
    }
    setState(() => _feedLoading = true);

    final res = await YoutubeRepository.instance
        .fetchFeed(tab, continuation: chipToken);
    List<YoutubeChannel> channels = _subscriptions;
    if (tab == 'subscriptions' && !res.authRequired) {
      channels = await YoutubeRepository.instance.fetchSubscriptions();
    }
    if (!mounted || _currentFeedKey != tab) return;

    final regular = <YoutubeVideo>[];
    final shorts = <YoutubeVideo>[];
    final seenShortIds = <String>{};
    for (final v in res.items) {
      if (v.isShort) {
        if (seenShortIds.add(v.id)) shorts.add(v);
      } else {
        regular.add(v);
      }
    }
    for (final sh in res.shorts) {
      if (seenShortIds.add(sh.id)) shorts.add(sh);
    }

    setState(() {
      _feedItems = regular;
      _feedShorts = shorts;
      _feedContinuation = res.continuation;
      if (tab == 'home' && chipToken == null && res.chips.isNotEmpty) {
        final sanitized = res.chips
            .where((c) => c.label == 'All' || c.token.isNotEmpty)
            .toList();
        if (sanitized.isNotEmpty) {
          _homeChips = sanitized;
        }
      }
      _subscriptions = channels;
      _feedAuthRequired = res.authRequired;
      _feedError = res.authRequired ? null : res.error;
      _feedLoading = false;
    });
  }

  Future<void> _loadMoreFeed() async {
    if (_loadingMore || _feedContinuation.isEmpty) return;
    final tab = _currentFeedKey;
    setState(() => _loadingMore = true);
    final res = await YoutubeRepository.instance
        .fetchFeed(tab, continuation: _feedContinuation);
    if (!mounted || _currentFeedKey != tab) return;
    setState(() {
      if (res.items.isNotEmpty || res.shorts.isNotEmpty) {
        final existingItems = _feedItems.map((e) => e.id).toSet();
        final existingShorts = _feedShorts.map((e) => e.id).toSet();
        final newRegular = <YoutubeVideo>[];
        final newShorts = <YoutubeVideo>[];
        for (final v in res.items) {
          if (v.isShort) {
            if (existingShorts.add(v.id)) newShorts.add(v);
          } else {
            if (existingItems.add(v.id)) newRegular.add(v);
          }
        }
        for (final sh in res.shorts) {
          if (existingShorts.add(sh.id)) newShorts.add(sh);
        }
        _feedItems = [..._feedItems, ...newRegular];
        _feedShorts = [..._feedShorts, ...newShorts];
        _feedContinuation = res.continuation;
      } else {
        _feedContinuation = '';
      }
      _loadingMore = false;
    });
  }

  void _onTopicTap(String label, {String? token}) {
    if (label == 'All') {
      unawaited(_loadFeed('home', topicLabel: 'All'));
      return;
    }
    if (token != null && token.isNotEmpty) {
      unawaited(_loadFeed('home', chipToken: token, topicLabel: label));
      return;
    }
    // Fallback topic chip queries YouTube live for instant topic browsing
    setState(() {
      _activeTopic = label;
      _feedLoading = true;
      _feedError = null;
      _feedContinuation = '';
      _feedShorts = const [];
    });
    YoutubeRepository.instance
        .search(label, filter: label.toLowerCase() == 'live' ? 'live' : 'videos')
        .then((items) {
      if (!mounted || _activeTopic != label) return;
      final regular = items.where((v) => !v.isShort).toList();
      final shorts = items.where((v) => v.isShort).toList();
      setState(() {
        _feedItems = regular;
        _feedShorts = shorts;
        _feedLoading = false;
      });
    });
  }

  void _onSearchTextChanged(String raw) {
    final q = raw.trim();
    _suggestDebounce?.cancel();
    if (q.isEmpty) {
      setState(() {
        _suggestions = const [];
        _submittedQuery = '';
        _searchResults = const [];
      });
      return;
    }
    _suggestDebounce = Timer(const Duration(milliseconds: 220), () async {
      final list = await YoutubeRepository.instance.fetchSuggestions(q);
      if (mounted && _searchCtrl.text.trim() == q) {
        setState(() => _suggestions = list);
      }
    });
  }

  Future<void> _submitSearch(String raw, {String? filter}) async {
    final q = raw.trim();
    if (q.isEmpty) return;
    _suggestDebounce?.cancel();
    _searchFocus.unfocus();
    final activeFilter = filter ?? _searchFilter;
    YoutubeRevancedSettings.instance.recordSearchQuery(q);
    setState(() {
      _searchCtrl.text = q;
      _searchMode = true;
      _submittedQuery = q;
      _searchFilter = activeFilter;
      _suggestions = const [];
      _searchLoading = true;
    });
    final results =
        await YoutubeRepository.instance.search(q, filter: activeFilter);
    if (mounted && _submittedQuery == q && _searchFilter == activeFilter) {
      setState(() {
        _searchResults = results;
        _searchLoading = false;
      });
    }
  }

  void _exitSearch() {
    _suggestDebounce?.cancel();
    _searchFocus.unfocus();
    _searchCtrl.clear();
    setState(() {
      _searchMode = false;
      _submittedQuery = '';
      _suggestions = const [];
      _searchResults = const [];
      _searchFilter = YoutubeRevancedSettings.instance.defaultSearchFilter;
    });
  }

  Future<void> _play(
    YoutubeVideo v, {
    List<YoutubeVideo>? playlist,
    int initialIndex = 0,
  }) async {
    if (!mounted) return;
    if (v.isShort && !YoutubeRevancedSettings.instance.hideShorts) {
      final shortsList = (playlist != null && playlist.every((it) => it.isShort))
          ? playlist
          : [v];
      final idx = shortsList.indexWhere((it) => it.id == v.id);
      await _openShorts(shortsList, idx >= 0 ? idx : 0);
      return;
    }
    await Navigator.of(context).push(
      buildYoutubeSlideUpRoute<void>(
        YoutubePlayerScreen(
          video: v,
          playlist: playlist,
          initialIndex: initialIndex,
        ),
      ),
    );
    if (mounted) setState(() {}); // Refresh watch progress bars
  }

  Future<void> _openShorts(List<YoutubeVideo> shorts, int initialIndex) async {
    if (!mounted || shorts.isEmpty) return;
    await Navigator.of(context).push(
      buildYoutubeSlideUpRoute<void>(
        YoutubeShortsViewer(
          shorts: shorts,
          initialIndex: initialIndex,
        ),
      ),
    );
    if (mounted) setState(() {}); // Refresh watch progress & Shorts toggle state
  }

  Future<void> _expandMinimizedPlayer() async {
    final session = YoutubePlaybackCoordinator.instance.takeMinimized();
    if (session == null || !mounted) return;
    await Navigator.of(context).push(
      buildYoutubeSlideUpRoute<void>(
        YoutubePlayerScreen(
          video: session.currentVideo,
          playlist: session.queue,
          initialIndex: session.currentIndex,
          resumeSession: session,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  void _openChannel(String channelId, String title, String avatar) {
    if (channelId.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => YoutubeChannelPage(
        channelId: channelId,
        initialTitle: title,
        initialAvatar: avatar,
      ),
    ));
  }

  void _download(YoutubeVideo v, {bool audioOnly = false}) {
    YoutubeRepository.instance.download(v.id, audioOnly: audioOnly);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          audioOnly
              ? 'Downloading audio for "${v.title}"...'
              : 'Downloading "${v.title}"...',
        ),
      ),
    );
  }

  Color _surfaceBg0(AppSkin skin) =>
      YoutubeRevancedSettings.instance.amoledBlack ? Colors.black : skin.bg0;

  Color _surfaceBg1(AppSkin skin) =>
      YoutubeRevancedSettings.instance.amoledBlack
          ? const Color(0xFF0E0E0E)
          : skin.bg1;

  Color _surfaceBg2(AppSkin skin) =>
      YoutubeRevancedSettings.instance.amoledBlack
          ? const Color(0xFF1A1A1A)
          : skin.bg2;

  static Color _avatarFallbackColor(String seed) {
    const palette = <Color>[
      Color(0xFFD32F2F),
      Color(0xFF7B1FA2),
      Color(0xFF1976D2),
      Color(0xFF00796B),
      Color(0xFF388E3C),
      Color(0xFFF57C00),
      Color(0xFF5D4037),
      Color(0xFF455A64),
    ];
    if (seed.isEmpty) return palette[0];
    var h = 0;
    for (final c in seed.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return palette[h % palette.length];
  }

  void _showVideoMenu(
    YoutubeVideo v,
    AppSkin skin, {
    List<YoutubeVideo>? playlist,
    int index = 0,
  }) {
    final settings = YoutubeRevancedSettings.instance;
    final saved = settings.isInWatchLater(v.id);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _surfaceBg1(skin),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                v.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Divider(color: skin.fg.withValues(alpha: 0.08)),
            ListTile(
              dense: true,
              leading: Icon(Icons.play_arrow_rounded, color: skin.accent),
              title: Text('Play video', style: TextStyle(color: skin.fg)),
              onTap: () {
                Navigator.pop(ctx);
                unawaited(_play(v, playlist: playlist, initialIndex: index));
              },
            ),
            ListTile(
              dense: true,
              leading: Icon(
                saved
                    ? Icons.playlist_add_check_rounded
                    : Icons.watch_later_outlined,
                color: saved ? skin.accent : skin.fg,
              ),
              title: Text(
                saved ? 'Remove from Watch Later' : 'Save to Watch Later',
                style: TextStyle(color: skin.fg),
              ),
              onTap: () {
                Navigator.pop(ctx);
                final added = settings.toggleWatchLater(v);
                unawaited(YoutubeRepository.instance.performAction(
                  added ? 'watch_later_add' : 'watch_later_remove',
                  v.id,
                ));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    duration: const Duration(seconds: 2),
                    content: Text(added
                        ? 'Saved to Watch Later'
                        : 'Removed from Watch Later'),
                  ),
                );
              },
            ),
            if (v.channelId.isNotEmpty)
              ListTile(
                dense: true,
                leading: Icon(Icons.account_box_outlined, color: skin.fg),
                title: Text('Go to channel (${v.uploader})',
                    style: TextStyle(color: skin.fg)),
                onTap: () {
                  Navigator.pop(ctx);
                  _openChannel(v.channelId, v.uploader, v.channelAvatar);
                },
              ),
            ListTile(
              dense: true,
              leading: Icon(Icons.download_rounded, color: skin.fg),
              title: Text('Download Video (MP4)',
                  style: TextStyle(color: skin.fg)),
              onTap: () {
                Navigator.pop(ctx);
                _download(v, audioOnly: false);
              },
            ),
            ListTile(
              dense: true,
              leading: Icon(Icons.audiotrack_rounded, color: skin.aqua),
              title: Text('Download Audio Only (M4A)',
                  style: TextStyle(color: skin.fg)),
              onTap: () {
                Navigator.pop(ctx);
                _download(v, audioOnly: true);
              },
            ),
            if (v.uploader.isNotEmpty || v.channelId.isNotEmpty)
              ListTile(
                dense: true,
                leading: Icon(Icons.block_rounded, color: skin.red),
                title: Text(
                  'Block channel${v.uploader.isNotEmpty ? ' (${v.uploader})' : ''}',
                  style: TextStyle(color: skin.fg),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  final key = v.uploader.isNotEmpty ? v.uploader : v.channelId;
                  settings.blockChannel(key);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Blocked "$key" from feed'),
                      action: SnackBarAction(
                        label: 'Undo',
                        onPressed: () => settings.unblockChannel(key),
                      ),
                    ),
                  );
                },
              ),
            if (settings.showCopyUrlButton)
              ListTile(
                dense: true,
                leading: Icon(Icons.share_rounded, color: skin.fg),
                title: Text(
                  settings.sanitizeShareLinks
                      ? 'Copy clean link'
                      : 'Copy YouTube link',
                  style: TextStyle(color: skin.fg),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  final link = settings.formatShareUrl(v.id);
                  Clipboard.setData(ClipboardData(text: link));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Copied $link')),
                  );
                },
              ),
            if (settings.openLinksExternal)
              ListTile(
                dense: true,
                leading: Icon(Icons.open_in_new_rounded, color: skin.textMuted),
                title: Text('Open in YouTube / Browser',
                    style: TextStyle(color: skin.fg)),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(launchUrl(
                    Uri.parse('https://www.youtube.com/watch?v=${v.id}'),
                    mode: LaunchMode.externalApplication,
                  ));
                },
              ),
          ],
        ),
      ),
    );
  }

  List<YoutubeVideo> _applyReVancedFilters(
    List<YoutubeVideo> items, {
    String surface = 'home',
  }) {
    final s = YoutubeRevancedSettings.instance;
    return items.where((v) => !s.shouldHideVideo(v, context: surface)).toList();
  }

  String _fmtDuration(int seconds, bool live, bool isShort) {
    if (live) return 'LIVE';
    if (isShort && seconds <= 65) return 'SHORTS';
    if (seconds <= 0) return '';
    return formatTrackDuration(seconds.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final settings = YoutubeRevancedSettings.instance;

    return ListenableBuilder(
      listenable: Listenable.merge([
        settings,
        YoutubePlaybackCoordinator.instance,
      ]),
      builder: (context, _) {
        final minimized = YoutubePlaybackCoordinator.instance.minimized;
        final bg0 = _surfaceBg0(skin);

        return Scaffold(
          backgroundColor: bg0,
          body: Column(
            children: [
              _buildHeaderBar(skin),
              if (_searchMode && _submittedQuery.isNotEmpty)
                _buildSearchFilterBar(skin)
              else if (!_searchMode &&
                  _navIndex == 0 &&
                  !settings.hideFilterBar)
                _buildHomeTopicBar(skin)
              else if (!_searchMode && _navIndex == 2)
                _buildLibrarySubTabBar(skin),
              Expanded(
                child: _searchMode
                    ? _buildSearchArea(skin)
                    : _buildPrimaryBody(skin),
              ),
              if (minimized != null) _buildMiniPlayerBar(minimized, skin),
              _buildBottomNavBar(skin),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeaderLogo(
    AppSkin skin,
    YoutubeRevancedSettings s, {
    bool forceMinimal = false,
  }) {
    final style = s.headerLogoStyle;
    if (style == 'Hidden') return const SizedBox.shrink();
    if (style == 'Minimal' || forceMinimal) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
        decoration: BoxDecoration(
          color: skin.red,
          borderRadius: BorderRadius.circular(7),
        ),
        child: const Icon(Icons.play_arrow_rounded,
            color: Colors.white, size: 15),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: skin.red,
            borderRadius: BorderRadius.circular(7),
          ),
          child: const Icon(Icons.play_arrow_rounded,
              color: Colors.white, size: 16),
        ),
        const SizedBox(width: 7),
        Text(
          'YouTube',
          style: TextStyle(
            color: skin.fg,
            fontSize: 16.5,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.4,
          ),
        ),
        if (style == 'YouTube RV') ...[
          const SizedBox(width: 5),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: skin.accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: skin.accent.withValues(alpha: 0.35)),
            ),
            child: Text(
              'RV',
              style: TextStyle(
                color: skin.accent,
                fontSize: 9.5,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildHeaderBar(AppSkin skin) {
    final settings = YoutubeRevancedSettings.instance;
    final accountActive = _account.connected && _account.authValid;
    final accountExpired = _account.connected && !_account.authValid;
    final bg1 = _surfaceBg1(skin);
    final bg0 = _surfaceBg0(skin);

    if (_searchMode) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 10, 4),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Close search',
              icon: Icon(Icons.arrow_back_rounded, color: skin.fg),
              onPressed: _exitSearch,
            ),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                focusNode: _searchFocus,
                autofocus: true,
                onChanged: _onSearchTextChanged,
                textInputAction: TextInputAction.search,
                onSubmitted: (q) => unawaited(_submitSearch(q)),
                style: TextStyle(color: skin.fg, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Search YouTube...',
                  hintStyle: TextStyle(color: skin.textMuted, fontSize: 13.5),
                  filled: true,
                  fillColor: bg1,
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  suffixIcon: _searchCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(Icons.clear_rounded,
                              color: skin.textMuted, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            _onSearchTextChanged('');
                            _searchFocus.requestFocus();
                          },
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
      child: Row(
        children: [
          _buildHeaderLogo(skin, settings,
              forceMinimal: settings.wideSearchBar),
          if (settings.wideSearchBar) ...[
            if (settings.headerLogoStyle != 'Hidden') const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                key: const Key('yt_search_open_button'),
                borderRadius: BorderRadius.circular(20),
                onTap: () {
                  setState(() => _searchMode = true);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _searchFocus.requestFocus();
                  });
                },
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: bg1,
                    borderRadius: BorderRadius.circular(20),
                    border:
                        Border.all(color: skin.fg.withValues(alpha: 0.08)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded,
                          color: skin.textMuted, size: 18),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Search YouTube...',
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(color: skin.textMuted, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 2),
          ] else
            const Spacer(),
          // LifeOS Focus Session Timer (signature LifeOS touch!)
          if (_watchSession.active && _watchSession.started != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: GestureDetector(
                onTap: () => unawaited(_toggleWatchSession()),
                child: ActiveSessionTimerOverlay(
                  startedAt: _watchSession.started!,
                  estCost: _watchSession.estCost,
                ),
              ),
            )
          else if (!settings.hideSessionTimerIcon)
            IconButton(
              tooltip: 'Start LifeOS Watch Session timer',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.timer_outlined, color: skin.textMuted, size: 21),
              onPressed: () => unawaited(_toggleWatchSession()),
            ),
          if (!settings.wideSearchBar)
            IconButton(
              key: const Key('yt_search_open_button'),
              tooltip: 'Search YouTube',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.search_rounded, color: skin.fg, size: 22),
              onPressed: () {
                setState(() => _searchMode = true);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _searchFocus.requestFocus();
                });
              },
            ),
          IconButton(
            key: const Key('yt_revanced_settings_button'),
            tooltip: 'ReVanced Settings',
            visualDensity: VisualDensity.compact,
            icon: Icon(
              Icons.shield_outlined,
              color: settings.sponsorBlockEnabled
                  ? const Color(0xFF00D400)
                  : skin.textMuted,
              size: 21,
            ),
            onPressed: () => RevancedSettingsSheet.show(context),
          ),
          Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                tooltip: accountActive
                    ? 'Google Account (${_account.accountLabel})'
                    : 'Connect Google Account',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  accountActive
                      ? Icons.account_circle_rounded
                      : Icons.account_circle_outlined,
                  color: accountActive
                      ? skin.fg
                      : (accountExpired ? skin.orange : skin.textMuted),
                  size: 23,
                ),
                onPressed: _openGoogleAccount,
              ),
              if (accountActive || accountExpired)
                Positioned(
                  right: 7,
                  top: 7,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: accountActive ? skin.green : skin.orange,
                      shape: BoxShape.circle,
                      border: Border.all(color: bg0, width: 1.5),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHomeTopicBar(AppSkin skin) {
    final bg1 = _surfaceBg1(skin);
    final rawChips = _homeChips.isNotEmpty
        ? _homeChips
            .where((c) => c.label == 'All' || c.token.isNotEmpty)
            .toList()
        : _fallbackTopics.map((l) => YoutubeFeedChip(label: l)).toList();
    final chips = rawChips.isNotEmpty
        ? rawChips
        : _fallbackTopics.map((l) => YoutubeFeedChip(label: l)).toList();
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        itemCount: chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 7),
        itemBuilder: (context, i) {
          final c = chips[i];
          final sel = _activeTopic == c.label;
          return InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _onTopicTap(c.label, token: c.token),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: sel ? skin.fg : bg1,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: sel ? skin.fg : skin.fg.withValues(alpha: 0.08),
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                c.label,
                style: TextStyle(
                  color: sel ? LifeTokens.contrastOn(skin.fg) : skin.fg,
                  fontSize: 12,
                  fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSearchFilterBar(AppSkin skin) {
    final bg1 = _surfaceBg1(skin);
    return SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        itemCount: _searchFilters.length,
        separatorBuilder: (_, __) => const SizedBox(width: 7),
        itemBuilder: (_, i) {
          final f = _searchFilters[i];
          final sel = _searchFilter == f.key;
          return InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => unawaited(_submitSearch(_submittedQuery, filter: f.key)),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: sel ? skin.accent : bg1,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
              ),
              alignment: Alignment.center,
              child: Text(
                f.label,
                style: TextStyle(
                  color: sel ? LifeTokens.contrastOn(skin.accent) : skin.fg,
                  fontSize: 12,
                  fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLibrarySubTabBar(AppSkin skin) {
    final bg1 = _surfaceBg1(skin);
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        itemCount: _librarySubTabs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 7),
        itemBuilder: (_, i) {
          final t = _librarySubTabs[i];
          final sel = _librarySubTab == t.key;
          final fg = sel ? LifeTokens.contrastOn(skin.accent) : skin.fg;
          return InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () {
              setState(() => _librarySubTab = t.key);
              unawaited(_loadFeed(t.key));
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: sel ? skin.accent : bg1,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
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
                      fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSearchArea(AppSkin skin) {
    final settings = YoutubeRevancedSettings.instance;
    final showSuggestions =
        _searchFocus.hasFocus || _submittedQuery.isEmpty;

    if (showSuggestions) {
      final history = settings.searchHistory;
      if (_suggestions.isEmpty && history.isEmpty) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_rounded, color: skin.textMuted, size: 44),
              const SizedBox(height: 8),
              Text(
                'Search videos, channels, or live streams',
                style: TextStyle(color: skin.textMuted, fontSize: 13.5),
              ),
            ],
          ),
        );
      }

      return ListView(
        padding: const EdgeInsets.symmetric(vertical: 6),
        children: [
          for (final s in _suggestions)
            ListTile(
              dense: true,
              leading: Icon(Icons.search_rounded, color: skin.textMuted, size: 20),
              title: Text(s, style: TextStyle(color: skin.fg, fontSize: 14)),
              trailing: IconButton(
                icon: Icon(Icons.north_west_rounded,
                    color: skin.textMuted, size: 18),
                onPressed: () {
                  _searchCtrl.text = s;
                  _searchCtrl.selection =
                      TextSelection.collapsed(offset: s.length);
                  _onSearchTextChanged(s);
                },
              ),
              onTap: () => unawaited(_submitSearch(s)),
            ),
          if (_suggestions.isEmpty)
            for (final h in history)
              ListTile(
                dense: true,
                leading:
                    Icon(Icons.history_rounded, color: skin.textMuted, size: 20),
                title: Text(h, style: TextStyle(color: skin.fg, fontSize: 14)),
                trailing: IconButton(
                  icon: Icon(Icons.close_rounded,
                      color: skin.textMuted, size: 18),
                  onPressed: () => settings.removeSearchQuery(h),
                ),
                onTap: () => unawaited(_submitSearch(h)),
              ),
        ],
      );
    }

    if (_searchLoading) {
      return Center(child: CircularProgressIndicator(color: skin.accent));
    }

    final filtered = _applyReVancedFilters(_searchResults, surface: 'search');
    final regular = filtered.where((v) => !v.isShort).toList();
    final shorts = filtered.where((v) => v.isShort).toList();
    if (regular.isEmpty && shorts.isEmpty) {
      return Center(
        child: Text(
          'No results for "$_submittedQuery"',
          style: TextStyle(color: skin.textMuted, fontSize: 14),
        ),
      );
    }

    return _buildResponsiveVideoFeed(
      items: regular,
      shorts: shorts,
      skin: skin,
      onRefresh: () => _submitSearch(_submittedQuery),
    );
  }

  Widget _buildPrimaryBody(AppSkin skin) {
    final tab = _currentFeedKey;
    final settings = YoutubeRevancedSettings.instance;
    if (tab == 'downloads') {
      return _buildDownloads(skin);
    }

    if (_feedLoading) {
      return Center(child: CircularProgressIndicator(color: skin.accent));
    }

    // Local-first fallback for History and Watch Later even when signed out!
    if (_feedAuthRequired) {
      if (tab == 'history' && settings.localHistory.isNotEmpty) {
        final filtered =
            _applyReVancedFilters(settings.localHistory, surface: 'history');
        return _buildResponsiveVideoFeed(
          items: filtered.where((v) => !v.isShort).toList(),
          shorts: filtered.where((v) => v.isShort).toList(),
          skin: skin,
          onRefresh: () => _loadFeed(tab),
          header: _buildCompactConnectBanner(
            skin,
            'Showing local LifeOS watch history — connect Google to sync YouTube history',
          ),
        );
      }
      if (tab == 'watch_later' && settings.localWatchLater.isNotEmpty) {
        final filtered = _applyReVancedFilters(settings.localWatchLater,
            surface: 'watch_later');
        return _buildResponsiveVideoFeed(
          items: filtered.where((v) => !v.isShort).toList(),
          shorts: filtered.where((v) => v.isShort).toList(),
          skin: skin,
          onRefresh: () => _loadFeed(tab),
          header: _buildCompactConnectBanner(
            skin,
            'Showing local Watch Later list — connect Google to sync with YouTube',
          ),
        );
      }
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
                onPressed: () => _loadFeed(tab),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    // Merge local Watch Later / History items when authenticated too
    var rawItems = _feedItems;
    if (tab == 'watch_later' && rawItems.isEmpty) {
      rawItems = settings.localWatchLater;
    } else if (tab == 'history' && rawItems.isEmpty) {
      rawItems = settings.localHistory;
    }

    final surface = tab == 'subscriptions'
        ? 'subscriptions'
        : (tab == 'home' ? 'home' : tab);
    final items = _applyReVancedFilters(rawItems, surface: surface);
    final shorts = _applyReVancedFilters(_feedShorts, surface: surface);

    if (items.isEmpty && shorts.isEmpty && _subscriptions.isEmpty) {
      final isFilteredTopic = tab == 'home' && _activeTopic != 'All';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(LifeTokens.s24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.smart_display_outlined,
                  color: skin.textMuted, size: 44),
              const SizedBox(height: LifeTokens.s8),
              Text(
                isFilteredTopic
                    ? 'No videos found for "$_activeTopic"'
                    : 'No videos yet — search above or pull to refresh',
                textAlign: TextAlign.center,
                style: TextStyle(color: skin.textMuted, fontSize: 13.5),
              ),
              if (isFilteredTopic) ...[
                const SizedBox(height: LifeTokens.s12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: skin.accent,
                    foregroundColor: LifeTokens.contrastOn(skin.accent),
                  ),
                  onPressed: () => unawaited(_loadFeed('home', topicLabel: 'All')),
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text('Back to All'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    Widget? header;
    if (tab == 'subscriptions' &&
        _subscriptions.isNotEmpty &&
        !settings.hideSubsChannelStrip) {
      header = _buildSubscriptionsChannelStrip(skin);
    }

    return _buildResponsiveVideoFeed(
      items: items,
      shorts: shorts,
      skin: skin,
      header: header,
      onRefresh: () => _loadFeed(tab),
    );
  }

  Widget _buildSubscriptionsChannelStrip(AppSkin skin) {
    final bg2 = _surfaceBg2(skin);
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 8),
      child: SizedBox(
        height: 86,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: _subscriptions.length,
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (context, i) {
            final ch = _subscriptions[i];
            return InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _openChannel(ch.channelId, ch.title, ch.thumbnail),
              child: SizedBox(
                width: 64,
                child: Column(
                  children: [
                    CircleAvatar(
                      radius: 26,
                      backgroundColor: ch.thumbnail.isEmpty
                          ? _avatarFallbackColor(ch.title)
                          : bg2,
                      backgroundImage: ch.thumbnail.isNotEmpty
                          ? NetworkImage(sanitizeMusicThumbnailUrl(ch.thumbnail,
                              maxSize: 96))
                          : null,
                      child: ch.thumbnail.isEmpty
                          ? Text(
                              ch.title.isNotEmpty
                                  ? ch.title[0].toUpperCase()
                                  : 'Y',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      ch.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: skin.fg, fontSize: 11),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Authentic horizontal 9:16 portrait Shorts shelf (never letterboxed 16:9).
  Widget _buildShortsShelf(List<YoutubeVideo> shorts, AppSkin skin) {
    final s = YoutubeRevancedSettings.instance;
    if (shorts.isEmpty) return const SizedBox.shrink();
    final isCompact = s.shortsLayout == 'Compact';
    final cardW = isCompact ? 114.0 : 148.0;
    final shelfH = (cardW * (16 / 9)) + (isCompact ? 4 : 6);

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: skin.red,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(Icons.bolt_rounded,
                      color: Colors.white, size: 15),
                ),
                const SizedBox(width: 8),
                Text(
                  'Shorts',
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: shelfH,
            child: ListView.separated(
              key: const Key('yt_shorts_shelf'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: shorts.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final sh = shorts[i];
                final thumbUrl = sh.thumbnail.isNotEmpty
                    ? sanitizeMusicThumbnailUrl(sh.thumbnail, maxSize: 480)
                    : (sh.id.length == 11
                        ? 'https://i.ytimg.com/vi/${sh.id}/oar2.jpg'
                        : '');
                return SizedBox(
                  width: cardW,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_openShorts(shorts, i)),
                    onLongPress: () => _showVideoMenu(
                      sh,
                      skin,
                      playlist: shorts,
                      index: i,
                    ),
                    child: RepaintBoundary(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(
                              color: _surfaceBg2(skin),
                              child: thumbUrl.isNotEmpty
                                  ? Image.network(
                                      thumbUrl,
                                      fit: BoxFit.cover,
                                      cacheWidth: 320,
                                      gaplessPlayback: false,
                                      errorBuilder: (_, __, ___) => sh.id.length == 11
                                          ? Image.network(
                                              'https://i.ytimg.com/vi/${sh.id}/hqdefault.jpg',
                                              fit: BoxFit.cover,
                                              cacheWidth: 320,
                                              errorBuilder: (_, __, ___) => Icon(
                                                Icons.bolt_rounded,
                                                color: skin.red,
                                                size: 32,
                                              ),
                                            )
                                          : Icon(
                                              Icons.bolt_rounded,
                                            color: skin.red,
                                            size: 32,
                                          ),
                                  )
                                : Icon(Icons.bolt_rounded,
                                    color: skin.red, size: 32),
                          ),
                          // Subtle top & bottom gradient scrim for legible text
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: [0.0, 0.25, 0.58, 1.0],
                                colors: [
                                  Color(0x55000000),
                                  Colors.transparent,
                                  Colors.transparent,
                                  Color(0xE0000000),
                                ],
                              ),
                            ),
                          ),
                          if (!s.hideShortsBadge)
                            Positioned(
                              left: 7,
                              top: 7,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 2),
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
                                    letterSpacing: 0.3,
                                  ),
                                ),
                              ),
                            ),
                          Positioned(
                            right: 2,
                            top: 2,
                            child: IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.more_vert_rounded,
                                  color: Colors.white, size: 17),
                              onPressed: () => _showVideoMenu(
                                sh,
                                skin,
                                playlist: shorts,
                                index: i,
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
                                  sh.title,
                                  maxLines: isCompact ? 2 : 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: isCompact ? 11 : 12.2,
                                    fontWeight: FontWeight.w700,
                                    height: 1.2,
                                    shadows: const [
                                      Shadow(
                                          color: Colors.black87, blurRadius: 4),
                                    ],
                                  ),
                                ),
                                if (sh.views.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    sh.views,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResponsiveVideoFeed({
    required List<YoutubeVideo> items,
    List<YoutubeVideo> shorts = const [],
    required AppSkin skin,
    required Future<void> Function() onRefresh,
    Widget? header,
  }) {
    final s = YoutubeRevancedSettings.instance;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        bool isGrid;
        int cols;
        switch (s.feedLayout) {
          case 'List':
            isGrid = false;
            cols = 1;
            break;
          case '2-col':
            isGrid = true;
            cols = 2;
            break;
          case '3-col':
            isGrid = true;
            cols = 3;
            break;
          case '4-col':
            isGrid = true;
            cols = 4;
            break;
          case 'Auto':
          default:
            isGrid = w >= 680;
            cols = w >= 1320 ? 4 : (w >= 960 ? 3 : 2);
            break;
        }
        final cardRounded = isGrid || s.roundedFeedThumbnails;

        // Place the Shorts shelf authentically after 1 video (mobile) or 1 grid row.
        final showShortsShelf =
            shorts.isNotEmpty && !s.hideShorts && !s.hideShortsShelf;
        final leadCount = showShortsShelf
            ? (isGrid ? cols : 1).clamp(0, items.length)
            : items.length;
        final tailCount = items.length - leadCount;

        return RefreshIndicator(
          color: skin.accent,
          onRefresh: onRefresh,
          child: CustomScrollView(
            controller: _scrollCtrl,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (header != null) SliverToBoxAdapter(child: header),
              if (leadCount > 0)
                if (isGrid)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      10,
                      14,
                      showShortsShelf ? 8 : 24,
                    ),
                    sliver: SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) => _buildYoutubeCard(
                          items[i],
                          skin,
                          playlist: items,
                          index: i,
                          rounded: true,
                          inGrid: true,
                        ),
                        childCount: leadCount,
                      ),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        crossAxisSpacing: 14,
                        mainAxisSpacing: 18,
                        childAspectRatio: s.compactFeedCards ? 1.05 : 0.96,
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.only(
                      top: cardRounded ? 8 : 6,
                      bottom: showShortsShelf ? 4 : 20,
                    ),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) => _buildYoutubeCard(
                          items[i],
                          skin,
                          playlist: items,
                          index: i,
                          rounded: cardRounded,
                        ),
                        childCount: leadCount,
                      ),
                    ),
                  ),
              if (showShortsShelf)
                SliverToBoxAdapter(
                  child: _buildShortsShelf(shorts, skin),
                ),
              if (tailCount > 0)
                if (isGrid)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
                    sliver: SliverGrid(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) {
                          final idx = leadCount + i;
                          return _buildYoutubeCard(
                            items[idx],
                            skin,
                            playlist: items,
                            index: idx,
                            rounded: true,
                            inGrid: true,
                          );
                        },
                        childCount: tailCount,
                      ),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        crossAxisSpacing: 14,
                        mainAxisSpacing: 18,
                        childAspectRatio: s.compactFeedCards ? 1.05 : 0.96,
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.only(top: 2, bottom: 20),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) {
                          final idx = leadCount + i;
                          return _buildYoutubeCard(
                            items[idx],
                            skin,
                            playlist: items,
                            index: idx,
                            rounded: cardRounded,
                          );
                        },
                        childCount: tailCount,
                      ),
                    ),
                  ),
              if (_loadingMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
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
        );
      },
    );
  }

  /// Authentic 16:9 YouTube feed card (full-bleed or rounded, obeying all ReVanced customization flags).
  Widget _buildYoutubeCard(
    YoutubeVideo v,
    AppSkin skin, {
    required List<YoutubeVideo> playlist,
    required int index,
    required bool rounded,
    bool inGrid = false,
  }) {
    final s = YoutubeRevancedSettings.instance;
    final badge = v.isMix
        ? 'MIX'
        : (v.isUpcoming
            ? 'UPCOMING'
            : (v.isMembersOnly
                ? 'MEMBERS'
                : _fmtDuration(v.duration, v.live, v.isShort)));
    final progress = s.getProgressRatio(v.id);
    final isWatched = v.isWatched || progress >= 0.94;
    final barColor = s.seekbarColor(skin.red, skin.accent);
    final compact = s.compactFeedCards;
    final bg2 = _surfaceBg2(skin);

    final metaParts = <String>[
      if (v.uploader.isNotEmpty) v.uploader,
      if (v.views.isNotEmpty) v.views,
      if (v.published.isNotEmpty) v.published,
    ];

    final badgeColor = v.live
        ? skin.red
        : (v.isMembersOnly
            ? const Color(0xFF00897B)
            : (v.isMix
                ? const Color(0xFF3949AB)
                : (v.isUpcoming
                    ? const Color(0xFFE65100)
                    : Colors.black.withValues(alpha: 0.84))));

    final hMargin = (!inGrid && rounded) ? 12.0 : 0.0;
    return InkWell(
      borderRadius: rounded ? BorderRadius.circular(12) : BorderRadius.zero,
      onTap: () => unawaited(_play(v, playlist: playlist, initialIndex: index)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          hMargin,
          0,
          hMargin,
          rounded ? (compact ? 6 : 10) : (compact ? 10 : 14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 16:9 Thumbnail with duration/status badge + watch progress bar
            ClipRRect(
              borderRadius:
                  rounded ? BorderRadius.circular(12) : BorderRadius.zero,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _thumbnail(v.thumbnail, v.id, skin),
                    if (badge.isNotEmpty)
                      Positioned(
                        right: 8,
                        bottom: (s.showThumbnailProgress && progress > 0.02)
                            ? (s.thumbnailProgressHeight + 6)
                            : 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: badgeColor,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            badge,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    if (isWatched && !v.live)
                      Positioned(
                        left: 8,
                        top: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'WATCHED',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 9,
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
            SizedBox(height: compact ? 7 : 10),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: rounded ? 2 : 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!s.hideChannelAvatarsOnCards) ...[
                    GestureDetector(
                      onTap: () => _openChannel(
                          v.channelId, v.uploader, v.channelAvatar),
                      child: CircleAvatar(
                        radius: compact ? 15 : 17,
                        backgroundColor: v.channelAvatar.isEmpty
                            ? _avatarFallbackColor(v.uploader)
                            : bg2,
                        backgroundImage: v.channelAvatar.isNotEmpty
                            ? NetworkImage(sanitizeMusicThumbnailUrl(
                                v.channelAvatar,
                                maxSize: 96))
                            : null,
                        child: v.channelAvatar.isEmpty
                            ? Text(
                                v.uploader.isNotEmpty
                                    ? v.uploader[0].toUpperCase()
                                    : 'Y',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          v.title,
                          maxLines: s.maxTitleLines,
                          overflow: s.maxTitleLines == null
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                          style: TextStyle(
                            color: skin.fg,
                            fontSize: compact ? 13 : 14,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 3),
                        if (metaParts.isNotEmpty)
                          Text(
                            metaParts.join(' · '),
                            maxLines: compact ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: skin.textMuted,
                              fontSize: compact ? 11.2 : 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    icon: Icon(Icons.more_vert_rounded,
                        color: skin.textMuted, size: 19),
                    onPressed: () => _showVideoMenu(
                      v,
                      skin,
                      playlist: playlist,
                      index: index,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMiniPlayerBar(MinimizedYoutubeSession session, AppSkin skin) {
    final s = YoutubeRevancedSettings.instance;
    final v = session.currentVideo;
    final bg1 = _surfaceBg1(skin);
    final barColor = s.seekbarColor(skin.red, skin.accent);
    return ValueListenableBuilder<YoutubePlaybackSnapshot>(
      valueListenable: session.adapter.state,
      builder: (context, snap, _) {
        final durMs = snap.duration.inMilliseconds;
        final ratio = durMs > 0
            ? (snap.position.inMilliseconds / durMs).clamp(0.0, 1.0)
            : 0.0;

        return RepaintBoundary(
          child: Material(
            color: bg1,
            elevation: 6,
            child: InkWell(
              key: const Key('yt_mini_player_bar'),
              onTap: _expandMinimizedPlayer,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(
                    value: session.isLive ? null : ratio,
                    minHeight: 2.5,
                    backgroundColor: skin.fg.withValues(alpha: 0.12),
                    valueColor: AlwaysStoppedAnimation<Color>(barColor),
                  ),
                  SizedBox(
                    height: 58,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 102,
                          height: 58,
                          child: ColoredBox(
                            color: Colors.black,
                            child: session.audioOnly
                                ? _thumbnail(v.thumbnail, v.id, skin)
                                : session.adapter.buildVideoView(fit: BoxFit.cover),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                v.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (v.uploader.isNotEmpty)
                                Text(
                                  s.showCaptionsInMiniPlayer &&
                                          snap.playing &&
                                          session.activeQualityLabel.isNotEmpty
                                      ? '${v.uploader} · ${session.activeQualityLabel}'
                                      : v.uploader,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 11.5,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: snap.playing ? 'Pause' : 'Play',
                          icon: Icon(
                            snap.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: skin.fg,
                          ),
                          onPressed: () => unawaited(
                              YoutubePlaybackCoordinator.instance
                                  .togglePlayPause()),
                        ),
                        IconButton(
                          tooltip: 'Close player',
                          icon: Icon(Icons.close_rounded,
                              color: skin.textMuted, size: 20),
                          onPressed: () => unawaited(
                              YoutubePlaybackCoordinator.instance
                                  .closeAndDispose()),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBottomNavBar(AppSkin skin) {
    final s = YoutubeRevancedSettings.instance;
    final bg1 = _surfaceBg1(skin);
    final destinations = <({
      int id,
      IconData icon,
      IconData activeIcon,
      String label
    })>[
      (
        id: 0,
        icon: Icons.home_outlined,
        activeIcon: Icons.home_rounded,
        label: 'Home'
      ),
      if (!s.hideSubscriptionsNavTab)
        (
          id: 1,
          icon: Icons.subscriptions_outlined,
          activeIcon: Icons.subscriptions_rounded,
          label: 'Subscriptions'
        ),
      if (s.showDownloadsShortcut)
        (
          id: 3,
          icon: Icons.download_outlined,
          activeIcon: Icons.download_done_rounded,
          label: 'Downloads'
        ),
      if (!s.hideYouNavTab)
        (
          id: 2,
          icon: Icons.video_library_outlined,
          activeIcon: Icons.video_library_rounded,
          label: 'You'
        ),
    ];

    final effectiveSelectedId =
        (_navIndex == 2 && _librarySubTab == 'downloads' && s.showDownloadsShortcut)
            ? 3
            : _navIndex;

    return ColoredBox(
      color: bg1,
      child: SafeArea(
        key: const Key('yt_bottom_nav_safe_area'),
        top: false,
        child: Container(
          height: s.hideNavLabels ? 48 : 58,
          decoration: BoxDecoration(
            border:
                Border(top: BorderSide(color: skin.fg.withValues(alpha: 0.08))),
          ),
          child: Row(
            children: [
              for (final dest in destinations)
                Expanded(
                  child: InkWell(
                    onTap: () {
                      if (_searchMode) _exitSearch();
                      final targetNav = dest.id == 3 ? 2 : dest.id;
                      final targetLib =
                          dest.id == 3 ? 'downloads' : _librarySubTab;
                      final isSame = dest.id == effectiveSelectedId;
                      if (isSame) {
                        if (!s.disableAutoFeedRefresh) {
                          unawaited(_loadFeed(_currentFeedKey));
                        }
                        return;
                      }
                      setState(() {
                        _navIndex = targetNav;
                        if (dest.id == 3) {
                          _librarySubTab = 'downloads';
                        } else if (dest.id == 2 &&
                            _librarySubTab == 'downloads') {
                          _librarySubTab = 'history';
                        }
                      });
                      if (s.rememberLastTab) {
                        s.update(() => s.lastVisitedTabIndex = targetNav);
                      }
                      unawaited(_loadFeed(
                        targetNav == 0
                            ? 'home'
                            : (targetNav == 1 ? 'subscriptions' : targetLib),
                      ));
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          effectiveSelectedId == dest.id
                              ? dest.activeIcon
                              : dest.icon,
                          color: effectiveSelectedId == dest.id
                              ? skin.accent
                              : skin.textMuted,
                          size: 22,
                        ),
                        if (!s.hideNavLabels) ...[
                          const SizedBox(height: 2),
                          Text(
                            dest.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: effectiveSelectedId == dest.id
                                  ? skin.accent
                                  : skin.textMuted,
                              fontSize: 10.5,
                              fontWeight: effectiveSelectedId == dest.id
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompactConnectBanner(AppSkin skin, String text) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _surfaceBg1(skin),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, color: skin.accent, size: 17),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: skin.textMuted, fontSize: 11.5),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: _openGoogleAccount,
            child: Text('Connect', style: TextStyle(color: skin.accent)),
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
            color: _surfaceBg1(skin),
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
                child: Icon(Icons.account_circle_rounded,
                    color: skin.red, size: 30),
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
                'One sign-in unlocks your Subscriptions, History, Watch Later, Liked Videos, and synced likes/subscriptions — shared seamlessly with YouTube Music.',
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
                  'No downloaded videos in your LifeOS server vault yet',
                  style: TextStyle(color: skin.textMuted, fontSize: 13.5),
                ),
              ],
            ),
          );
        }
        final mapped = videos.map((video) {
          final thumb = video.thumbnail.isNotEmpty
              ? video.thumbnail
              : (video.id.length == 11
                  ? 'https://i.ytimg.com/vi/${video.id}/hqdefault.jpg'
                  : '');
          return YoutubeVideo(
            id: video.id,
            title: video.title,
            size: video.size,
            uploader: video.size.isNotEmpty
                ? 'Saved on Server · ${video.size}'
                : 'Saved on Server',
            thumbnail: thumb,
            duration: video.duration,
            live: video.live,
          );
        }).toList();
        return _buildResponsiveVideoFeed(
          items: mapped,
          skin: skin,
          onRefresh: () => YoutubeRepository.instance.load(),
        );
      },
    );
  }

  Widget _thumbnail(String url, String id, AppSkin skin) {
    final bg2 = _surfaceBg2(skin);
    final effective = url.isNotEmpty
        ? sanitizeMusicThumbnailUrl(url, maxSize: 640)
        : (id.length == 11
            ? 'https://i.ytimg.com/vi/$id/hqdefault.jpg'
            : '');
    if (effective.isEmpty) {
      return Container(
        color: bg2,
        alignment: Alignment.center,
        child: Icon(Icons.play_arrow_rounded, color: skin.red, size: 36),
      );
    }
    return Image.network(
      effective,
      key: ValueKey('yt_thumb_${id}_$effective'),
      fit: BoxFit.cover,
      cacheWidth: 640,
      gaplessPlayback: false,
      errorBuilder: (_, __, ___) => Container(
        color: bg2,
        alignment: Alignment.center,
        child: Icon(Icons.play_arrow_rounded, color: skin.red, size: 36),
      ),
    );
  }
}