import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../api_client.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../core/music_playback/direct_youtube_video_resolver.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import '../music_library/music_formatters.dart';
import 'youtube_channel_page.dart';
import 'youtube_playback_coordinator.dart';
import 'youtube_player_controller_adapter.dart';
import 'youtube_player_screen.dart';
import 'youtube_revanced_settings.dart';

/// Dedicated vertical swipe (9:16) YouTube Shorts viewer with:
/// - Single active [YoutubePlaybackAdapter] (outgoing player disposed immediately)
/// - Monotonic resolve generation guard + hard timeouts (never hangs)
/// - Background prefetch of the next Short
/// - Tap to play/pause, double-tap heart burst to Like
/// - Right-side Like (RYD) / Dislike / Share / Mute / Open Full Watch Page rail
/// - Clickable channel attribution & quick "Disable Shorts Completely" toggle
class YoutubeShortsViewer extends StatefulWidget {
  const YoutubeShortsViewer({
    super.key,
    required this.shorts,
    this.initialIndex = 0,
    this.adapterFactory,
    this.streamResolver,
  });

  final List<YoutubeVideo> shorts;
  final int initialIndex;
  final YoutubePlaybackAdapter Function()? adapterFactory;
  final Future<YoutubeStreamMeta> Function(String videoId)? streamResolver;

  @override
  State<YoutubeShortsViewer> createState() => _YoutubeShortsViewerState();
}

class _YoutubeShortsViewerState extends State<YoutubeShortsViewer> {
  late final PageController _pageController;
  late final List<YoutubeVideo> _shorts;
  late int _activeIndex;

  YoutubePlaybackAdapter? _adapter;
  int _resolveGen = 0;
  bool _resolving = true;
  bool _failed = false;
  String _errorMessage = '';
  bool _muted = false;
  bool _disposed = false;

  // Per-video lightweight UI state
  final Map<String, String> _likeStates = {}; // LIKE | DISLIKE
  final Map<String, ReturnYouTubeDislikeData?> _rydCache = {};

  // Transient tap/double-tap animations
  bool _showPlayPulse = false;
  bool _playPulsePlaying = true;
  Timer? _playPulseTimer;
  bool _showHeartBurst = false;
  Timer? _heartTimer;

  bool get _isTestMode => widget.streamResolver != null;
  YoutubeVideo get _currentShort => _shorts[_activeIndex];

  @override
  void initState() {
    super.initState();
    _shorts = widget.shorts.isNotEmpty ? List<YoutubeVideo>.from(widget.shorts) : [];
    _activeIndex = _shorts.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _shorts.length - 1);
    _pageController = PageController(initialPage: _activeIndex);

    if (!_isTestMode) {
      YoutubePlaybackCoordinator.pauseMusicIfPlaying();
      if (YoutubePlaybackCoordinator.instance.hasMinimized) {
        unawaited(YoutubePlaybackCoordinator.instance.closeAndDispose());
      }
    }

    if (_shorts.isNotEmpty) {
      unawaited(_activateShort(_activeIndex));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _resolveGen++;
    _playPulseTimer?.cancel();
    _heartTimer?.cancel();
    _pageController.dispose();
    final old = _adapter;
    _adapter = null;
    if (old != null) {
      unawaited(old.dispose());
    }
    super.dispose();
  }

