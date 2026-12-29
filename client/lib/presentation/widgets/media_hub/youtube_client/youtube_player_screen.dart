import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';
import '../../../../api_client.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../core/music_playback/direct_youtube_video_resolver.dart';
import '../../../../core/music_playback/po_token_manager.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import 'revanced_video_controls.dart';
import 'youtube_player_controller_adapter.dart';

class YoutubePlayerScreen extends StatefulWidget {
  const YoutubePlayerScreen({
    super.key,
    required this.video,
    this.playlist,
    this.initialIndex = 0,
    this.adapterFactory,
    this.streamResolver,
  });

  final YoutubeVideo video;
  final List<YoutubeVideo>? playlist;
  final int initialIndex;
  final YoutubePlaybackAdapter Function()? adapterFactory;
  final Future<YoutubeStreamMeta> Function(String videoId)? streamResolver;

  @override
  State<YoutubePlayerScreen> createState() => _YoutubePlayerScreenState();
}

class _YoutubePlayerScreenState extends State<YoutubePlayerScreen> {
  final FocusNode _focusNode = FocusNode();
  YoutubePlaybackAdapter? _adapter;
  late List<YoutubeVideo> _queue;
  late int _currentIndex;

  bool _resolving = true;
  bool _failed = false;
  String _errorMessage = '';
  bool _isLive = false;
  bool _isLooping = false;
  bool _isFullscreen = false;
  BoxFit _fit = BoxFit.contain;
  bool _disposed = false;
  bool _autoAdvancing = false;
  bool _retriedMidPlayback = false;
  Duration _lastValidPosition = Duration.zero;
  double _lastNonZeroVolume = 1.0;

  YoutubeVideo get _currentVideo => _queue[_currentIndex];
  bool get _hasPrevious => _currentIndex > 0;
  bool get _hasNext => _currentIndex + 1 < _queue.length;

  @override
  void initState() {
    super.initState();
    if (widget.playlist != null && widget.playlist!.isNotEmpty) {
      _queue = List<YoutubeVideo>.from(widget.playlist!);
      _currentIndex = widget.initialIndex.clamp(0, _queue.length - 1);
    } else {
      _queue = [widget.video];
      _currentIndex = 0;
    }
    _isLive = _currentVideo.live;
    _resolveAndPlay();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _focusNode.dispose();
    final adapter = _adapter;
    _adapter = null;
    if (adapter != null) {
      adapter.state.removeListener(_onAdapterStateChanged);
      unawaited(adapter.dispose());
    }
    if (_isFullscreen) {
      unawaited(_applyFullscreen(false));
    }
    super.dispose();
  }

  void _onAdapterStateChanged() {
    if (_disposed || !mounted) return;
    final snap = _adapter?.state.value;
    if (snap == null) return;

    if (snap.volume > 0.01) {
      _lastNonZeroVolume = snap.volume;
    }
    if (snap.position > Duration.zero) {
      _lastValidPosition = snap.position;
    }

    if (snap.errorMessage != null && snap.errorMessage!.isNotEmpty && !_failed) {
      if (!_retriedMidPlayback && widget.streamResolver == null) {
        _retriedMidPlayback = true;
        final resumeAt = _lastValidPosition;
        PoTokenManager.instance.invalidate(
          videoId: _currentVideo.id,
          reason: 'video_midplay_error',
        );
        DirectYouTubeVideoResolver.instance.evict(_currentVideo.id);
        unawaited(_resolveAndPlay(forceRefresh: true, resumePosition: resumeAt));
        return;
      }
      setState(() {
        _resolving = false;
        _failed = true;
        _errorMessage = snap.errorMessage!;
      });
      return;
    }

    if (snap.completed && !_isLive && !_isLooping && _hasNext && !_autoAdvancing) {
      _autoAdvancing = true;
      unawaited(_playAtIndex(_currentIndex + 1));
    }
  }

  String _resolveStreamUrl(YoutubeStreamMeta meta, bool live) {
    if (live) {
      if (meta.hls.isNotEmpty) return meta.hls;
      return '';
    }
    if (meta.streamUrl.isNotEmpty) {
      return meta.streamUrl.startsWith('/')
          ? '${ApiClient.instance.daemonUrl}${meta.streamUrl}'
          : meta.streamUrl;
    }
    if (meta.mp4.isNotEmpty) return meta.mp4;
    if (meta.hls.isNotEmpty) return meta.hls;
    return '';
  }

