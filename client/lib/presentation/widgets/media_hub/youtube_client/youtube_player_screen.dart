import 'dart:async';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import '../../../../api_client.dart';
import '../../../../core/domain_repositories.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';

class YoutubePlayerScreen extends StatefulWidget {
  final YoutubeVideo video;
  const YoutubePlayerScreen({super.key, required this.video});

  @override
  State<YoutubePlayerScreen> createState() => _YoutubePlayerScreenState();
}

class _YoutubePlayerScreenState extends State<YoutubePlayerScreen> {
  VideoPlayerController? _controller;
  bool _resolving = true;
  bool _failed = false;
  bool _showControls = true;
  bool _isLive = false;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _isLive = widget.video.live;
    _resolveAndPlay();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller?.removeListener(_onControllerUpdate);
    _controller?.dispose();
    super.dispose();
  }

  void _onControllerUpdate() {
    if (mounted) setState(() {});
  }

  void _scheduleHideControls() {
    _hideTimer?.cancel();
    if (_controller?.value.isPlaying == true) {
      _hideTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && _controller?.value.isPlaying == true) {
          setState(() => _showControls = false);
        }
      });
    }
  }

  Future<void> _resolveAndPlay() async {
    setState(() {
      _resolving = true;
      _failed = false;
    });

    final meta = await YoutubeRepository.instance.streams(widget.video.id);
    if (!mounted) return;

    final live = meta.live || (widget.video.live && meta.hls.isNotEmpty);
    String url;
    if (live) {
      url = meta.hls;
    } else if (meta.streamUrl.isNotEmpty) {
      url = meta.streamUrl.startsWith('/')
          ? '${ApiClient.instance.daemonUrl}${meta.streamUrl}'
          : meta.streamUrl;
    } else if (meta.mp4.isNotEmpty) {
      url = meta.mp4;
    } else {
      url = '';
    }
    if (url.isEmpty) {
      setState(() {
        _resolving = false;
        _failed = true;
      });
      return;
    }

    final controller = VideoPlayerController.networkUrl(Uri.parse(url));
    try {
      await controller.initialize();
      if (!mounted) {
        controller.dispose();
        return;
      }
      controller.addListener(_onControllerUpdate);
      await controller.setLooping(live);
      await controller.play();
      setState(() {
        _controller = controller;
        _isLive = live;
        _resolving = false;
        _showControls = true;
      });
      _scheduleHideControls();
    } catch (_) {
      controller.dispose();
      if (mounted) {
        setState(() {
          _resolving = false;
          _failed = true;
        });
      }
    }
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _scheduleHideControls();
  }

  void _togglePlay() {
    final c = _controller;
    if (c == null) return;
    if (c.value.isPlaying) {
      c.pause();
      _hideTimer?.cancel();
      setState(() => _showControls = true);
    } else {
      c.play();
      _scheduleHideControls();
    }
  }

  void _seekBy(Duration delta) {
    final c = _controller;
    if (c == null || _isLive) return;
    final target = c.value.position + delta;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > c.value.duration ? c.value.duration : target);
    c.seekTo(clamped);
    _scheduleHideControls();
  }

  String _fmt(Duration d) {
    final total = d.inSeconds.clamp(0, 86400 * 10);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final c = _controller;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: skin.bg0,
        elevation: 0,
        iconTheme: IconThemeData(color: skin.fg),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.video.title,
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
                if (widget.video.uploader.isNotEmpty)
                  Expanded(
                    child: Text(
                      widget.video.uploader,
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
            tooltip: 'Download',
            icon: Icon(Icons.download_rounded, color: skin.fg),
            onPressed: () {
              YoutubeRepository.instance.download(widget.video.id);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Downloading "${widget.video.title}"...')),
              );
            },
          ),
        ],
      ),
      body: Center(
        child: _resolving
            ? CircularProgressIndicator(color: skin.accent)
            : _failed
                ? Padding(
                    padding: const EdgeInsets.all(LifeTokens.s24),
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
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: LifeTokens.s12),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: skin.accent,
                            foregroundColor: LifeTokens.contrastOn(skin.accent),
                          ),
                          onPressed: _resolveAndPlay,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  )
                : c == null || !c.value.isInitialized
                    ? CircularProgressIndicator(color: skin.accent)
                    : GestureDetector(
                        onTap: _toggleControls,
                        behavior: HitTestBehavior.opaque,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            AspectRatio(
                              aspectRatio: c.value.aspectRatio > 0
                                  ? c.value.aspectRatio
                                  : 16 / 9,
                              child: VideoPlayer(c),
                            ),
                            if (_showControls)
                              Positioned.fill(
                                child: Container(
                                  color: Colors.black.withValues(alpha: 0.35),
                                  child: Column(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      const SizedBox(height: 16),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          if (!_isLive)
                                            IconButton(
                                              iconSize: 34,
                                              color: Colors.white,
                                              onPressed: () => _seekBy(
                                                  const Duration(seconds: -10)),
                                              icon: const Icon(
                                                  Icons.replay_10_rounded),
                                            ),
                                          const SizedBox(width: 24),
                                          IconButton(
                                            iconSize: 58,
                                            color: Colors.white,
                                            onPressed: _togglePlay,
                                            icon: Icon(
                                              c.value.isPlaying
                                                  ? Icons
                                                      .pause_circle_filled_rounded
                                                  : Icons
                                                      .play_circle_filled_rounded,
                                            ),
                                          ),
                                          const SizedBox(width: 24),
                                          if (!_isLive)
                                            IconButton(
                                              iconSize: 34,
                                              color: Colors.white,
                                              onPressed: () => _seekBy(
                                                  const Duration(seconds: 10)),
                                              icon: const Icon(
                                                  Icons.forward_10_rounded),
                                            ),
                                        ],
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            16, 0, 16, 12),
                                        child: _isLive
                                            ? Row(
                                                children: [
                                                  Container(
                                                    width: 8,
                                                    height: 8,
                                                    decoration: BoxDecoration(
                                                      color: skin.red,
                                                      shape: BoxShape.circle,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  const Text(
                                                    'LIVE STREAM',
                                                    style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ],
                                              )
                                            : Column(
                                                children: [
                                                  SliderTheme(
                                                    data: SliderTheme.of(
                                                            context)
                                                        .copyWith(
                                                      activeTrackColor:
                                                          skin.red,
                                                      inactiveTrackColor:
                                                          Colors.white24,
                                                      thumbColor: skin.red,
                                                      trackHeight: 3,
                                                      thumbShape:
                                                          const RoundSliderThumbShape(
                                                        enabledThumbRadius: 6,
                                                      ),
                                                    ),
                                                    child: Slider(
                                                      value: c
                                                          .value.position.inMilliseconds
                                                          .clamp(
                                                            0,
                                                            c.value.duration
                                                                        .inMilliseconds >
                                                                    0
                                                                ? c.value.duration
                                                                    .inMilliseconds
                                                                : 1,
                                                          )
                                                          .toDouble(),
                                                      max: (c.value.duration
                                                                  .inMilliseconds >
                                                              0
                                                          ? c.value.duration
                                                              .inMilliseconds
                                                          : 1)
                                                          .toDouble(),
                                                      onChanged: (v) {
                                                        c.seekTo(Duration(
                                                            milliseconds:
                                                                v.round()));
                                                        _scheduleHideControls();
                                                      },
                                                    ),
                                                  ),
                                                  Row(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .spaceBetween,
                                                    children: [
                                                      Text(
                                                        _fmt(c.value.position),
                                                        style: const TextStyle(
                                                          color: Colors.white70,
                                                          fontSize: 11.5,
                                                        ),
                                                      ),
                                                      Text(
                                                        _fmt(c.value.duration),
                                                        style: const TextStyle(
                                                          color: Colors.white70,
                                                          fontSize: 11.5,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ],
                                              ),
                                      ),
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
}