  Future<void> _activateShort(int index, {bool forceRefresh = false}) async {
    if (_disposed || index < 0 || index >= _shorts.length) return;
    final gen = ++_resolveGen;
    final video = _shorts[index];

    if (!_isTestMode) {
      YoutubePlaybackCoordinator.pauseMusicIfPlaying();
      YoutubeRevancedSettings.instance.recordWatchedVideo(video);
    }

    final previous = _adapter;
    _adapter = null;
    if (mounted) {
      setState(() {
        _activeIndex = index;
        _resolving = true;
        _failed = false;
        _errorMessage = '';
      });
    }
    if (previous != null) {
      await previous.dispose();
    }
    if (_disposed || gen != _resolveGen || !mounted) return;

    // Fetch RYD counts asynchronously without blocking playback
    if (!_isTestMode &&
        YoutubeRevancedSettings.instance.rydEnabled &&
        !_rydCache.containsKey(video.id)) {
      unawaited(
        YoutubeRepository.instance
            .fetchRyd(video.id)
            .timeout(const Duration(seconds: 6), onTimeout: () => null)
            .then((data) {
          if (!_disposed && mounted) {
            setState(() => _rydCache[video.id] = data);
          }
        }).catchError((_) {}),
      );
    }

    // Prefetch next Short in background for instant swipe feel
    if (!_isTestMode && !kIsWeb && index + 1 < _shorts.length) {
      final nextId = _shorts[index + 1].id;
      unawaited(
        DirectYouTubeVideoResolver.instance
            .resolve(nextId)
            .timeout(const Duration(seconds: 8), onTimeout: () => null)
            .catchError((_) => null),
      );
    }

    String url = '';
    Map<String, String>? headers;
    String fallbackError = '';

    // 1. Direct InnerTube device resolve (timeout-bounded at 8s)
    if (!_isTestMode && !kIsWeb) {
      try {
        final direct = await DirectYouTubeVideoResolver.instance
            .resolve(video.id, forceRefresh: forceRefresh)
            .timeout(const Duration(seconds: 8));
        if (direct != null && direct.url.isNotEmpty) {
          url = direct.url;
          headers = direct.headers;
        }
      } catch (e) {
        debugPrint('YoutubeShortsViewer direct resolve note: $e');
      }
    }

    if (_disposed || gen != _resolveGen || !mounted) return;

    // 2. Fallback to LifeOS daemon (timeout-bounded at 15s)
    if (url.isEmpty) {
      try {
        final resolver = widget.streamResolver ??
            (id) => YoutubeRepository.instance.streams(id, refresh: forceRefresh);
        final meta = await resolver(video.id).timeout(const Duration(seconds: 15));
        if (_disposed || gen != _resolveGen || !mounted) return;
        fallbackError = meta.error;
        if (meta.streamUrl.isNotEmpty) {
          url = meta.streamUrl.startsWith('/')
              ? '${ApiClient.instance.daemonUrl}${meta.streamUrl}'
              : meta.streamUrl;
        } else if (meta.mp4.isNotEmpty) {
          url = meta.mp4;
        } else if (meta.hls.isNotEmpty) {
          url = meta.hls;
        }
      } on TimeoutException {
        fallbackError = 'Stream resolution timed out.';
      } catch (e) {
        fallbackError = 'Could not reach stream server: $e';
      }
    }

    if (_disposed || gen != _resolveGen || !mounted) return;

    if (url.isEmpty) {
      setState(() {
        _resolving = false;
        _failed = true;
        _errorMessage = fallbackError.isNotEmpty
            ? fallbackError
            : 'No playable stream found for this Short.';
      });
      return;
    }

    final adapter = (widget.adapterFactory ?? createYoutubePlaybackAdapter)();
    _adapter = adapter;

    try {
      await adapter
          .open(url, isLive: false, autoPlay: true, httpHeaders: headers)
          .timeout(const Duration(seconds: 10));
      if (_disposed || gen != _resolveGen || !mounted || _adapter != adapter) {
        await adapter.dispose();
        return;
      }
      await adapter.setLooping(true);
      if (_muted) {
        await adapter.setVolume(0.0);
      }
      final err = adapter.state.value.errorMessage;
      if (err != null && err.isNotEmpty) {
        _adapter = null;
        await adapter.dispose();
        if (_disposed || gen != _resolveGen || !mounted) return;
        setState(() {
          _resolving = false;
          _failed = true;
          _errorMessage = err;
        });
        return;
      }
      setState(() {
        _resolving = false;
        _failed = false;
      });
    } on TimeoutException {
      if (_adapter == adapter) _adapter = null;
      await adapter.dispose();
      if (_disposed || gen != _resolveGen || !mounted) return;
      setState(() {
        _resolving = false;
        _failed = true;
        _errorMessage = 'Video playback timed out while buffering.';
      });
    } catch (e) {
      if (_adapter == adapter) _adapter = null;
      await adapter.dispose();
      if (_disposed || gen != _resolveGen || !mounted) return;
      setState(() {
        _resolving = false;
        _failed = true;
        _errorMessage = 'Playback error: $e';
      });
    }
  }