  Future<void> _resolveAndPlay({
    bool forceRefresh = false,
    Duration? resumePosition,
  }) async {
    final targetVideo = _currentVideo;
    setState(() {
      _resolving = true;
      _failed = false;
      _errorMessage = '';
      _autoAdvancing = false;
      if (!forceRefresh) {
        _retriedMidPlayback = false;
        _lastValidPosition = Duration.zero;
      }
    });

    final old = _adapter;
    _adapter = null;
    if (old != null) {
      old.state.removeListener(_onAdapterStateChanged);
      await old.dispose();
    }

    String url = '';
    bool live = targetVideo.live;
    Map<String, String>? headers;
    String fallbackError = '';

    // 1. In production, resolve directly on the device first (HLS / MP4 / static DASH MPD)
    //    so playback works even when newpipe-bridge or server yt-dlp is unavailable.
    if (widget.streamResolver == null && !kIsWeb) {
      try {
        final direct = await DirectYouTubeVideoResolver.instance
            .resolve(targetVideo.id, forceRefresh: forceRefresh)
            .timeout(const Duration(seconds: 10));
        if (direct != null && direct.url.isNotEmpty) {
          url = direct.url;
          live = direct.isLive;
          headers = direct.headers;
        }
      } catch (e) {
        debugPrint('YoutubePlayerScreen direct resolve note: $e');
      }
    }

    if (_disposed || !mounted || _currentVideo.id != targetVideo.id) return;

    // 2. Fallback to LifeOS daemon `/api/v1/youtube/streams` (or injected test resolver).
    if (url.isEmpty) {
      final resolver = widget.streamResolver ?? YoutubeRepository.instance.streams;
      final meta = await resolver(targetVideo.id);
      if (_disposed || !mounted || _currentVideo.id != targetVideo.id) return;
      live = meta.live || (targetVideo.live && meta.hls.isNotEmpty);
      url = _resolveStreamUrl(meta, live);
      fallbackError = meta.error;
    }

    if (url.isEmpty) {
      setState(() {
        _resolving = false;
        _failed = true;
        _errorMessage = fallbackError.isNotEmpty
            ? fallbackError
            : 'No playable stream found for this video.';
      });
      return;
    }

    final adapter = (widget.adapterFactory ?? createYoutubePlaybackAdapter)();
    _adapter = adapter;
    adapter.state.addListener(_onAdapterStateChanged);

    try {
      await adapter.open(
        url,
        isLive: live,
        autoPlay: true,
        httpHeaders: headers,
      );
      if (_disposed || !mounted || _adapter != adapter) {
        await adapter.dispose();
        return;
      }
      if (!live && resumePosition != null && resumePosition > const Duration(seconds: 2)) {
        try {
          await adapter.seekTo(resumePosition);
        } catch (_) {}
      }
      final err = adapter.state.value.errorMessage;
      if (err != null && err.isNotEmpty) {
        if (!_retriedMidPlayback && widget.streamResolver == null) {
          _retriedMidPlayback = true;
          PoTokenManager.instance.invalidate(
            videoId: targetVideo.id,
            reason: 'video_open_error',
          );
          DirectYouTubeVideoResolver.instance.evict(targetVideo.id);
          unawaited(_resolveAndPlay(forceRefresh: true, resumePosition: resumePosition));
          return;
        }
        setState(() {
          _resolving = false;
          _failed = true;
          _errorMessage = err;
        });
        return;
      }
      setState(() {
        _isLive = live;
        _isLooping = live;
        _resolving = false;
      });
    } catch (e) {
      adapter.state.removeListener(_onAdapterStateChanged);
      if (_adapter == adapter) _adapter = null;
      await adapter.dispose();
      if (!_disposed && mounted) {
        if (!_retriedMidPlayback && widget.streamResolver == null) {
          _retriedMidPlayback = true;
          PoTokenManager.instance.invalidate(
            videoId: targetVideo.id,
            reason: 'video_open_exception',
          );
          DirectYouTubeVideoResolver.instance.evict(targetVideo.id);
          unawaited(_resolveAndPlay(forceRefresh: true, resumePosition: resumePosition));
          return;
        }
        setState(() {
          _resolving = false;
          _failed = true;
          _errorMessage = e.toString();
        });
      }
    }
  }

