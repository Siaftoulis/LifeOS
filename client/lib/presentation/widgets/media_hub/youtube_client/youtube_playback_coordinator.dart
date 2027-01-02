import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../core/music_playback/direct_youtube_video_resolver.dart';
import '../../../../core/music_playback/playback_controller.dart';
import '../../../../core/repositories/models/youtube_models.dart';
import 'youtube_player_controller_adapter.dart';
import 'youtube_revanced_settings.dart';

/// Shared YouTube-style smooth slide-up route transition used for opening the
/// Watch Page, expanding the mini-player, and opening the Shorts Viewer.
Route<T> buildYoutubeSlideUpRoute<T>(Widget page, {bool opaque = true}) {
  return PageRouteBuilder<T>(
    opaque: opaque,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.0, 0.14),
          end: Offset.zero,
        ).animate(curved),
        child: FadeTransition(
          opacity: Tween<double>(begin: 0.0, end: 1.0).animate(
            CurvedAnimation(
              parent: animation,
              curve: const Interval(0.0, 0.65, curve: Curves.easeOut),
            ),
          ),
          child: child,
        ),
      );
    },
  );
}

/// Snapshot of a minimized YouTube watch session kept alive so the user can
/// browse Home / Subscriptions / Search / Channels while listening or watching
/// in the persistent bottom mini-player, then re-expand with zero rebuffering.
class MinimizedYoutubeSession {
  const MinimizedYoutubeSession({
    required this.adapter,
    required this.queue,
    required this.currentIndex,
    required this.isLive,
    required this.isLooping,
    required this.audioOnly,
    required this.activeQualityLabel,
    required this.qualities,
    required this.captions,
    this.streamHeaders,
    this.streamExpiresAt,
    this.watchDetails,
    this.sponsorSegments = const [],
    this.rydData,
  });

  final YoutubePlaybackAdapter adapter;
  final List<YoutubeVideo> queue;
  final int currentIndex;
  final bool isLive;
  final bool isLooping;
  final bool audioOnly;
  final String activeQualityLabel;
  final List<VideoQualityOption> qualities;
  final List<YoutubeCaptionTrack> captions;
  final Map<String, String>? streamHeaders;
  final DateTime? streamExpiresAt;
  final YoutubeWatchDetails? watchDetails;
  final List<SponsorBlockSegment> sponsorSegments;
  final ReturnYouTubeDislikeData? rydData;

  YoutubeVideo get currentVideo => queue[currentIndex.clamp(0, queue.length - 1)];
}

/// Coordinates active minimized YouTube playback and audio focus handoff with
/// LifeOS Music (`PlaybackController`).
class YoutubePlaybackCoordinator extends ChangeNotifier {
  YoutubePlaybackCoordinator._();

  static final YoutubePlaybackCoordinator instance = YoutubePlaybackCoordinator._();

  MinimizedYoutubeSession? _minimized;
  final Set<String> _backgroundSkippedUuids = {};

  MinimizedYoutubeSession? get minimized => _minimized;
  bool get hasMinimized => _minimized != null;

  /// Pauses LifeOS Music playback if currently playing so audio never overlaps.
  static void pauseMusicIfPlaying() {
    try {
      final music = PlaybackController.instance;
      if (music.isPlaying) {
        unawaited(music.pause());
      }
    } catch (_) {}
  }

  void _onMinimizedAdapterUpdate() {
    final m = _minimized;
    if (m == null) return;
    final snap = m.adapter.state.value;

    // Persist watch progress while minimized too
    if (!m.isLive && snap.duration > Duration.zero) {
      YoutubeRevancedSettings.instance.saveWatchProgress(
        m.currentVideo.id,
        snap.position,
        snap.duration,
      );
    }

    // Keep SponsorBlock auto-skip working even in minimized / background mode!
    if (!m.isLive && snap.playing && m.sponsorSegments.isNotEmpty) {
      final settings = YoutubeRevancedSettings.instance;
      final decision = SponsorBlockEngine.evaluate(
        positionSec: snap.position.inMilliseconds / 1000.0,
        segments: m.sponsorSegments,
        enabled: settings.sponsorBlockEnabled,
        actions: settings.categoryActions,
        skippedUuids: _backgroundSkippedUuids,
      );
      if (decision.autoSkipSegment != null) {
        final seg = decision.autoSkipSegment!;
        _backgroundSkippedUuids.add(seg.uuid);
        settings.recordSponsorSkip(seg.end - seg.start);
        unawaited(m.adapter.seekTo(Duration(milliseconds: (seg.end * 1000).round())));
      }
    }
  }

  /// Docks a live [YoutubePlaybackAdapter] into the persistent bottom mini-player
  /// without stopping or reloading playback.
  void dockMinimized(MinimizedYoutubeSession session) {
    final old = _minimized;
    if (old != null && old.adapter != session.adapter) {
      old.adapter.state.removeListener(_onMinimizedAdapterUpdate);
      unawaited(old.adapter.dispose());
    }
    _backgroundSkippedUuids.clear();
    _minimized = session;
    session.adapter.state.addListener(_onMinimizedAdapterUpdate);
    notifyListeners();
  }

  /// Transfers ownership of the minimized session back to an expanded
  /// `YoutubePlayerScreen` with zero interruption.
  MinimizedYoutubeSession? takeMinimized() {
    final session = _minimized;
    if (session == null) return null;
    session.adapter.state.removeListener(_onMinimizedAdapterUpdate);
    _minimized = null;
    _backgroundSkippedUuids.clear();
    notifyListeners();
    return session;
  }

  Future<void> togglePlayPause() async {
    final m = _minimized;
    if (m == null) return;
    if (m.adapter.state.value.playing) {
      await m.adapter.pause();
    } else {
      pauseMusicIfPlaying();
      await m.adapter.play();
    }
    notifyListeners();
  }

  Future<void> closeAndDispose() async {
    final m = _minimized;
    if (m == null) return;
    m.adapter.state.removeListener(_onMinimizedAdapterUpdate);
    _minimized = null;
    _backgroundSkippedUuids.clear();
    notifyListeners();
    await m.adapter.dispose();
  }
}