  void _togglePlayPause() {
    final adapter = _adapter;
    if (adapter == null || _resolving || _failed) return;
    final playing = adapter.state.value.playing;
    if (playing) {
      unawaited(adapter.pause());
    } else {
      unawaited(adapter.play());
    }
    _playPulseTimer?.cancel();
    setState(() {
      _showPlayPulse = true;
      _playPulsePlaying = !playing;
    });
    _playPulseTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _showPlayPulse = false);
    });
  }

  void _toggleLike(String target) {
    final id = _currentShort.id;
    final current = _likeStates[id] ?? '';
    final next = current == target ? '' : target;
    setState(() => _likeStates[id] = next);
    if (!_isTestMode) {
      final action = next == 'LIKE'
          ? 'like'
          : (next == 'DISLIKE' ? 'dislike' : 'remove_like');
      unawaited(YoutubeRepository.instance.performAction(action, id));
    }
  }

  void _onDoubleTapLike() {
    final id = _currentShort.id;
    if (_likeStates[id] != 'LIKE') {
      _toggleLike('LIKE');
    }
    _heartTimer?.cancel();
    setState(() => _showHeartBurst = true);
    _heartTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _showHeartBurst = false);
    });
  }

  void _toggleMute() {
    final next = !_muted;
    setState(() => _muted = next);
    final adapter = _adapter;
    if (adapter != null) {
      unawaited(adapter.setVolume(next ? 0.0 : 1.0));
    }
  }

  Future<void> _shareShort(YoutubeVideo v) async {
    final url = YoutubeRevancedSettings.instance.formatShareUrl(v.id);
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('Copied: $url'),
        ),
      );
    }
  }

  void _openFullWatchPage(YoutubeVideo v) {
    final old = _adapter;
    _adapter = null;
    if (old != null) {
      unawaited(old.dispose());
    }
    Navigator.of(context).pushReplacement(
      buildYoutubeSlideUpRoute<void>(
        YoutubePlayerScreen(
          video: v,
          playlist: _shorts,
          initialIndex: _activeIndex,
          adapterFactory: widget.adapterFactory,
          streamResolver: widget.streamResolver,
        ),
      ),
    );
  }

  void _openChannel(YoutubeVideo v) {
    if (v.channelId.isEmpty) return;
    final adapter = _adapter;
    if (adapter != null) unawaited(adapter.pause());
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => YoutubeChannelPage(
          channelId: v.channelId,
          initialTitle: v.uploader,
          initialAvatar: v.channelAvatar,
        ),
      ),
    );
  }

  void _disableShortsEverywhere() {
    final settings = YoutubeRevancedSettings.instance;
    settings.update(() => settings.hideShorts = true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('Shorts disabled everywhere. Re-enable in Settings > Shorts.'),
        ),
      );
      Navigator.of(context).maybePop();
    }
  }

  String _formatCompactCount(int value) {
    if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
    if (value >= 1000) return '${(value / 1000).toStringAsFixed(1)}K';
    return value > 0 ? '$value' : '';
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    if (_shorts.isEmpty) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.bolt_rounded, color: skin.red, size: 42),
                const SizedBox(height: 10),
                const Text(
                  'No Shorts available',
                  style: TextStyle(color: Colors.white, fontSize: 15),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('Back'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: PageView.builder(
        controller: _pageController,
        scrollDirection: Axis.vertical,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        itemCount: _shorts.length,
        onPageChanged: (idx) {
          unawaited(_activateShort(idx));
        },
        itemBuilder: (context, idx) {
          final video = _shorts[idx];
          final isActive = idx == _activeIndex;
          return RepaintBoundary(
            child: _buildShortPage(video, idx, isActive, skin),
          );
        },
      ),
    );
  }

  Widget _buildShortPage(
    YoutubeVideo video,
    int index,
    bool isActive,
    AppSkin skin,
  ) {
    final posterUrl = video.thumbnail.isNotEmpty
        ? sanitizeMusicThumbnailUrl(video.thumbnail, maxSize: 720)
        : 'https://i.ytimg.com/vi/${video.id}/oar2.jpg';
    final likeState = _likeStates[video.id] ?? '';
    final ryd = _rydCache[video.id];
    final likeCountText = ryd != null ? _formatCompactCount(ryd.likes) : '';
    final dislikeCountText =
        ryd != null ? _formatCompactCount(ryd.dislikes) : '';

    return Stack(
      fit: StackFit.expand,
      children: [
        // Background poster (instant visual feedback during swipe/resolve)
        Image.network(
          posterUrl,
          fit: BoxFit.cover,
          cacheWidth: 720,
          errorBuilder: (_, __, ___) => const ColoredBox(color: Colors.black),
        ),

        // Active video layer
        if (isActive && _adapter != null && !_resolving && !_failed)
          _adapter!.buildVideoView(fit: BoxFit.cover),

        // Subtle legibility gradients
        const IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0.0, 0.22, 0.62, 1.0],
                colors: [
                  Color(0x99000000),
                  Colors.transparent,
                  Colors.transparent,
                  Color(0xDD000000),
                ],
              ),
            ),
          ),
        ),

        // Tap / Double-tap gesture layer
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _togglePlayPause,
            onDoubleTap: _onDoubleTapLike,
            child: const SizedBox.expand(),
          ),
        ),

        // Loading indicator (only over poster; never blocks top bar or swipe!)
        if (isActive && _resolving)
          const IgnorePointer(
            child: Center(
              child: CircularProgressIndicator(
                color: Colors.white,
                strokeWidth: 2.8,
              ),
            ),
          ),

        // Timeout / error card
        if (isActive && _failed)
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 28),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xD9111111),
                borderRadius: BorderRadius.circular(LifeTokens.r12),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.play_disabled_rounded, color: skin.red, size: 32),
                  const SizedBox(height: 8),
                  const Text(
                    'Could not play this Short',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (_errorMessage.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      _errorMessage,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: skin.accent,
                          foregroundColor: LifeTokens.contrastOn(skin.accent),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () =>
                            unawaited(_activateShort(index, forceRefresh: true)),
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('Retry'),
                      ),
                      if (index + 1 < _shorts.length)
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white30),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _pageController.nextPage(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                          ),
                          icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                          label: const Text('Next'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),

        // Play/Pause pulse icon
        if (isActive && _showPlayPulse)
          IgnorePointer(
            child: Center(
              child: Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _playPulsePlaying
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  color: Colors.white,
                  size: 38,
                ),
              ),
            ),
          ),

        // Double-tap heart burst
        if (isActive && _showHeartBurst)
          IgnorePointer(
            child: Center(
              child: Icon(
                Icons.favorite_rounded,
                color: skin.red,
                size: 88,
              ),
            ),
          ),

        // Top bar (Back, Shorts label, quick Disable Shorts menu)
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                    tooltip: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  Icon(Icons.bolt_rounded, color: skin.red, size: 22),
                  const SizedBox(width: 4),
                  const Text(
                    'Shorts',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const Spacer(),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                    color: const Color(0xFF1A1A1A),
                    onSelected: (val) {
                      if (val == 'disable') {
                        _disableShortsEverywhere();
                      } else if (val == 'watch') {
                        _openFullWatchPage(video);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem<String>(
                        value: 'watch',
                        child: Text(
                          'Open Full Player',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      PopupMenuItem<String>(
                        value: 'disable',
                        child: Text(
                          'Disable Shorts Completely',
                          style: TextStyle(color: Colors.redAccent),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),

        // Right-side engagement action rail
        Positioned(
          right: 10,
          bottom: 34,
          child: SafeArea(
            top: false,
            left: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _railButton(
                  icon: likeState == 'LIKE'
                      ? Icons.thumb_up_rounded
                      : Icons.thumb_up_outlined,
                  label: likeCountText.isNotEmpty ? likeCountText : 'Like',
                  color: likeState == 'LIKE' ? skin.accent : Colors.white,
                  onTap: () => _toggleLike('LIKE'),
                ),
                const SizedBox(height: 16),
                _railButton(
                  icon: likeState == 'DISLIKE'
                      ? Icons.thumb_down_rounded
                      : Icons.thumb_down_outlined,
                  label: dislikeCountText.isNotEmpty ? dislikeCountText : 'Dislike',
                  color: likeState == 'DISLIKE' ? skin.red : Colors.white,
                  onTap: () => _toggleLike('DISLIKE'),
                ),
                const SizedBox(height: 16),
                _railButton(
                  icon: Icons.share_rounded,
                  label: 'Share',
                  color: Colors.white,
                  onTap: () => unawaited(_shareShort(video)),
                ),
                const SizedBox(height: 16),
                _railButton(
                  icon: _muted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  label: _muted ? 'Muted' : 'Sound',
                  color: _muted ? skin.orange : Colors.white,
                  onTap: _toggleMute,
                ),
                const SizedBox(height: 16),
                _railButton(
                  icon: Icons.open_in_full_rounded,
                  label: 'Player',
                  color: Colors.white,
                  onTap: () => _openFullWatchPage(video),
                ),
              ],
            ),
          ),
        ),

        // Bottom-left channel attribution & title
        Positioned(
          left: 14,
          right: 76,
          bottom: 24,
          child: SafeArea(
            top: false,
            right: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (video.uploader.isNotEmpty)
                  InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () => _openChannel(video),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircleAvatar(
                            radius: 15,
                            backgroundColor: skin.bg2,
                            backgroundImage: video.channelAvatar.isNotEmpty
                                ? ResizeImage(
                                    NetworkImage(video.channelAvatar),
                                    width: 96,
                                  )
                                : null,
                            child: video.channelAvatar.isEmpty
                                ? Text(
                                    video.uploader.characters.first.toUpperCase(),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  )
                                : null,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              video.uploader,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                Text(
                  video.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    height: 1.28,
                    shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
                  ),
                ),
                if (video.views.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    video.views,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        // Thin bottom playback progress bar
        if (isActive && _adapter != null && !_resolving && !_failed)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: ValueListenableBuilder<YoutubePlaybackSnapshot>(
                valueListenable: _adapter!.state,
                builder: (context, snap, _) {
                  final ratio = snap.duration.inMilliseconds > 0
                      ? (snap.position.inMilliseconds /
                              snap.duration.inMilliseconds)
                          .clamp(0.0, 1.0)
                      : 0.0;
                  return LinearProgressIndicator(
                    value: ratio,
                    minHeight: 2.5,
                    backgroundColor: Colors.white24,
                    valueColor: AlwaysStoppedAnimation<Color>(skin.red),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _railButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.42),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 23),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
            ),
          ),
        ],
      ),
    );
  }
}
