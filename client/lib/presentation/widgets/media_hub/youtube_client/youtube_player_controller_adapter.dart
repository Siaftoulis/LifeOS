import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player/video_player.dart';

/// Unified playback state snapshot shared across desktop (`media_kit`) and
/// mobile/web (`video_player`) adapters, plus fakes in widget tests.
class YoutubePlaybackSnapshot {
  const YoutubePlaybackSnapshot({
    this.initialized = false,
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.aspectRatio = 16 / 9,
    this.volume = 1.0,
    this.speed = 1.0,
    this.errorMessage,
  });

  final bool initialized;
  final bool playing;
  final bool buffering;
  final bool completed;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final double aspectRatio;
  final double volume;
  final double speed;
  final String? errorMessage;

  YoutubePlaybackSnapshot copyWith({
    bool? initialized,
    bool? playing,
    bool? buffering,
    bool? completed,
    Duration? position,
    Duration? duration,
    Duration? buffered,
    double? aspectRatio,
    double? volume,
    double? speed,
    String? errorMessage,
    bool clearError = false,
  }) {
    return YoutubePlaybackSnapshot(
      initialized: initialized ?? this.initialized,
      playing: playing ?? this.playing,
      buffering: buffering ?? this.buffering,
      completed: completed ?? this.completed,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      buffered: buffered ?? this.buffered,
      aspectRatio: aspectRatio ?? this.aspectRatio,
      volume: volume ?? this.volume,
      speed: speed ?? this.speed,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Platform-agnostic video playback backend for [YoutubePlayerScreen].
abstract class YoutubePlaybackAdapter {
  ValueListenable<YoutubePlaybackSnapshot> get state;
  String get engineName;

  Future<void> open(
    String url, {
    required bool isLive,
    bool autoPlay = true,
    Map<String, String>? httpHeaders,
  });
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setPlaybackSpeed(double speed);
  Future<void> setLooping(bool looping);
  Widget buildVideoView({required BoxFit fit});
  Future<void> dispose();
}

/// Creates the right playback adapter for the current platform:
/// - Desktop (Windows / Linux / macOS): `media_kit` (`libmpv`) for MP4/VP9/AV1/HLS.
/// - Android / iOS / Web: `video_player` (ExoPlayer / AVPlayer / HTML5 video).
YoutubePlaybackAdapter createYoutubePlaybackAdapter() {
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    return MediaKitYoutubePlaybackAdapter();
  }
  return VideoPlayerYoutubePlaybackAdapter();
}

class MediaKitYoutubePlaybackAdapter implements YoutubePlaybackAdapter {
  MediaKitYoutubePlaybackAdapter() {
    MediaKit.ensureInitialized();
    _player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 32 * 1024 * 1024,
      ),
    );
    _controller = VideoController(_player);
    _bindStreams();
  }

  late final Player _player;
  late final VideoController _controller;
  final ValueNotifier<YoutubePlaybackSnapshot> _state =
      ValueNotifier<YoutubePlaybackSnapshot>(const YoutubePlaybackSnapshot());
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _disposed = false;

  @override
  ValueListenable<YoutubePlaybackSnapshot> get state => _state;

  @override
  String get engineName => 'media_kit';

  void _emit(YoutubePlaybackSnapshot next) {
    if (!_disposed) {
      _state.value = next;
    }
  }

  void _bindStreams() {
    _subs.add(_player.stream.playing.listen((playing) {
      _emit(_state.value.copyWith(playing: playing));
    }));
    _subs.add(_player.stream.buffering.listen((buffering) {
      _emit(_state.value.copyWith(buffering: buffering));
    }));
    _subs.add(_player.stream.completed.listen((completed) {
      _emit(_state.value.copyWith(completed: completed));
    }));
    _subs.add(_player.stream.position.listen((position) {
      _emit(_state.value.copyWith(position: position));
    }));
    _subs.add(_player.stream.duration.listen((duration) {
      if (duration > Duration.zero) {
        _emit(_state.value.copyWith(duration: duration, initialized: true));
      }
    }));
    _subs.add(_player.stream.buffer.listen((buffer) {
      _emit(_state.value.copyWith(buffered: buffer));
    }));
    _subs.add(_player.stream.width.listen((_) => _updateAspectRatio()));
    _subs.add(_player.stream.height.listen((_) => _updateAspectRatio()));
    _subs.add(_player.stream.volume.listen((vol) {
      _emit(_state.value.copyWith(volume: (vol / 100.0).clamp(0.0, 1.0)));
    }));
    _subs.add(_player.stream.rate.listen((rate) {
      _emit(_state.value.copyWith(speed: rate));
    }));
    _subs.add(_player.stream.error.listen((err) {
      final msg = err.trim();
      if (msg.isNotEmpty) {
        _emit(_state.value.copyWith(errorMessage: msg));
      }
    }));
  }

  void _updateAspectRatio() {
    final w = _player.state.width ?? 0;
    final h = _player.state.height ?? 0;
    if (w > 0 && h > 0) {
      _emit(_state.value.copyWith(
        aspectRatio: w / h,
        initialized: true,
      ));
    }
  }