  Future<void> _playAtIndex(int index) async {
    if (index < 0 || index >= _queue.length) return;
    setState(() {
      _currentIndex = index;
      _isLive = _queue[index].live;
    });
    await _resolveAndPlay();
  }

  void _togglePlay() {
    final a = _adapter;
    if (a == null) return;
    if (a.state.value.playing) {
      unawaited(a.pause());
    } else {
      unawaited(a.play());
    }
  }

  void _seekTo(Duration pos) {
    final a = _adapter;
    if (a == null || _isLive) return;
    final dur = a.state.value.duration;
    final clamped = pos < Duration.zero
        ? Duration.zero
        : (dur > Duration.zero && pos > dur ? dur : pos);
    unawaited(a.seekTo(clamped));
  }

  void _seekBy(Duration delta) {
    final a = _adapter;
    if (a == null || _isLive) return;
    _seekTo(a.state.value.position + delta);
  }

  void _setSpeed(double speed) {
    final a = _adapter;
    if (a == null || _isLive) return;
    unawaited(a.setPlaybackSpeed(speed.clamp(0.25, 2.0)));
  }

  void _setVolume(double volume) {
    final a = _adapter;
    if (a == null) return;
    final clamped = volume.clamp(0.0, 1.0);
    if (clamped > 0.01) {
      _lastNonZeroVolume = clamped;
    }
    unawaited(a.setVolume(clamped));
  }

  void _toggleMute() {
    final a = _adapter;
    if (a == null) return;
    if (a.state.value.volume > 0.01) {
      _lastNonZeroVolume = a.state.value.volume;
      unawaited(a.setVolume(0.0));
    } else {
      unawaited(a.setVolume(_lastNonZeroVolume > 0.05 ? _lastNonZeroVolume : 1.0));
    }
  }

  void _toggleLoop() {
    final next = !_isLooping;
    setState(() => _isLooping = next);
    unawaited(_adapter?.setLooping(next));
  }

  void _toggleFit() {
    setState(() {
      _fit = _fit == BoxFit.contain ? BoxFit.cover : BoxFit.contain;
    });
  }

  Future<void> _toggleFullscreen() async {
    final next = !_isFullscreen;
    setState(() => _isFullscreen = next);
    await _applyFullscreen(next);
  }

  Future<void> _applyFullscreen(bool enter) async {
    if (kIsWeb) return;
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        if (enter) {
          await SystemChrome.setPreferredOrientations([
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        } else {
          await SystemChrome.setPreferredOrientations([
            DeviceOrientation.portraitUp,
            DeviceOrientation.portraitDown,
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        }
      } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        await windowManager.setFullScreen(enter);
      }
    } catch (_) {}
  }

  void _download() {
    final v = _currentVideo;
    YoutubeRepository.instance.download(v.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Downloading "${v.title}"...')),
      );
    }
  }

