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
import '../music_library/music_formatters.dart';
import 'revanced_video_controls.dart';
import 'youtube_channel_page.dart';
import 'youtube_playback_coordinator.dart';
import 'youtube_player_controller_adapter.dart';
import 'youtube_revanced_settings.dart';

/// 100% Authentic YouTube + YouTube ReVanced Watch Page & Fullscreen Player,
/// styled with the active LifeOS [AppSkin].
class YoutubePlayerScreen extends StatefulWidget {
  const YoutubePlayerScreen({
    super.key,
    required this.video,
    this.playlist,
    this.initialIndex = 0,
    this.adapterFactory,
    this.streamResolver,
    this.resumeSession,
  });

  final YoutubeVideo video;
  final List<YoutubeVideo>? playlist;
  final int initialIndex;
  final YoutubePlaybackAdapter Function()? adapterFactory;
  final Future<YoutubeStreamMeta> Function(String videoId)? streamResolver;
  final MinimizedYoutubeSession? resumeSession;

  @override
  State<YoutubePlayerScreen> createState() => _YoutubePlayerScreenState();
}

class _YoutubePlayerScreenState extends State<YoutubePlayerScreen>
    with SingleTickerProviderStateMixin {
  final FocusNode _focusNode = FocusNode();
  YoutubePlaybackAdapter? _adapter;
  late List<YoutubeVideo> _queue;
  late int _currentIndex;

  int _resolveGen = 0;
  double _minimizeDragDy = 0.0;
  double _minimizeSpringFrom = 0.0;
  late final AnimationController _minimizeSpringCtrl;

  bool _resolving = true;
  bool _failed = false;
  String _errorMessage = '';
  bool _isLive = false;
  bool _isLooping = false;
  bool _isFullscreen = false;
  bool _audioOnly = false;
  BoxFit _fit = BoxFit.contain;
  bool _disposed = false;
  bool _minimizedToCoordinator = false;
  bool _autoAdvancing = false;
  bool _retriedMidPlayback = false;
  Duration _lastValidPosition = Duration.zero;
  double _lastNonZeroVolume = 1.0;

  // Multi-quality & Captions state
  String _activeQualityLabel = 'Auto';
  List<VideoQualityOption> _qualities = const [];
  List<YoutubeCaptionTrack> _captionTracks = const [];
  YoutubeCaptionTrack? _activeCaptionTrack;
  List<YoutubeCaptionCue> _captionCues = const [];
  bool _captionsEnabled = false;
  Map<String, String>? _streamHeaders;
  DateTime? _streamExpiresAt;

  // Watch metadata, SponsorBlock, Return YouTube Dislike, DeArrow, Engagement, Comments
  YoutubeWatchDetails? _watchDetails;
  List<SponsorBlockSegment> _sponsorSegments = const [];
  ReturnYouTubeDislikeData? _rydData;
  DeArrowData? _deArrow;
  String _likeStatus = ''; // LIKE, DISLIKE, ''
  bool _isSubscribed = false;
  bool _descriptionExpanded = false;
  List<YoutubeComment> _comments = const [];
  String _commentsContinuation = '';
  bool _commentsLoading = false;

  // SponsorBlock live tracking
  final Set<String> _skippedSponsorUuids = {};
  SponsorBlockSegment? _activeManualSkipSegment;
  String? _skippedToastLabel;
  Duration? _undoSkipPosition;
  Timer? _skipToastTimer;
  int _lastProgressSavedSec = -1;

  YoutubeVideo get _currentVideo => _queue[_currentIndex];
  bool get _hasPrevious => _currentIndex > 0;
  bool get _hasNext =>
      _currentIndex + 1 < _queue.length ||
      ((_watchDetails?.related.isNotEmpty ?? false) &&
          YoutubeRevancedSettings.instance.autoplayNext);

  bool get _isTestMode => widget.streamResolver != null;

  @override
  void initState() {
    super.initState();
    _minimizeSpringCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (!mounted) return;
        final t = Curves.easeOutCubic.transform(_minimizeSpringCtrl.value);
        setState(() {
          _minimizeDragDy = _minimizeSpringFrom * (1.0 - t);
        });
      });
    unawaited(YoutubeRevancedSettings.instance.ensureLoaded());
    _descriptionExpanded =
        YoutubeRevancedSettings.instance.autoExpandDescription;

    final resumed = widget.resumeSession;
    if (resumed != null) {
      _queue = List<YoutubeVideo>.from(resumed.queue);
      _currentIndex = resumed.currentIndex.clamp(0, _queue.length - 1);
      _adapter = resumed.adapter;
      _adapter!.state.addListener(_onAdapterStateChanged);
      _isLive = resumed.isLive;
      _isLooping = resumed.isLooping;
      _audioOnly = resumed.audioOnly;
      _activeQualityLabel = resumed.activeQualityLabel;
      _qualities = resumed.qualities;
      _captionTracks = resumed.captions;
      _streamHeaders = resumed.streamHeaders;
      _streamExpiresAt = resumed.streamExpiresAt;
      _watchDetails = resumed.watchDetails;
      _sponsorSegments = resumed.sponsorSegments;
      _rydData = resumed.rydData;
      _likeStatus = resumed.watchDetails?.likeStatus ?? '';
      _isSubscribed = resumed.watchDetails?.isSubscribed ?? false;
      _resolving = false;
      _failed = false;
    } else {
      // Dispose any existing minimized player before opening a new video
      if (YoutubePlaybackCoordinator.instance.hasMinimized) {
        unawaited(YoutubePlaybackCoordinator.instance.closeAndDispose());
      }
      if (widget.playlist != null && widget.playlist!.isNotEmpty) {
        _queue = List<YoutubeVideo>.from(widget.playlist!);
        _currentIndex = widget.initialIndex.clamp(0, _queue.length - 1);
      } else {
        _queue = [widget.video];
        _currentIndex = 0;
      }
      _isLive = _currentVideo.live;
      _resolveAndPlay();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _resolveGen++;
    _skipToastTimer?.cancel();
    _minimizeSpringCtrl.dispose();
    _focusNode.dispose();
    final adapter = _adapter;
    _adapter = null;
    if (adapter != null) {
      adapter.state.removeListener(_onAdapterStateChanged);
      if (!_minimizedToCoordinator) {
        unawaited(adapter.dispose());
      }
    }
    if (_isFullscreen) {
      unawaited(_applyFullscreen(false));
    }
    super.dispose();
  }

  void _minimizeToMiniPlayer() {
    final adapter = _adapter;
    if (adapter == null || _resolving || _failed) {
      Navigator.of(context).maybePop();
      return;
    }
    _minimizedToCoordinator = true;
    adapter.state.removeListener(_onAdapterStateChanged);
    YoutubePlaybackCoordinator.instance.dockMinimized(
      MinimizedYoutubeSession(
        adapter: adapter,
        queue: List<YoutubeVideo>.from(_queue),
        currentIndex: _currentIndex,
        isLive: _isLive,
        isLooping: _isLooping,
        audioOnly: _audioOnly,
        activeQualityLabel: _activeQualityLabel,
        qualities: _qualities,
        captions: _captionTracks,
        streamHeaders: _streamHeaders,
        streamExpiresAt: _streamExpiresAt,
        watchDetails: _watchDetails,
        sponsorSegments: _sponsorSegments,
        rydData: _rydData,
      ),
    );
    if (_isFullscreen) {
      unawaited(_applyFullscreen(false));
    }
    Navigator.of(context).pop();
  }

  void _handleMinimizeDragUpdate(double dy) {
    if (_isFullscreen || _disposed || !mounted) return;
    if (_minimizeSpringCtrl.isAnimating) {
      _minimizeSpringCtrl.stop();
    }
    final next = (_minimizeDragDy + dy).clamp(0.0, 320.0);
    if (next != _minimizeDragDy) {
      setState(() => _minimizeDragDy = next);
    }
  }

  void _handleMinimizeDragEnd(double velocity) {
    if (_isFullscreen || _disposed || !mounted) return;
    if (_minimizeDragDy > 100.0 || velocity > 600.0) {
      setState(() => _minimizeDragDy = 0.0);
      if (YoutubeRevancedSettings.instance.backgroundPlayback &&
          !_isTestMode &&
          !_resolving &&
          !_failed &&
          _adapter != null) {
        _minimizeToMiniPlayer();
      } else {
        Navigator.of(context).maybePop();
      }
      return;
    }
    _handleMinimizeDragCancel();
  }

  void _handleMinimizeDragCancel() {
    if (!mounted || _minimizeDragDy <= 0.01) return;
    _minimizeSpringFrom = _minimizeDragDy;
    _minimizeSpringCtrl.forward(from: 0.0);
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

    // Periodically save local watch progress every 5 seconds
    if (!_isTestMode && !_isLive && snap.duration > Duration.zero) {
      final sec = snap.position.inSeconds;
      if ((sec - _lastProgressSavedSec).abs() >= 5) {
        _lastProgressSavedSec = sec;
        YoutubeRevancedSettings.instance.saveWatchProgress(
          _currentVideo.id,
          snap.position,
          snap.duration,
        );
      }
    }

    // SponsorBlock evaluation
    if (!_isLive && snap.initialized && _sponsorSegments.isNotEmpty) {
      final settings = YoutubeRevancedSettings.instance;
      final decision = SponsorBlockEngine.evaluate(
        positionSec: snap.position.inMilliseconds / 1000.0,
        segments: _sponsorSegments,
        enabled: settings.sponsorBlockEnabled,
        actions: settings.categoryActions,
        skippedUuids: _skippedSponsorUuids,
      );
      if (decision.autoSkipSegment != null) {
        final seg = decision.autoSkipSegment!;
        _skippedSponsorUuids.add(seg.uuid);
        _undoSkipPosition = Duration(milliseconds: (seg.start * 1000).round());
        settings.recordSponsorSkip(seg.end - seg.start);
        unawaited(_adapter?.seekTo(Duration(milliseconds: (seg.end * 1000).round())));
        if (settings.sbShowSkipToast) {
          _showSponsorSkippedToast('Skipped ${seg.displayName}');
        }
      }
      if (_activeManualSkipSegment?.uuid != decision.manualSkipSegment?.uuid) {
        setState(() {
          _activeManualSkipSegment = decision.manualSkipSegment;
        });
      }
    } else if (_activeManualSkipSegment != null) {
      setState(() => _activeManualSkipSegment = null);
    }

    if (snap.errorMessage != null && snap.errorMessage!.isNotEmpty && !_failed) {
      // Wait for in-flight _resolveAndPlay() to handle open-time errors directly
      // so we never trigger overlapping retries or orphaned adapters.
      if (_resolving) return;
      if (!_retriedMidPlayback && !_isTestMode) {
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

    if (snap.completed && !_isLive && !_isLooping && !_autoAdvancing) {
      if (_currentIndex + 1 < _queue.length) {
        _autoAdvancing = true;
        unawaited(_playAtIndex(_currentIndex + 1));
      } else if (YoutubeRevancedSettings.instance.autoplayNext &&
          (_watchDetails?.related.isNotEmpty ?? false)) {
        _autoAdvancing = true;
        unawaited(_playRelatedVideo(_watchDetails!.related.first));
      }
    }
  }

  void _showSponsorSkippedToast(String label) {
    _skipToastTimer?.cancel();
    final sec =
        YoutubeRevancedSettings.instance.sbToastDurationSeconds.clamp(2, 10);
    setState(() => _skippedToastLabel = label);
    _skipToastTimer = Timer(Duration(seconds: sec), () {
      if (mounted) {
        setState(() => _skippedToastLabel = null);
      }
    });
  }

  void _undoSponsorSkip() {
    final pos = _undoSkipPosition;
    _skipToastTimer?.cancel();
    setState(() => _skippedToastLabel = null);
    if (pos != null) {
      _seekTo(pos);
    }
  }

  void _manualSkipCurrentSegment() {
    final seg = _activeManualSkipSegment;
    if (seg == null) return;
    _skippedSponsorUuids.add(seg.uuid);
    _undoSkipPosition = Duration(milliseconds: (seg.start * 1000).round());
    YoutubeRevancedSettings.instance.recordSponsorSkip(seg.end - seg.start);
    setState(() => _activeManualSkipSegment = null);
    _seekTo(Duration(milliseconds: (seg.end * 1000).round()));
    if (YoutubeRevancedSettings.instance.sbShowSkipToast) {
      _showSponsorSkippedToast('Skipped ${seg.displayName}');
    }
  }

  String? _activeSubtitleFor(Duration position) {
    if (!_captionsEnabled || _captionCues.isEmpty) return null;
    final ms = position.inMilliseconds;
    for (final cue in _captionCues) {
      if (ms >= cue.startMs && ms <= cue.endMs) {
        return cue.text;
      }
    }
    return null;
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

  List<VideoQualityOption> _qualitiesFromServerMeta(YoutubeStreamMeta meta) {
    final out = <VideoQualityOption>[];
    for (final q in meta.qualities) {
      final resolvedUrl = q.isHls
          ? q.url
          : (q.streamUrl.isNotEmpty
              ? (q.streamUrl.startsWith('/')
                  ? '${ApiClient.instance.daemonUrl}${q.streamUrl}'
                  : q.streamUrl)
              : q.url);
      if (resolvedUrl.isEmpty) continue;
      out.add(VideoQualityOption(
        label: q.label.isNotEmpty ? q.label : (q.height > 0 ? '${q.height}p' : 'Auto'),
        height: q.height,
        url: resolvedUrl,
        isHls: q.isHls,
        audioOnly: q.audioOnly,
        itag: q.itag,
      ));
    }
    return out;
  }

  Future<void> _fetchEnrichmentData(String videoId) async {
    if (_isTestMode) return;
    final settings = YoutubeRevancedSettings.instance;
    final results = await Future.wait<dynamic>([
      YoutubeRepository.instance.fetchWatchDetails(videoId),
      settings.sponsorBlockEnabled
          ? YoutubeRepository.instance.fetchSponsorBlock(videoId)
          : Future.value(const <SponsorBlockSegment>[]),
      settings.rydEnabled
          ? YoutubeRepository.instance.fetchRyd(videoId)
          : Future.value(null),
      settings.deArrowEnabled
          ? YoutubeRepository.instance.fetchDeArrow(videoId)
          : Future.value(null),
    ]);
    if (_disposed || !mounted || _currentVideo.id != videoId) return;
    final details = results[0] as YoutubeWatchDetails?;
    final segments = results[1] as List<SponsorBlockSegment>;
    final ryd = results[2] as ReturnYouTubeDislikeData?;
    final deArrow = results[3] as DeArrowData?;

    setState(() {
      _watchDetails = details;
      _sponsorSegments = segments;
      _rydData = ryd;
      _deArrow = deArrow;
      if (details != null) {
        _likeStatus = details.likeStatus;
        _isSubscribed = details.isSubscribed;
      }
    });
  }

  VideoQualityOption? _pickPreferredQuality(
    List<VideoQualityOption> qualities,
    YoutubeRevancedSettings s,
  ) {
    if (qualities.isEmpty) return null;
    if (s.audioOnlyDefault) {
      final audio = qualities.where((q) => q.audioOnly).firstOrNull;
      if (audio != null) return audio;
    }
    if (s.defaultQuality == 'Auto') return null;
    final matches = qualities.where((q) => q.label == s.defaultQuality).toList();
    if (matches.isEmpty) return null;
    if (s.preferredCodec != 'Auto') {
      final codecHint = s.preferredCodec == 'VP9' ? 'vp' : 'avc';
      final codecMatch = matches
          .where((q) => q.label.toLowerCase().contains(codecHint))
          .firstOrNull;
      if (codecMatch != null) return codecMatch;
    }
    return matches.first;
  }

  Future<void> _resolveAndPlay({
    bool forceRefresh = false,
    Duration? resumePosition,
    VideoQualityOption? explicitQuality,
  }) async {
    final gen = ++_resolveGen;
    final targetVideo = _currentVideo;
    final settings = YoutubeRevancedSettings.instance;
    if (!_isTestMode) {
      YoutubePlaybackCoordinator.pauseMusicIfPlaying();
      settings.recordWatchedVideo(targetVideo);
    }

    final old = _adapter;
    _adapter = null;
    if (old != null) {
      old.state.removeListener(_onAdapterStateChanged);
    }

    setState(() {
      _resolving = true;
      _failed = false;
      _errorMessage = '';
      _autoAdvancing = false;
      _activeManualSkipSegment = null;
      _skippedToastLabel = null;
      if (!forceRefresh && explicitQuality == null) {
        _retriedMidPlayback = false;
        _lastValidPosition = Duration.zero;
        _lastProgressSavedSec = -1;
        _skippedSponsorUuids.clear();
        _watchDetails = null;
        _sponsorSegments = const [];
        _rydData = null;
        _deArrow = null;
        _comments = const [];
        _commentsContinuation = '';
        _descriptionExpanded = settings.autoExpandDescription;
        _captionsEnabled = false;
        _activeCaptionTrack = null;
        _captionCues = const [];
        _audioOnly = false;
      }
    });

    if (explicitQuality == null && !forceRefresh) {
      unawaited(_fetchEnrichmentData(targetVideo.id));
    }

    if (old != null) {
      await old.dispose();
    }
    if (_disposed || !mounted || gen != _resolveGen || _currentVideo.id != targetVideo.id) {
      return;
    }

    String url = '';
    bool live = targetVideo.live;
    Map<String, String>? headers;
    String fallbackError = '';
    String qualityLabel = _activeQualityLabel;
    bool selectedAudioOnly = explicitQuality?.audioOnly ?? false;

    if (explicitQuality != null) {
      live = false;
      qualityLabel = explicitQuality.label;
      headers = _streamHeaders;
      if (explicitQuality.isDashMpd) {
        url = await DirectYouTubeVideoResolver.instance
                .registerQualityDashMpd(
                  explicitQuality,
                  expiresAt: _streamExpiresAt ??
                      DateTime.now().toUtc().add(const Duration(hours: 2)),
                )
                .timeout(const Duration(seconds: 3), onTimeout: () => null) ??
            '';
      } else {
        url = explicitQuality.url;
      }
    } else {
      // 1. Resolve directly on device first via concurrent InnerTube racing
      if (!_isTestMode && !kIsWeb) {
        try {
          final direct = await DirectYouTubeVideoResolver.instance
              .resolve(targetVideo.id, forceRefresh: forceRefresh)
              .timeout(const Duration(seconds: 8));
          if (gen != _resolveGen || _disposed || !mounted) return;
          if (direct != null && direct.url.isNotEmpty) {
            url = direct.url;
            live = direct.isLive;
            headers = direct.headers;
            qualityLabel = direct.qualityLabel.isNotEmpty ? direct.qualityLabel : 'Auto';
            _qualities = direct.qualities;
            _captionTracks = direct.captions;
            _streamHeaders = direct.headers;
            _streamExpiresAt = direct.expiresAt;

            // Honor user preferred quality, codec & audio-only default
            if (!live && direct.qualities.isNotEmpty) {
              final preferred = _pickPreferredQuality(direct.qualities, settings);
              if (preferred != null) {
                final prefUrl = preferred.isDashMpd
                    ? await DirectYouTubeVideoResolver.instance
                        .registerQualityDashMpd(
                          preferred,
                          expiresAt: direct.expiresAt,
                        )
                        .timeout(const Duration(seconds: 3), onTimeout: () => null)
                    : preferred.url;
                if (prefUrl != null && prefUrl.isNotEmpty) {
                  url = prefUrl;
                  qualityLabel = preferred.label;
                  selectedAudioOnly = preferred.audioOnly;
                }
              }
            }
          }
        } catch (e) {
          debugPrint('YoutubePlayerScreen direct resolve note: $e');
        }
      }

      if (_disposed || !mounted || gen != _resolveGen || _currentVideo.id != targetVideo.id) {
        return;
      }

      // 2. Fallback to LifeOS daemon `/api/v1/youtube/streams` (or injected test resolver).
      if (url.isEmpty) {
        try {
          final resolver = widget.streamResolver ??
              (id) => YoutubeRepository.instance.streams(id, refresh: forceRefresh);
          final meta = await resolver(targetVideo.id)
              .timeout(const Duration(seconds: 15));
          if (_disposed || !mounted || gen != _resolveGen || _currentVideo.id != targetVideo.id) {
            return;
          }
          live = meta.live || (targetVideo.live && meta.hls.isNotEmpty);
          url = _resolveStreamUrl(meta, live);
          fallbackError = meta.error;
          if (meta.qualities.isNotEmpty) {
            _qualities = _qualitiesFromServerMeta(meta);
          }
          if (meta.captions.isNotEmpty) {
            _captionTracks = meta.captions;
          }
          qualityLabel = live
              ? 'LIVE'
              : (meta.hls.isNotEmpty && url == meta.hls ? 'Auto (HLS)' : 'Auto');
          if (!live && _qualities.isNotEmpty) {
            final preferred = _pickPreferredQuality(_qualities, settings);
            if (preferred != null) {
              url = preferred.url;
              qualityLabel = preferred.label;
              selectedAudioOnly = preferred.audioOnly;
            }
          }
        } on TimeoutException {
          fallbackError = 'Stream resolution timed out. Tap Retry to try again.';
        } catch (e) {
          fallbackError = 'Could not resolve stream: $e';
        }
      }
    }

    if (_disposed || !mounted || gen != _resolveGen || _currentVideo.id != targetVideo.id) {
      return;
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

    final effectiveResume = resumePosition ??
        (!_isTestMode && !live
            ? settings.getResumePosition(targetVideo.id)
            : null);

    try {
      await adapter
          .open(
            url,
            isLive: live,
            autoPlay: true,
            httpHeaders: headers,
          )
          .timeout(const Duration(seconds: 10));
      if (_disposed || !mounted || gen != _resolveGen || _adapter != adapter) {
        adapter.state.removeListener(_onAdapterStateChanged);
        await adapter.dispose();
        return;
      }
      if (!live) {
        if (effectiveResume != null &&
            effectiveResume > const Duration(seconds: 2)) {
          try {
            await adapter.seekTo(effectiveResume);
          } catch (_) {}
        }
        final targetSpeed = settings.speedForVideo(targetVideo.id);
        if ((targetSpeed - 1.0).abs() > 0.01) {
          try {
            await adapter.setPlaybackSpeed(targetSpeed);
          } catch (_) {}
        }
        if (settings.autoRepeatDefault) {
          try {
            await adapter.setLooping(true);
          } catch (_) {}
        }
      }
      final err = adapter.state.value.errorMessage;
      if (err != null && err.isNotEmpty) {
        if (!_retriedMidPlayback && !_isTestMode) {
          _retriedMidPlayback = true;
          PoTokenManager.instance.invalidate(
            videoId: targetVideo.id,
            reason: 'video_open_error',
          );
          DirectYouTubeVideoResolver.instance.evict(targetVideo.id);
          unawaited(
              _resolveAndPlay(forceRefresh: true, resumePosition: effectiveResume));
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
        _isLooping = live || settings.autoRepeatDefault;
        _activeQualityLabel = qualityLabel;
        _audioOnly = selectedAudioOnly;
        _resolving = false;
      });
      if (!_isTestMode &&
          settings.autoEnableCaptions &&
          _captionTracks.isNotEmpty &&
          !_captionsEnabled) {
        final prefLang = settings.preferredCaptionLang;
        final match = prefLang != 'auto'
            ? _captionTracks
                .where((t) => t.langCode.startsWith(prefLang))
                .firstOrNull
            : (_captionTracks
                    .where((t) => t.langCode.startsWith('en'))
                    .firstOrNull ??
                _captionTracks.first);
        if (match != null) {
          unawaited(_selectCaptionTrack(match));
        }
      }
    } catch (e) {
      adapter.state.removeListener(_onAdapterStateChanged);
      if (_adapter == adapter) _adapter = null;
      await adapter.dispose();
      if (!_disposed && mounted && gen == _resolveGen) {
        if (!_retriedMidPlayback && !_isTestMode) {
          _retriedMidPlayback = true;
          PoTokenManager.instance.invalidate(
            videoId: targetVideo.id,
            reason: 'video_open_exception',
          );
          DirectYouTubeVideoResolver.instance.evict(targetVideo.id);
          unawaited(
              _resolveAndPlay(forceRefresh: true, resumePosition: effectiveResume));
          return;
        }
        final msg = e is TimeoutException
            ? 'Video playback timed out while loading stream.'
            : e.toString();
        setState(() {
          _resolving = false;
          _failed = true;
          _errorMessage = msg;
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

  Future<void> _playRelatedVideo(YoutubeVideo video) async {
    setState(() {
      final existingIdx = _queue.indexWhere((v) => v.id == video.id);
      if (existingIdx >= 0) {
        _currentIndex = existingIdx;
      } else {
        _queue.insert(_currentIndex + 1, video);
        _currentIndex++;
      }
      _isLive = video.live;
    });
    await _resolveAndPlay();
  }

  Future<void> _switchQuality(VideoQualityOption option) async {
    final pos = _adapter?.state.value.position ?? _lastValidPosition;
    await _resolveAndPlay(
      explicitQuality: option,
      resumePosition: pos,
    );
  }

  Future<void> _toggleAudioOnly() async {
    final audioOpt = _qualities.where((q) => q.audioOnly).firstOrNull;
    if (_audioOnly) {
      final bestVideo = _qualities.where((q) => !q.audioOnly).firstOrNull;
      if (bestVideo != null) {
        await _switchQuality(bestVideo);
      }
      return;
    }
    if (audioOpt != null) {
      await _switchQuality(audioOpt);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 2),
            content: Text('Background Audio-Only mode enabled'),
          ),
        );
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 2),
            content: Text('Minimize player to keep playing audio in background'),
          ),
        );
      }
    }
  }

  Future<void> _toggleOrPickCaptions() async {
    if (_captionTracks.isEmpty) return;
    if (_captionsEnabled) {
      setState(() => _captionsEnabled = false);
      return;
    }
    final target = _activeCaptionTrack ??
        _captionTracks.where((t) => t.langCode.startsWith('en')).firstOrNull ??
        _captionTracks.first;
    await _selectCaptionTrack(target);
  }

  Future<void> _selectCaptionTrack(YoutubeCaptionTrack? track) async {
    if (track == null) {
      setState(() {
        _captionsEnabled = false;
        _activeCaptionTrack = null;
      });
      return;
    }
    setState(() {
      _activeCaptionTrack = track;
      _captionsEnabled = true;
    });
    final cues = await YoutubeRepository.instance.fetchCaptions(track.baseUrl);
    if (!mounted || _activeCaptionTrack?.baseUrl != track.baseUrl) return;
    setState(() => _captionCues = cues);
  }

  void _togglePlay() {
    final a = _adapter;
    if (a == null) return;
    if (a.state.value.playing) {
      unawaited(a.pause());
    } else {
      YoutubePlaybackCoordinator.pauseMusicIfPlaying();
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
    final clamped = speed.clamp(0.25, 3.0);
    YoutubeRevancedSettings.instance.recordVideoSpeed(_currentVideo.id, clamped);
    unawaited(a.setPlaybackSpeed(clamped));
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

  Future<void> _setLike(String target) async {
    final next = _likeStatus == target ? '' : target;
    setState(() => _likeStatus = next);
    final apiAction = next == 'LIKE'
        ? 'like'
        : (next == 'DISLIKE' ? 'dislike' : 'unlike');
    await YoutubeRepository.instance.performAction(apiAction, _currentVideo.id);
  }

  Future<void> _toggleSubscribe() async {
    final cid = (_watchDetails?.channelId.isNotEmpty ?? false)
        ? _watchDetails!.channelId
        : _currentVideo.channelId;
    if (cid.isEmpty) return;
    final next = !_isSubscribed;
    setState(() => _isSubscribed = next);
    final synced = await YoutubeRepository.instance
        .performAction(next ? 'subscribe' : 'unsubscribe', cid);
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

  Future<void> _toggleWatchLater() async {
    final added = YoutubeRevancedSettings.instance.toggleWatchLater(_currentVideo);
    await YoutubeRepository.instance.performAction(
      added ? 'watch_later_add' : 'watch_later_remove',
      _currentVideo.id,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(added ? 'Saved to Watch Later' : 'Removed from Watch Later'),
        ),
      );
    }
  }

  void _shareVideo() {
    final v = _currentVideo;
    final sec = _adapter?.state.value.position.inSeconds ?? 0;
    final url =
        YoutubeRevancedSettings.instance.formatShareUrl(v.id, seconds: sec);
    Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Copied link: $url')),
      );
    }
  }

  void _download({bool audioOnly = false}) {
    final v = _currentVideo;
    YoutubeRepository.instance.download(v.id, audioOnly: audioOnly);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            audioOnly
                ? 'Downloading audio for "${v.title}" to LifeOS Server...'
                : 'Downloading "${v.title}" to LifeOS Server...',
          ),
        ),
      );
    }
  }

  void _showDownloadOptions() {
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.video_file_rounded, color: skin.accent),
              title: Text('Download Video (MP4)', style: TextStyle(color: skin.fg)),
              subtitle: Text('Save to LifeOS server vault',
                  style: TextStyle(color: skin.textMuted, fontSize: 12)),
              onTap: () {
                Navigator.pop(ctx);
                _download(audioOnly: false);
              },
            ),
            ListTile(
              leading: Icon(Icons.audiotrack_rounded, color: skin.aqua),
              title: Text('Download Audio Only (M4A)', style: TextStyle(color: skin.fg)),
              subtitle: Text('Extract audio track to server vault',
                  style: TextStyle(color: skin.textMuted, fontSize: 12)),
              onTap: () {
                Navigator.pop(ctx);
                _download(audioOnly: true);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openExternal() async {
    final v = _currentVideo;
    final uri = Uri.parse(
        'https://www.youtube.com/watch?v=${Uri.encodeComponent(v.id)}');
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

  void _openChannel() {
    final cid = (_watchDetails?.channelId.isNotEmpty ?? false)
        ? _watchDetails!.channelId
        : _currentVideo.channelId;
    if (cid.isEmpty) return;
    final name = (_watchDetails?.channelName.isNotEmpty ?? false)
        ? _watchDetails!.channelName
        : _currentVideo.uploader;
    final avatar = (_watchDetails?.channelAvatar.isNotEmpty ?? false)
        ? _watchDetails!.channelAvatar
        : _currentVideo.channelAvatar;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => YoutubeChannelPage(
        channelId: cid,
        initialTitle: name,
        initialAvatar: avatar,
      ),
    ));
  }

  void _showQualityPicker() {
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Video Quality',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              if (_qualities.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'Playing $_activeQualityLabel (adaptive stream)',
                    style: TextStyle(color: skin.textMuted, fontSize: 13),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final q in _qualities)
                        ListTile(
                          dense: true,
                          leading: Icon(
                            q.audioOnly
                                ? Icons.headphones_rounded
                                : (q.isHls
                                    ? Icons.auto_awesome_rounded
                                    : Icons.high_quality_rounded),
                            color: q.label == _activeQualityLabel
                                ? skin.accent
                                : skin.textMuted,
                          ),
                          title: Text(
                            q.label,
                            style: TextStyle(
                              color: skin.fg,
                              fontWeight: q.label == _activeQualityLabel
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          trailing: q.label == _activeQualityLabel
                              ? Icon(Icons.check_rounded, color: skin.accent)
                              : null,
                          onTap: () {
                            Navigator.pop(ctx);
                            unawaited(_switchQuality(q));
                          },
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showCaptionsPicker() {
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Captions / Subtitles',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                dense: true,
                leading: Icon(Icons.closed_caption_disabled_rounded,
                    color: !_captionsEnabled ? skin.accent : skin.textMuted),
                title: Text('Off', style: TextStyle(color: skin.fg)),
                trailing: !_captionsEnabled
                    ? Icon(Icons.check_rounded, color: skin.accent)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_selectCaptionTrack(null));
                },
              ),
              for (final track in _captionTracks)
                ListTile(
                  dense: true,
                  leading: Icon(Icons.subtitles_rounded,
                      color: (_captionsEnabled &&
                              _activeCaptionTrack?.baseUrl == track.baseUrl)
                          ? skin.accent
                          : skin.textMuted),
                  title: Text(track.displayLabel,
                      style: TextStyle(color: skin.fg)),
                  trailing: (_captionsEnabled &&
                          _activeCaptionTrack?.baseUrl == track.baseUrl)
                      ? Icon(Icons.check_rounded, color: skin.accent)
                      : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_selectCaptionTrack(track));
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showPlayerSettingsSheet() {
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.high_quality_rounded, color: skin.fg),
                title: Text('Quality', style: TextStyle(color: skin.fg)),
                trailing: Text(_activeQualityLabel,
                    style: TextStyle(color: skin.textMuted, fontSize: 13)),
                onTap: () {
                  Navigator.pop(ctx);
                  _showQualityPicker();
                },
              ),
              if (_captionTracks.isNotEmpty)
                ListTile(
                  leading: Icon(Icons.closed_caption_rounded, color: skin.fg),
                  title: Text('Captions', style: TextStyle(color: skin.fg)),
                  trailing: Text(
                    _captionsEnabled
                        ? (_activeCaptionTrack?.displayLabel ?? 'On')
                        : 'Off',
                    style: TextStyle(color: skin.textMuted, fontSize: 13),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _showCaptionsPicker();
                  },
                ),
              ListTile(
                leading: Icon(
                  _isLooping ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                  color: _isLooping ? skin.accent : skin.fg,
                ),
                title: Text('Loop video', style: TextStyle(color: skin.fg)),
                trailing: Text(_isLooping ? 'On' : 'Off',
                    style: TextStyle(color: skin.textMuted, fontSize: 13)),
                onTap: () {
                  Navigator.pop(ctx);
                  _toggleLoop();
                },
              ),
              ListTile(
                leading: Icon(Icons.headphones_rounded,
                    color: _audioOnly ? skin.accent : skin.fg),
                title: Text('Audio-only mode', style: TextStyle(color: skin.fg)),
                trailing: Text(_audioOnly ? 'On' : 'Off',
                    style: TextStyle(color: skin.textMuted, fontSize: 13)),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_toggleAudioOnly());
                },
              ),
              ListTile(
                leading: const Icon(Icons.shield_rounded, color: Color(0xFF00D400)),
                title: Text('SponsorBlock (${_sponsorSegments.length} segments)',
                    style: TextStyle(color: skin.fg)),
                onTap: () {
                  Navigator.pop(ctx);
                  _showSponsorBlockSheet();
                },
              ),
              ListTile(
                leading: Icon(Icons.tune_rounded, color: skin.accent),
                title: Text('ReVanced Preferences',
                    style: TextStyle(color: skin.fg, fontWeight: FontWeight.w600)),
                onTap: () {
                  Navigator.pop(ctx);
                  RevancedSettingsSheet.show(context);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSponsorBlockSheet() {
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.shield_rounded,
                      color: Color(0xFF00D400), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'SponsorBlock Segments (${_sponsorSegments.length})',
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      RevancedSettingsSheet.show(context);
                    },
                    child: Text('Configure', style: TextStyle(color: skin.accent)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (_sponsorSegments.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'No community segments reported for this video yet.',
                    style: TextStyle(color: skin.textMuted, fontSize: 13),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _sponsorSegments.length,
                    itemBuilder: (_, i) {
                      final seg = _sponsorSegments[i];
                      final color =
                          YoutubeRevancedSettings.colorForCategory(seg.category);
                      return ListTile(
                        dense: true,
                        leading: Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        title: Text(seg.displayName,
                            style: TextStyle(
                                color: skin.fg, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          '${formatTrackDuration(seg.start)} → ${formatTrackDuration(seg.end)}',
                          style: TextStyle(color: skin.textMuted, fontSize: 12),
                        ),
                        trailing: TextButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _seekTo(Duration(
                                milliseconds: (seg.end * 1000).round()));
                          },
                          child: const Text('Skip to end'),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showChaptersSheet() {
    final chapters = _watchDetails?.chapters ?? const <YoutubeChapter>[];
    if (chapters.isEmpty) return;
    final skin = context.skin;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Chapters (${chapters.length})',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: chapters.length,
                  itemBuilder: (_, i) {
                    final ch = chapters[i];
                    return ListTile(
                      dense: true,
                      leading: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: skin.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          formatTrackDuration(ch.startSec.toDouble()),
                          style: TextStyle(
                            color: skin.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      title: Text(
                        ch.title,
                        style: TextStyle(color: skin.fg, fontSize: 13.5),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        _seekTo(ch.start);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openCommentsSheet() async {
    final skin = context.skin;
    if (_comments.isEmpty && !_commentsLoading) {
      unawaited(_loadMoreComments(reset: true));
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            Future<void> refresh({bool reset = false}) async {
              await _loadMoreComments(reset: reset);
              if (context.mounted) setModalState(() {});
            }

            if (_comments.isEmpty && _commentsLoading) {
              Future.delayed(const Duration(milliseconds: 500), () {
                if (context.mounted) setModalState(() {});
              });
            }

            return DraggableScrollableSheet(
              initialChildSize: 0.72,
              minChildSize: 0.45,
              maxChildSize: 0.94,
              expand: false,
              builder: (_, scrollCtrl) => Container(
                decoration: BoxDecoration(
                  color: skin.bg1,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        children: [
                          Text(
                            'Comments${(_watchDetails?.commentCount ?? '').isNotEmpty ? ' · ${_watchDetails!.commentCount}' : ''}',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            icon: Icon(Icons.close_rounded, color: skin.fg),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: skin.fg.withValues(alpha: 0.08)),
                    Expanded(
                      child: _commentsLoading && _comments.isEmpty
                          ? Center(
                              child: CircularProgressIndicator(
                                  color: skin.accent))
                          : _comments.isEmpty
                              ? Center(
                                  child: Text(
                                    'No comments available for this video',
                                    style: TextStyle(
                                        color: skin.textMuted, fontSize: 13),
                                  ),
                                )
                              : ListView.separated(
                                  controller: scrollCtrl,
                                  padding: const EdgeInsets.all(14),
                                  itemCount: _comments.length +
                                      (_commentsContinuation.isNotEmpty ? 1 : 0),
                                  separatorBuilder: (_, __) => Divider(
                                    height: 20,
                                    color: skin.fg.withValues(alpha: 0.06),
                                  ),
                                  itemBuilder: (_, i) {
                                    if (i >= _comments.length) {
                                      return Center(
                                        child: TextButton.icon(
                                          onPressed: _commentsLoading
                                              ? null
                                              : () => refresh(reset: false),
                                          icon: const Icon(Icons.expand_more_rounded),
                                          label: Text(_commentsLoading
                                              ? 'Loading...'
                                              : 'Load more comments'),
                                        ),
                                      );
                                    }
                                    return _buildCommentRow(_comments[i], skin);
                                  },
                                ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _loadMoreComments({required bool reset}) async {
    if (_commentsLoading) return;
    setState(() => _commentsLoading = true);
    final page = await YoutubeRepository.instance.fetchComments(
      videoId: reset ? _currentVideo.id : null,
      continuation: reset
          ? (_watchDetails?.commentsToken.isNotEmpty ?? false
              ? _watchDetails!.commentsToken
              : null)
          : _commentsContinuation,
    );
    if (!mounted) return;
    setState(() {
      if (reset) {
        _comments = page.comments;
      } else {
        final seen = _comments.map((c) => c.id).toSet();
        _comments = [
          ..._comments,
          ...page.comments.where((c) => !seen.contains(c.id)),
        ];
      }
      _commentsContinuation = page.continuation;
      _commentsLoading = false;
    });
  }

  void _stepSpeed(int direction) {
    final a = _adapter;
    if (a == null || _isLive) return;
    final opts = YoutubeRevancedSettings.instance.availableSpeedOptions;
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

  String _effectiveTitle() {
    final s = YoutubeRevancedSettings.instance;
    if (s.deArrowEnabled &&
        s.deArrowReplaceTitle &&
        _deArrow != null &&
        !_deArrow!.unavailable &&
        _deArrow!.title.isNotEmpty) {
      return _deArrow!.title;
    }
    return (_watchDetails?.title.isNotEmpty ?? false)
        ? _watchDetails!.title
        : _currentVideo.title;
  }

  Future<bool> _confirmExitIfNeeded() async {
    final s = YoutubeRevancedSettings.instance;
    final playing = _adapter?.state.value.playing ?? false;
    if (!s.confirmExitPlayer || !playing) return true;
    final shouldExit = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave video?'),
        content: const Text('Video is currently playing. Do you want to exit?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Exit'),
          ),
        ],
      ),
    );
    return shouldExit == true;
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
    if (key == LogicalKeyboardKey.keyC && _captionTracks.isNotEmpty) {
      unawaited(_toggleOrPickCaptions());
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

  Widget _buildPlayerStage(
    AppSkin skin, {
    required bool fullscreen,
  }) {
    final adapter = _adapter;
    final settings = YoutubeRevancedSettings.instance;

    if (_resolving) {
      return RepaintBoundary(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragUpdate: !fullscreen
              ? (d) => _handleMinimizeDragUpdate(d.primaryDelta ?? 0.0)
              : null,
          onVerticalDragEnd: !fullscreen
              ? (d) => _handleMinimizeDragEnd(d.primaryVelocity ?? 0.0)
              : null,
          onVerticalDragCancel: !fullscreen ? _handleMinimizeDragCancel : null,
          child: Container(
            color: Colors.black,
            child: Stack(
              children: [
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: skin.accent),
                      const SizedBox(height: LifeTokens.s12),
                      Text(
                        'Resolving video stream...',
                        style: TextStyle(color: skin.textMuted, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  top: 6,
                  left: 6,
                  child: IconButton(
                    icon: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: Colors.white70,
                      size: 28,
                    ),
                    tooltip: fullscreen ? 'Exit Fullscreen' : 'Back',
                    onPressed: () {
                      if (fullscreen) {
                        unawaited(_applyFullscreen(false));
                      } else {
                        Navigator.of(context).maybePop();
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_failed || adapter == null) {
      return RepaintBoundary(
        child: Container(
          color: Colors.black,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: LifeTokens.s12, vertical: LifeTokens.s8),
          child: SingleChildScrollView(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 460),
              padding: const EdgeInsets.symmetric(horizontal: LifeTokens.s12, vertical: 10),
              decoration: BoxDecoration(
                color: skin.bg1,
                borderRadius: BorderRadius.circular(LifeTokens.r12),
                border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.play_disabled_rounded, color: skin.textMuted, size: 28),
                  const SizedBox(height: LifeTokens.s4),
                  Text(
                    'Could not play this video',
                    style: TextStyle(
                      color: skin.fg,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (_errorMessage.isNotEmpty) ...[
                    const SizedBox(height: LifeTokens.s4),
                    Text(
                      _errorMessage,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                  const SizedBox(height: LifeTokens.s8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: skin.accent,
                          foregroundColor: LifeTokens.contrastOn(skin.accent),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        ),
                        onPressed: () => _resolveAndPlay(forceRefresh: true),
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('Retry', style: TextStyle(fontSize: 12.5)),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: skin.fg,
                          side: BorderSide(color: skin.fg.withValues(alpha: 0.2)),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        ),
                        onPressed: _openExternal,
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const Text('Open on YouTube', style: TextStyle(fontSize: 12.5)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final displayThumb = settings.deArrowEnabled &&
            settings.deArrowReplaceThumbnail &&
            _deArrow != null &&
            !_deArrow!.unavailable &&
            _deArrow!.thumbnail.isNotEmpty
        ? _deArrow!.thumbnail
        : _currentVideo.thumbnail;

    return RepaintBoundary(
      child: ValueListenableBuilder<YoutubePlaybackSnapshot>(
        valueListenable: adapter.state,
        builder: (context, snap, _) {
          return Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: Colors.black,
                child: _audioOnly
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (displayThumb.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.network(
                                    displayThumb,
                                    width: 140,
                                    height: 79,
                                    cacheWidth: 280,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Icon(
                                      Icons.headphones_rounded,
                                      color: skin.accent,
                                      size: 42,
                                    ),
                                  ),
                                ),
                              )
                            else
                              Icon(Icons.headphones_rounded,
                                  color: skin.accent, size: 42),
                            const Text(
                              'Audio-Only Background Mode',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      )
                    : adapter.buildVideoView(fit: _fit),
              ),
              RevancedVideoControls(
                snapshot: snap,
                title: _effectiveTitle(),
                uploader: _currentVideo.uploader,
                isLive: _isLive,
                isLooping: _isLooping,
                isFullscreen: fullscreen,
                fit: _fit,
                hasPrevious: _hasPrevious,
                hasNext: _hasNext,
                showTitleInTopBar: fullscreen,
                embedded: !fullscreen,
                onBack: () {
                  if (fullscreen) {
                    unawaited(_toggleFullscreen());
                  } else {
                    Navigator.of(context).maybePop();
                  }
                },
                onMinimize:
                    (!fullscreen && settings.backgroundPlayback && !_isTestMode)
                        ? _minimizeToMiniPlayer
                        : null,
                onSwipeDownFullscreen:
                    fullscreen ? () => unawaited(_applyFullscreen(false)) : null,
                onMinimizeDragUpdate:
                    !fullscreen ? _handleMinimizeDragUpdate : null,
                onMinimizeDragEnd: !fullscreen ? _handleMinimizeDragEnd : null,
                onMinimizeDragCancel:
                    !fullscreen ? _handleMinimizeDragCancel : null,
                onTogglePlay: _togglePlay,
                onSeekTo: _seekTo,
                onSeekBy: _seekBy,
                onSetSpeed: _setSpeed,
                onSetVolume: _setVolume,
                onToggleLoop: _toggleLoop,
                onToggleFit: _toggleFit,
                onToggleFullscreen: () => unawaited(_toggleFullscreen()),
                onDownload: _showDownloadOptions,
                onOpenExternal: () => unawaited(_openExternal()),
                onPrevious: _hasPrevious
                    ? () => unawaited(_playAtIndex(_currentIndex - 1))
                    : null,
                onNext: _hasNext
                    ? () {
                        if (_currentIndex + 1 < _queue.length) {
                          unawaited(_playAtIndex(_currentIndex + 1));
                        } else if (_watchDetails?.related.isNotEmpty ?? false) {
                          unawaited(_playRelatedVideo(_watchDetails!.related.first));
                        }
                      }
                    : null,
                sponsorSegments:
                    settings.sponsorBlockEnabled ? _sponsorSegments : const [],
                activeManualSkipSegment: _activeManualSkipSegment,
                onManualSkipSegment: _manualSkipCurrentSegment,
                skippedToastLabel: _skippedToastLabel,
                onUndoSponsorSkip: _undoSponsorSkip,
                chapters: _watchDetails?.chapters ?? const [],
                onOpenChapters: _showChaptersSheet,
                activeSubtitleText: _activeSubtitleFor(snap.position),
                captionsEnabled: _captionsEnabled,
                hasCaptions: _captionTracks.isNotEmpty,
                onToggleCaptions: () => unawaited(_toggleOrPickCaptions()),
                autoplayEnabled: settings.autoplayNext,
                onToggleAutoplay: (v) {
                  settings.setAutoplayNext(v);
                  setState(() {});
                },
                qualityLabel: _activeQualityLabel,
                onOpenQualityPicker: _showQualityPicker,
                onOpenSettings: _showPlayerSettingsSheet,
                seekStepSeconds: settings.seekStepSeconds,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildWatchDetailsSection(AppSkin skin) {
    final v = _currentVideo;
    final wd = _watchDetails;
    final settings = YoutubeRevancedSettings.instance;
    final bg1 = settings.amoledBlack ? const Color(0xFF0E0E0E) : skin.bg1;
    final bg2 = settings.amoledBlack ? const Color(0xFF1A1A1A) : skin.bg2;
    final title = _effectiveTitle();
    final channelName =
        (wd?.channelName.isNotEmpty ?? false) ? wd!.channelName : v.uploader;
    final channelAvatar = (wd?.channelAvatar.isNotEmpty ?? false)
        ? wd!.channelAvatar
        : v.channelAvatar;
    final views = settings.showExactViewsInWatch && (wd?.views.isNotEmpty ?? false)
        ? wd!.views
        : ((wd?.shortViews.isNotEmpty ?? false)
            ? wd!.shortViews
            : (wd?.views.isNotEmpty ?? false ? wd!.views : v.views));
    final published =
        (wd?.published.isNotEmpty ?? false) ? wd!.published : v.published;
    final likeLabel = (wd?.likeCount.isNotEmpty ?? false)
        ? wd!.likeCount
        : (_rydData != null && _rydData!.likes > 0
            ? ReturnYouTubeDislikeData.formatCompactCount(_rydData!.likes)
            : 'Like');
    final hasRydDislikes =
        settings.rydEnabled && _rydData != null && _rydData!.dislikes > 0;
    final rydTotal = hasRydDislikes
        ? (_rydData!.likes + _rydData!.dislikes)
        : 0;
    final rydLikeRatio = rydTotal > 0
        ? (_rydData!.likes / rydTotal).clamp(0.0, 1.0)
        : 0.0;
    final dislikeLabel = hasRydDislikes
        ? (settings.rydShowPercentage && rydTotal > 0
            ? '${ReturnYouTubeDislikeData.formatCompactCount(_rydData!.dislikes)} (${(rydLikeRatio * 100).round()}%)'
            : ReturnYouTubeDislikeData.formatCompactCount(_rydData!.dislikes))
        : '';
    final chapters = wd?.chapters ?? const <YoutubeChapter>[];
    final inWatchLater = settings.isInWatchLater(v.id);
    final showLikePill = !settings.hideActionLike || !settings.hideActionDislike;

    final actionPills = <Widget>[
      if (showLikePill)
        IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            Container(
              decoration: BoxDecoration(
                color: bg1,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!settings.hideActionLike)
                    InkWell(
                      borderRadius: BorderRadius.horizontal(
                        left: const Radius.circular(20),
                        right: settings.hideActionDislike
                            ? const Radius.circular(20)
                            : Radius.zero,
                      ),
                      onTap: () => unawaited(_setLike('LIKE')),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: settings.rydCompactPill ? 9 : 12,
                          vertical: 7,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _likeStatus == 'LIKE'
                                  ? Icons.thumb_up_rounded
                                  : Icons.thumb_up_outlined,
                              size: 16,
                              color: _likeStatus == 'LIKE'
                                  ? skin.accent
                                  : skin.fg,
                            ),
                            if (!settings.rydCompactPill || likeLabel != 'Like') ...[
                              const SizedBox(width: 6),
                              Text(
                                likeLabel,
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  if (!settings.hideActionLike && !settings.hideActionDislike)
                    Container(
                      width: 1,
                      height: 18,
                      color: skin.fg.withValues(alpha: 0.14),
                    ),
                  if (!settings.hideActionDislike)
                    InkWell(
                      borderRadius: BorderRadius.horizontal(
                        left: settings.hideActionLike
                            ? const Radius.circular(20)
                            : Radius.zero,
                        right: const Radius.circular(20),
                      ),
                      onTap: () => unawaited(_setLike('DISLIKE')),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: settings.rydCompactPill ? 9 : 12,
                          vertical: 7,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _likeStatus == 'DISLIKE'
                                  ? Icons.thumb_down_rounded
                                  : Icons.thumb_down_outlined,
                              size: 16,
                              color: _likeStatus == 'DISLIKE'
                                  ? skin.red
                                  : skin.fg,
                            ),
                            if (dislikeLabel.isNotEmpty) ...[
                              const SizedBox(width: 5),
                              Text(
                                dislikeLabel,
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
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
            if (settings.rydEnabled && settings.rydShowRatioBar && rydTotal > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 3, 10, 0),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: SizedBox(
                    height: 2.5,
                    width: 60,
                    child: LinearProgressIndicator(
                      value: rydLikeRatio,
                      backgroundColor: skin.red.withValues(alpha: 0.72),
                      valueColor: AlwaysStoppedAnimation<Color>(skin.green),
                    ),
                  ),
                ),
              ),
          ],
          ),
        ),
      if (!settings.hideActionShare)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: Icons.share_rounded,
          label: 'Share',
          onTap: _shareVideo,
        ),
      if (!settings.hideActionDownload)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: Icons.download_rounded,
          label: 'Download',
          onTap: _showDownloadOptions,
        ),
      if (!settings.hideActionSave)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: inWatchLater
              ? Icons.playlist_add_check_rounded
              : Icons.watch_later_outlined,
          label: inWatchLater ? 'Saved' : 'Save',
          active: inWatchLater,
          onTap: () => unawaited(_toggleWatchLater()),
        ),
      if (!settings.hideActionAudio)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: Icons.headphones_rounded,
          label: _audioOnly ? 'Video' : 'Audio',
          active: _audioOnly,
          onTap: () => unawaited(_toggleAudioOnly()),
        ),
      if (!settings.hideActionQuality)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: Icons.high_quality_rounded,
          label: _activeQualityLabel,
          onTap: _showQualityPicker,
        ),
      if (settings.sponsorBlockEnabled && !settings.hideActionSponsorBlock)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: Icons.shield_rounded,
          iconColor: const Color(0xFF00D400),
          label: _sponsorSegments.isNotEmpty
              ? 'SB (${_sponsorSegments.length})'
              : 'SB',
          onTap: _showSponsorBlockSheet,
        ),
      if (!settings.hideActionExternal && settings.openLinksExternal)
        _actionPill(
          skin: skin,
          bg: bg1,
          icon: Icons.open_in_new_rounded,
          label: 'YouTube',
          onTap: () => unawaited(_openExternal()),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Video title + metadata line (tap to toggle description)
        InkWell(
          onTap: () =>
              setState(() => _descriptionExpanded = !_descriptionExpanded),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        [
                          if (views.isNotEmpty) views,
                          if (published.isNotEmpty) published,
                          if ((wd?.description ?? '').isNotEmpty)
                            (_descriptionExpanded ? 'Show less' : '...more'),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: skin.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // Expandable description card
        if (_descriptionExpanded && (wd?.description ?? '').isNotEmpty)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 2, 14, 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: bg1,
              borderRadius: BorderRadius.circular(LifeTokens.r12),
              border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (wd!.views.isNotEmpty || wd.published.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      [wd.views, wd.published]
                          .where((s) => s.isNotEmpty)
                          .join(' · '),
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                SelectableText(
                  wd.description,
                  style: TextStyle(
                    color: skin.fg.withValues(alpha: 0.9),
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),

        // Channel row + Subscribe button
        if (channelName.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _openChannel,
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 18,
                          backgroundColor: bg2,
                          backgroundImage: channelAvatar.isNotEmpty
                              ? NetworkImage(sanitizeMusicThumbnailUrl(
                                  channelAvatar,
                                  maxSize: 96))
                              : null,
                          child: channelAvatar.isEmpty
                              ? Text(
                                  channelName[0].toUpperCase(),
                                  style: TextStyle(
                                    color: skin.fg,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                  ),
                                )
                              : null,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                channelName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if ((wd?.channelSubscribers ?? '').isNotEmpty)
                                Text(
                                  wd!.channelSubscribers,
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
                      ],
                    ),
                  ),
                ),
                if (!settings.hideSubscribeButton) ...[
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _isSubscribed ? bg2 : skin.fg,
                      foregroundColor: _isSubscribed
                          ? skin.fg
                          : LifeTokens.contrastOn(skin.fg),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      minimumSize: const Size(0, 34),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: _toggleSubscribe,
                    child: Text(
                      _isSubscribed ? 'Subscribed' : 'Subscribe',
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ],
            ),
          ),

        // Horizontal YouTube Action Pills
        if (actionPills.isNotEmpty)
          SizedBox(
            height: (settings.rydEnabled &&
                    settings.rydShowRatioBar &&
                    rydTotal > 0)
                ? 44
                : 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              itemCount: actionPills.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => Align(
                alignment: Alignment.topCenter,
                child: actionPills[i],
              ),
            ),
          ),

        // Chapters horizontal strip
        if (chapters.isNotEmpty && !settings.hideChaptersStrip) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Text(
                  'Chapters (${chapters.length})',
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _showChaptersSheet,
                  child: Text('View all',
                      style: TextStyle(color: skin.accent, fontSize: 12)),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              itemCount: chapters.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final ch = chapters[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _seekTo(ch.start),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: bg1,
                      borderRadius: BorderRadius.circular(10),
                      border:
                          Border.all(color: skin.fg.withValues(alpha: 0.08)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          formatTrackDuration(ch.startSec.toDouble()),
                          style: TextStyle(
                            color: skin.accent,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            ch.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],

        // Comments teaser card
        if (!_isTestMode && !settings.hideCommentsSection)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(LifeTokens.r12),
              onTap: () => unawaited(_openCommentsSheet()),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: bg1,
                  borderRadius: BorderRadius.circular(LifeTokens.r12),
                  border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.comment_outlined,
                        color: skin.textMuted, size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Comments${(wd?.commentCount ?? '').isNotEmpty ? '  ${wd!.commentCount}' : ''}',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Tap to read top comments',
                            style: TextStyle(
                                color: skin.textMuted, fontSize: 11.5),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.unfold_more_rounded,
                        color: skin.textMuted, size: 18),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _actionPill({
    required AppSkin skin,
    Color? bg,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
    Color? iconColor,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? skin.accent.withValues(alpha: 0.18) : (bg ?? skin.bg1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active
                ? skin.accent.withValues(alpha: 0.5)
                : skin.fg.withValues(alpha: 0.08),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 16,
                color: iconColor ?? (active ? skin.accent : skin.fg)),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: active ? skin.accent : skin.fg,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCommentRow(YoutubeComment c, AppSkin skin) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 15,
          backgroundColor: skin.bg2,
          backgroundImage: c.authorAvatar.isNotEmpty
              ? NetworkImage(c.authorAvatar)
              : null,
          child: c.authorAvatar.isEmpty
              ? Text(
                  c.author.isNotEmpty ? c.author[0].toUpperCase() : '?',
                  style: TextStyle(
                      color: skin.fg, fontSize: 12, fontWeight: FontWeight.bold),
                )
              : null,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Container(
                      padding: c.isOwner
                          ? const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1)
                          : EdgeInsets.zero,
                      decoration: c.isOwner
                          ? BoxDecoration(
                              color: skin.accent.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(8),
                            )
                          : null,
                      child: Text(
                        c.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.isOwner ? skin.accent : skin.fg,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  if (c.published.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text(
                      c.published,
                      style: TextStyle(color: skin.textMuted, fontSize: 11),
                    ),
                  ],
                  if (c.isPinned) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.push_pin_rounded,
                        size: 12, color: skin.textMuted),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                c.text,
                style: TextStyle(
                  color: skin.fg.withValues(alpha: 0.92),
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.thumb_up_outlined,
                      size: 13, color: skin.textMuted),
                  if (c.likes.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Text(c.likes,
                        style: TextStyle(color: skin.textMuted, fontSize: 11)),
                  ],
                  if (c.isHearted) ...[
                    const SizedBox(width: 10),
                    Icon(Icons.favorite_rounded, size: 13, color: skin.red),
                  ],
                  if (c.replyCount.isNotEmpty) ...[
                    const SizedBox(width: 12),
                    Text(
                      '${c.replyCount} replies',
                      style: TextStyle(
                        color: skin.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<YoutubeVideo> _buildUpNextList() {
    final s = YoutubeRevancedSettings.instance;
    final curId = _currentVideo.id;
    final seen = <String>{curId};
    final out = <YoutubeVideo>[];
    // Upcoming queue items after currentIndex
    for (var i = _currentIndex + 1; i < _queue.length; i++) {
      final v = _queue[i];
      if (seen.add(v.id)) out.add(v);
    }
    // Related videos from InnerTube /next
    for (final v in _watchDetails?.related ?? const <YoutubeVideo>[]) {
      if (s.shouldHideVideo(v, context: 'related')) continue;
      if (seen.add(v.id)) out.add(v);
    }
    return out;
  }

  Widget _buildUpNextSection(AppSkin skin) {
    final settings = YoutubeRevancedSettings.instance;
    if (settings.hideRelatedVideos) {
      return const SizedBox.shrink();
    }
    final upNext = _buildUpNextList();
    if (upNext.isEmpty && _isTestMode) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(
            children: [
              Text(
                'Up Next',
                style: TextStyle(
                  color: skin.fg,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              Text('Autoplay',
                  style: TextStyle(color: skin.textMuted, fontSize: 12)),
              const SizedBox(width: 4),
              Transform.scale(
                scale: 0.78,
                child: Switch(
                  value: settings.autoplayNext,
                  activeThumbColor: skin.accent,
                  onChanged: (v) {
                    settings.setAutoplayNext(v);
                    setState(() {});
                  },
                ),
              ),
            ],
          ),
        ),
        if (upNext.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: Text(
              'Loading related videos...',
              style: TextStyle(color: skin.textMuted, fontSize: 12.5),
            ),
          )
        else
          for (final v in upNext) _buildRelatedRow(v, skin),
      ],
    );
  }

  Widget _buildRelatedRow(YoutubeVideo v, AppSkin skin) {
    final s = YoutubeRevancedSettings.instance;
    final badge = v.live
        ? 'LIVE'
        : (v.duration > 0 ? formatTrackDuration(v.duration.toDouble()) : '');
    final progress = s.getProgressRatio(v.id);
    final barColor = s.seekbarColor(skin.red, skin.accent);

    return InkWell(
      onTap: () => unawaited(_playRelatedVideo(v)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 144,
                height: 81,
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
                        right: 4,
                        bottom: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: v.live ? skin.red : Colors.black87,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            badge,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9.5,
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
                          minHeight: s.thumbnailProgressHeight.clamp(2.0, 4.0),
                          backgroundColor: Colors.white24,
                          valueColor: AlwaysStoppedAnimation<Color>(barColor),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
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
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (v.uploader.isNotEmpty) v.uploader,
                      if (v.views.isNotEmpty) v.views,
                      if (v.published.isNotEmpty) v.published,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: skin.textMuted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final settings = YoutubeRevancedSettings.instance;

    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final bg0 = settings.amoledBlack ? Colors.black : skin.bg0;
        final showAmbient = settings.ambientMode &&
            (settings.bypassAmbientRestrictions || !settings.amoledBlack);

        return PopScope(
          canPop: !settings.confirmExitPlayer,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            final nav = Navigator.of(context);
            final ok = await _confirmExitIfNeeded();
            if (ok && mounted) {
              nav.pop();
            }
          },
          child: Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: _handleKeyEvent,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 960;

                if (_isFullscreen) {
                  return Scaffold(
                    backgroundColor: Colors.black,
                    body: _buildPlayerStage(skin, fullscreen: true),
                  );
                }

                if (isWide) {
                  return Scaffold(
                    backgroundColor: bg0,
                    body: SafeArea(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 14, 14, 28),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    decoration: showAmbient
                                        ? BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            boxShadow: [
                                              BoxShadow(
                                                color: skin.accent
                                                    .withValues(alpha: 0.16),
                                                blurRadius: 36,
                                                spreadRadius: 4,
                                              ),
                                            ],
                                          )
                                        : null,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(14),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxHeight:
                                              (constraints.maxHeight * 0.66)
                                                  .clamp(240.0, 560.0),
                                        ),
                                        child: AspectRatio(
                                          aspectRatio: 16 / 9,
                                          child: _buildPlayerStage(skin,
                                              fullscreen: false),
                                        ),
                                      ),
                                    ),
                                  ),
                                  _buildWatchDetailsSection(skin),
                                ],
                              ),
                            ),
                          ),
                          if (!settings.hideRelatedVideos)
                            SizedBox(
                              width: 360,
                              child: SingleChildScrollView(
                                padding:
                                    const EdgeInsets.fromLTRB(0, 10, 12, 28),
                                child: _buildUpNextSection(skin),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                }

                // Mobile / Portrait YouTube Watch Page (sticky 16:9 player on top + scrollable watch sheet)
                final idealPlayerH = constraints.maxWidth * 9 / 16;
                final cappedPlayerH = idealPlayerH.clamp(
                    180.0, (constraints.maxHeight * 0.54).clamp(180.0, 420.0));
                final dragT = (_minimizeDragDy / 240.0).clamp(0.0, 1.0);
                final scale = 1.0 - (0.12 * dragT);
                final cornerRadius = 20.0 * dragT;

                return Scaffold(
                  backgroundColor: Color.lerp(
                    bg0,
                    Colors.black.withValues(alpha: 0.35),
                    dragT,
                  ),
                  body: Transform.translate(
                    offset: Offset(0, _minimizeDragDy),
                    child: Transform.scale(
                      scale: scale,
                      alignment: Alignment.topCenter,
                      child: ClipRRect(
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(cornerRadius),
                        ),
                        child: ColoredBox(
                          color: bg0,
                          child: SafeArea(
                            bottom: false,
                            child: Column(
                              children: [
                                Container(
                                  height: cappedPlayerH,
                                  width: double.infinity,
                                  decoration: showAmbient
                                      ? BoxDecoration(
                                          color: Colors.black,
                                          boxShadow: [
                                            BoxShadow(
                                              color: skin.accent
                                                  .withValues(alpha: 0.18),
                                              blurRadius: 28,
                                              offset: const Offset(0, 8),
                                            ),
                                          ],
                                        )
                                      : const BoxDecoration(color: Colors.black),
                                  child:
                                      _buildPlayerStage(skin, fullscreen: false),
                                ),
                                Expanded(
                                  child: SafeArea(
                                    top: false,
                                    child: ListView(
                                      padding:
                                          const EdgeInsets.only(bottom: 24),
                                      children: [
                                        _buildWatchDetailsSection(skin),
                                        if (!settings.hideRelatedVideos) ...[
                                          Divider(
                                            height: 16,
                                            color: skin.fg
                                                .withValues(alpha: 0.08),
                                          ),
                                          _buildUpNextSection(skin),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}