  @override
  Future<void> open(
    String url, {
    required bool isLive,
    bool autoPlay = true,
    Map<String, String>? httpHeaders,
  }) async {
    _emit(_state.value.copyWith(
      initialized: false,
      buffering: true,
      completed: false,
      clearError: true,
    ));
    await _player.setPlaylistMode(isLive ? PlaylistMode.single : PlaylistMode.none);
    await _player
        .open(
          Media(url, httpHeaders: httpHeaders),
          play: autoPlay,
        )
        .timeout(const Duration(seconds: 10));
    _emit(_state.value.copyWith(
      initialized: true,
      playing: autoPlay,
    ));
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seekTo(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) =>
      _player.setVolume((volume.clamp(0.0, 1.0)) * 100.0);

  @override
  Future<void> setPlaybackSpeed(double speed) =>
      _player.setRate(speed.clamp(0.25, 3.0));

  @override
  Future<void> setLooping(bool looping) =>
      _player.setPlaylistMode(looping ? PlaylistMode.single : PlaylistMode.none);

  @override
  Widget buildVideoView({required BoxFit fit}) {
    return Video(
      controller: _controller,
      fit: fit,
      controls: NoVideoControls,
      wakelock: true,
      fill: Colors.black,
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _player.dispose();
    _state.dispose();
  }
}

class VideoPlayerYoutubePlaybackAdapter implements YoutubePlaybackAdapter {
  VideoPlayerController? _controller;
  final ValueNotifier<YoutubePlaybackSnapshot> _state =
      ValueNotifier<YoutubePlaybackSnapshot>(const YoutubePlaybackSnapshot());
  bool _disposed = false;

  @override
  ValueListenable<YoutubePlaybackSnapshot> get state => _state;

  @override
  String get engineName => 'video_player';

  static VideoFormat? _detectFormatHint(String url, {required bool isLive}) {
    final low = url.toLowerCase();
    if (low.contains('.m3u8') || low.contains('hls_variant') || isLive) {
      return VideoFormat.hls;
    }
    if (low.contains('.mpd')) {
      return VideoFormat.dash;
    }
    return null;
  }

  void _onUpdate() {
    final c = _controller;
    if (_disposed || c == null) return;
    final v = c.value;
    final bufferedEnd = v.buffered.isNotEmpty ? v.buffered.last.end : Duration.zero;
    final completed = v.duration > Duration.zero && v.position >= v.duration && !v.isPlaying;
    _state.value = YoutubePlaybackSnapshot(
      initialized: v.isInitialized,
      playing: v.isPlaying,
      buffering: v.isBuffering,
      completed: completed,
      position: v.position,
      duration: v.duration,
      buffered: bufferedEnd,
      aspectRatio: v.aspectRatio > 0 ? v.aspectRatio : 16 / 9,
      volume: v.volume,
      speed: v.playbackSpeed,
      errorMessage: v.hasError ? (v.errorDescription ?? 'Video playback error') : null,
    );
  }

  @override
  Future<void> open(
    String url, {
    required bool isLive,
    bool autoPlay = true,
    Map<String, String>? httpHeaders,
  }) async {
    final c = VideoPlayerController.networkUrl(
      Uri.parse(url),
      formatHint: _detectFormatHint(url, isLive: isLive),
      httpHeaders: httpHeaders ?? const {},
      videoPlayerOptions: VideoPlayerOptions(
        allowBackgroundPlayback: true,
        mixWithOthers: false,
      ),
    );
    _controller = c;
    try {
      await c.initialize().timeout(const Duration(seconds: 10));
      if (_disposed) {
        await c.dispose();
        return;
      }
      c.addListener(_onUpdate);
      await c.setLooping(isLive);
      if (autoPlay) {
        await c.play();
      }
      _onUpdate();
    } catch (e) {
      _controller = null;
      await c.dispose();
      rethrow;
    }
  }

  @override
  Future<void> play() async {
    await _controller?.play();
  }

  @override
  Future<void> pause() async {
    await _controller?.pause();
  }

  @override
  Future<void> seekTo(Duration position) async {
    await _controller?.seekTo(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    await _controller?.setVolume(volume.clamp(0.0, 1.0));
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    await _controller?.setPlaybackSpeed(speed.clamp(0.25, 3.0));
  }

  @override
  Future<void> setLooping(bool looping) async {
    await _controller?.setLooping(looping);
  }

  @override
  Widget buildVideoView({required BoxFit fit}) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final size = c.value.size;
    final w = size.width > 0 ? size.width : 16.0;
    final h = size.height > 0 ? size.height : 9.0;
    return ClipRect(
      child: SizedBox.expand(
        child: FittedBox(
          fit: fit,
          alignment: Alignment.center,
          child: SizedBox(
            width: w,
            height: h,
            child: VideoPlayer(c),
          ),
        ),
      ),
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    final c = _controller;
    _controller = null;
    if (c != null) {
      c.removeListener(_onUpdate);
      await c.dispose();
    }
    _state.dispose();
  }
}