  Future<void> _openExternal() async {
    final v = _currentVideo;
    final uri = Uri.parse('https://www.youtube.com/watch?v=${Uri.encodeComponent(v.id)}');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open video in browser')),
        );
      }
    }
  }

  void _stepSpeed(int direction) {
    final a = _adapter;
    if (a == null || _isLive) return;
    const opts = RevancedVideoControls.speedOptions;
    final current = a.state.value.speed;
    var nearest = 0;
    var bestDiff = 999.0;
    for (var i = 0; i < opts.length; i++) {
      final diff = (opts[i] - current).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        nearest = i;
      }
    }
    final nextIdx = (nearest + direction).clamp(0, opts.length - 1);
    _setSpeed(opts[nextIdx]);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK) {
      _togglePlay();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekBy(const Duration(seconds: -5));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekBy(const Duration(seconds: 5));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyJ) {
      _seekBy(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyL) {
      _seekBy(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final v = _adapter?.state.value.volume ?? 1.0;
      _setVolume(v + 0.1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      final v = _adapter?.state.value.volume ?? 1.0;
      _setVolume(v - 0.1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      unawaited(_toggleFullscreen());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.comma && shift) {
      _stepSpeed(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.period && shift) {
      _stepSpeed(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_isFullscreen) {
        unawaited(_toggleFullscreen());
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  PreferredSizeWidget _buildFallbackAppBar(AppSkin skin) {
    final v = _currentVideo;
    return AppBar(
      backgroundColor: skin.bg0,
      elevation: 0,
      iconTheme: IconThemeData(color: skin.fg),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            v.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: skin.fg,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          Row(
            children: [
              if (_isLive) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: skin.red,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    'LIVE',
                    style: TextStyle(
                      color: LifeTokens.contrastOn(skin.red),
                      fontSize: 9.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (v.uploader.isNotEmpty)
                Expanded(
                  child: Text(
                    v.uploader,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: skin.textMuted, fontSize: 11.5),
                  ),
                ),
            ],
          ),
        ],
      ),
      actions: [
        IconButton(
          tooltip: 'Open on YouTube',
          icon: Icon(Icons.open_in_new_rounded, color: skin.fg),
          onPressed: _openExternal,
        ),
        IconButton(
          tooltip: 'Download',
          icon: Icon(Icons.download_rounded, color: skin.fg),
          onPressed: _download,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final adapter = _adapter;
    final showPlayer = !_resolving && !_failed && adapter != null;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: showPlayer ? null : _buildFallbackAppBar(skin),
        body: showPlayer
            ? ValueListenableBuilder<YoutubePlaybackSnapshot>(
                valueListenable: adapter.state,
                builder: (context, snap, _) {
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: Colors.black,
                        child: adapter.buildVideoView(fit: _fit),
                      ),
                      RevancedVideoControls(
                        snapshot: snap,
                        title: _currentVideo.title,
                        uploader: _currentVideo.uploader,
                        isLive: _isLive,
                        isLooping: _isLooping,
                        isFullscreen: _isFullscreen,
                        fit: _fit,
                        hasPrevious: _hasPrevious,
                        hasNext: _hasNext,
                        onBack: () => Navigator.of(context).maybePop(),
                        onTogglePlay: _togglePlay,
                        onSeekTo: _seekTo,
                        onSeekBy: _seekBy,
                        onSetSpeed: _setSpeed,
                        onSetVolume: _setVolume,
                        onToggleLoop: _toggleLoop,
                        onToggleFit: _toggleFit,
                        onToggleFullscreen: () => unawaited(_toggleFullscreen()),
                        onDownload: _download,
                        onOpenExternal: () => unawaited(_openExternal()),
                        onPrevious: _hasPrevious
                            ? () => unawaited(_playAtIndex(_currentIndex - 1))
                            : null,
                        onNext: _hasNext
                            ? () => unawaited(_playAtIndex(_currentIndex + 1))
                            : null,
                      ),
                    ],
                  );
                },
              )
            : Center(
                child: _resolving
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: skin.accent),
                          const SizedBox(height: LifeTokens.s12),
                          Text(
                            'Resolving video stream...',
                            style: TextStyle(
                              color: skin.textMuted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      )
                    : Padding(
                        padding: const EdgeInsets.all(LifeTokens.s24),
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 460),
                          padding: const EdgeInsets.all(LifeTokens.s20),
                          decoration: BoxDecoration(
                            color: skin.bg1,
                            borderRadius: BorderRadius.circular(LifeTokens.r16),
                            border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.play_disabled_rounded,
                                color: skin.textMuted,
                                size: 48,
                              ),
                              const SizedBox(height: LifeTokens.s12),
                              Text(
                                'Could not play this video',
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (_errorMessage.isNotEmpty) ...[
                                const SizedBox(height: LifeTokens.s8),
                                Text(
                                  _errorMessage,
                                  textAlign: TextAlign.center,
                                  maxLines: 4,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 12,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                              const SizedBox(height: LifeTokens.s16),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                alignment: WrapAlignment.center,
                                children: [
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: skin.accent,
                                      foregroundColor: LifeTokens.contrastOn(skin.accent),
                                    ),
                                    onPressed: _resolveAndPlay,
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const Text('Retry'),
                                  ),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: skin.fg,
                                      side: BorderSide(color: skin.fg.withValues(alpha: 0.2)),
                                    ),
                                    onPressed: _openExternal,
                                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                                    label: const Text('Open on YouTube'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
      ),
    );
  }
}