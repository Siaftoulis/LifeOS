import 'dart:async';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'audio_dsp_native.dart';

/// AudioPlayerPlatform implementation wrapping `package:media_kit`'s [Player]
/// with direct support for real-time audio filter graph injection (EQ, Bass, Treble, Reverb).
class LifeOSMediaKitPlayer extends AudioPlayerPlatform {
  static const kErrorCode = 1;
  static final _logger = Logger('LifeOSMediaKitPlayer');

  late final Player _player;
  late final List<StreamSubscription> _streamSubscriptions;
  final _readyCompleter = Completer<void>();

  Future<void> ready() => _readyCompleter.future;
  Player get player => _player;

  final _eventController = StreamController<PlaybackEventMessage>.broadcast();
  final _dataController = StreamController<PlayerDataMessage>.broadcast();

  ProcessingStateMessage _processingState = ProcessingStateMessage.idle;
  Duration _bufferedPosition = Duration.zero;
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _playing = false;
  bool _mediaOpened = false;
  bool _hadLoadError = false;
  String? _loadingUri;
  int? _errorCode;
  String? _errorMessage;
  Completer<Duration?>? _loadCompleter;
  int _currentIndex = 0;
  Duration? _setPosition;

  Media? get _currentMedia {
    final medias = _player.state.playlist.medias;
    final idx = _player.state.playlist.index;
    if (medias.isEmpty || idx < 0 || idx >= medias.length) return null;
    return medias[idx];
  }

  void _completeLoadIfReady() {
    if (_hadLoadError || !_mediaOpened) return;
    if (_processingState != ProcessingStateMessage.loading) return;
    final completer = _loadCompleter;
    if (completer == null || completer.isCompleted) return;
    _processingState = ProcessingStateMessage.ready;
    completer.complete(_duration);
  }

  void _abortPendingLoad([Duration? result]) {
    final completer = _loadCompleter;
    _loadCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
  }

  Future<void> _configureMpvSeekProperties() async {
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        await (platform as dynamic).setProperty('force-seekable', 'yes');
        await (platform as dynamic).setProperty(
          'demuxer-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_on_http_error=4xx,5xx',
        );
      }
    } catch (e) {
      _logger.fine('LifeOSMediaKitPlayer mpv seek/reconnect props note: $e');
    }
  }

  LifeOSMediaKitPlayer(super.id) {
    _player = Player(
      configuration: PlayerConfiguration(
        pitch: true,
        protocolWhitelist: const [
          'udp',
          'rtp',
          'tcp',
          'tls',
          'data',
          'file',
          'http',
          'https',
          'crypto',
        ],
        title: 'LifeOS Audio',
        bufferSize: 32 * 1024 * 1024,
        logLevel: MPVLogLevel.error,
        ready: () {
          unawaited(_configureMpvSeekProperties());
          if (!_readyCompleter.isCompleted) {
            _readyCompleter.complete();
          }
        },
      ),
    );

    // Register with DSP engine for real-time EQ/Tone filter injection
    NativeAudioDspEngine.registerPlayer(_player, id: id);

    _streamSubscriptions = [
      _player.stream.duration.listen((duration) {
        if (_currentMedia?.extras?['overrideDuration'] != null) return;
        if (_setPosition != null && duration.inSeconds > 0) {
          unawaited(_player.seek(_setPosition!));
          _setPosition = null;
        }
        _updateDuration(duration);
        if (_mediaOpened &&
            !_hadLoadError &&
            !_player.state.buffering &&
            duration > Duration.zero) {
          _completeLoadIfReady();
        }
        _updatePlaybackEvent();
      }),
      _player.stream.position.listen((position) {
        _position = position;
        final start = _currentMedia?.start;
        if (start != null) _position -= start;
        if (_position < Duration.zero) _position = Duration.zero;
        if (_mediaOpened &&
            !_hadLoadError &&
            !_player.state.buffering &&
            _position > Duration.zero) {
          _completeLoadIfReady();
        }
        _updatePlaybackEvent();
      }),
      _player.stream.buffering.listen((isBuffering) {
        final start = _currentMedia?.start;
        if (!isBuffering && start != null && _bufferedPosition <= start) return;
        if (_hadLoadError) return;
        if (_processingState == ProcessingStateMessage.loading) {
          if (!isBuffering && _mediaOpened) {
            _completeLoadIfReady();
          }
        } else if (_processingState != ProcessingStateMessage.completed || isBuffering) {
          _processingState = isBuffering
              ? ProcessingStateMessage.buffering
              : ProcessingStateMessage.ready;
          if (_duration == null) {
            _updateDuration(_player.state.duration);
          }
        }
        _errorCode = null;
        _errorMessage = null;
        _updatePlaybackEvent();
      }),
      _player.stream.buffer.listen((buffer) {
        _bufferedPosition = buffer;
        final start = _currentMedia?.start;
        final bufferReady =
            start == null ? _bufferedPosition > Duration.zero : _bufferedPosition > start;
        if (!_player.state.buffering && _mediaOpened && !_hadLoadError && bufferReady) {
          _completeLoadIfReady();
        }
        _updatePlaybackEvent();
      }),
      _player.stream.volume.listen((volume) {
        _dataController.add(PlayerDataMessage(volume: volume / 100.0));
      }),
      _player.stream.completed.listen((completed) {
        if (!completed) return;
        _bufferedPosition = _position = Duration.zero;
        if (_currentIndex == _player.state.playlist.medias.length - 1 &&
            _player.state.playlistMode == PlaylistMode.none) {
          _processingState = ProcessingStateMessage.completed;
        }
        _errorCode = null;
        _errorMessage = null;
        _updatePlaybackEvent();
      }),
      _player.stream.error.listen((error) {
        final errorUri = RegExp(r'Failed to open (.*)\.').firstMatch(error)?[1];
        final matchesActive = errorUri == null ||
            errorUri == _currentMedia?.uri ||
            errorUri == _loadingUri ||
            (_loadingUri != null && error.contains(_loadingUri!));
        if (matchesActive) {
          _hadLoadError = true;
          _processingState = ProcessingStateMessage.idle;
          _errorCode = kErrorCode;
          _errorMessage = error;
          final completer = _loadCompleter;
          _loadCompleter = null;
          if (completer != null && !completer.isCompleted) {
            completer.completeError(Exception(error));
          }
          _updatePlaybackEvent();
        }
        _logger.severe('Player error: $error');
      }),
      _player.stream.playlist.listen((playlist) {
        if (_currentIndex != playlist.index) {
          _bufferedPosition = _position = Duration.zero;
          _currentIndex = playlist.index;
        }
        _duration = _currentMedia?.extras?['overrideDuration'];
        _updatePlaybackEvent();
      }),
      _player.stream.playlistMode.listen((playlistMode) {
        _dataController.add(PlayerDataMessage(loopMode: _playlistModeToLoopMode(playlistMode)));
      }),
      _player.stream.pitch.listen((pitch) {
        _dataController.add(PlayerDataMessage(pitch: pitch));
      }),
      _player.stream.rate.listen((rate) {
        _dataController.add(PlayerDataMessage(speed: rate));
      }),
    ];
  }

  void _updateDuration(Duration duration) {
    final start = _currentMedia?.start;
    final end = _currentMedia?.end;
    if (end != null) duration = end;
    if (start != null) duration -= start;
    _duration = duration;
  }

  PlaylistMode _loopModeToPlaylistMode(LoopModeMessage loopMode) {
    return switch (loopMode) {
      LoopModeMessage.off => PlaylistMode.none,
      LoopModeMessage.one => PlaylistMode.single,
      LoopModeMessage.all => PlaylistMode.loop,
    };
  }

  LoopModeMessage _playlistModeToLoopMode(PlaylistMode playlistMode) {
    return switch (playlistMode) {
      PlaylistMode.none => LoopModeMessage.off,
      PlaylistMode.single => LoopModeMessage.one,
      PlaylistMode.loop => LoopModeMessage.all,
    };
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _eventController.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _dataController.stream;

  void _updatePlaybackEvent() {
    _eventController.add(PlaybackEventMessage(
      processingState: _processingState,
      updateTime: DateTime.now(),
      updatePosition: _position,
      bufferedPosition: _bufferedPosition,
      duration: _duration,
      icyMetadata: null,
      currentIndex: _currentIndex,
      androidAudioSessionId: null,
      errorCode: _errorCode,
      errorMessage: _errorMessage,
    ));
  }

  int _loadGen = 0;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _abortPendingLoad();
    final loadGen = ++_loadGen;
    _mediaOpened = false;
    _hadLoadError = false;
    _loadingUri = _extractUri(request.audioSourceMessage, request.initialIndex ?? 0);
    final completer = Completer<Duration?>();
    _loadCompleter = completer;
    _currentIndex = request.initialIndex ?? 0;
    _bufferedPosition = Duration.zero;
    _position = Duration.zero;
    _duration = null;
    _processingState = ProcessingStateMessage.loading;
    _errorCode = null;
    _errorMessage = null;
    _updatePlaybackEvent();

    if (request.audioSourceMessage is ConcatenatingAudioSourceMessage) {
      final audioSource = request.audioSourceMessage as ConcatenatingAudioSourceMessage;
      final playable = Playlist(
        audioSource.children.map(_convertAudioSourceIntoMediaKit).toList(),
        index: _currentIndex,
      );
      await _player.open(playable, play: _playing);
    } else {
      final playable = _convertAudioSourceIntoMediaKit(request.audioSourceMessage);
      await _player.open(playable, play: _playing);
    }
    if (loadGen != _loadGen) {
      return LoadResponse(duration: null);
    }
    _mediaOpened = true;

    // Instantly ensure DSP audio filter chain is active for the loaded stream
    NativeAudioDspEngine.applyFiltersToPlayer(_player);

    if (request.initialPosition != null) {
      _setPosition = _position = request.initialPosition!;
    }

    // Local files and fast-opening streams can emit buffering=false before open()
    // returns and before _mediaOpened turns true. Complete immediately if ready.
    if (!_hadLoadError &&
        !_player.state.buffering &&
        (_player.state.duration > Duration.zero ||
            _player.state.buffer > Duration.zero ||
            _player.state.playing)) {
      if (_duration == null && _player.state.duration > Duration.zero) {
        _updateDuration(_player.state.duration);
      }
      _completeLoadIfReady();
    }

    _updatePlaybackEvent();
    final duration = await completer.future;
    return LoadResponse(duration: duration);
  }

  String? _extractUri(AudioSourceMessage source, int index) {
    if (source is UriAudioSourceMessage) return source.uri;
    if (source is ClippingAudioSourceMessage) return source.child.uri;
    if (source is ConcatenatingAudioSourceMessage &&
        source.children.isNotEmpty &&
        index >= 0 &&
        index < source.children.length) {
      return _extractUri(source.children[index], 0);
    }
    return null;
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _playing = true;
    if (_mediaOpened) {
      await _player.play();
    }
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _playing = false;
    if (_mediaOpened) {
      await _player.pause();
    }
    return PauseResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) {
    return _player.setVolume(request.volume * 100.0).then((value) => SetVolumeResponse());
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) {
    return _player.setRate(request.speed).then((_) => SetSpeedResponse());
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) =>
      _player.setPitch(request.pitch).then((_) => SetPitchResponse());

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    await _player.setPlaylistMode(_loopModeToPlaylistMode(request.loopMode));
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async {
    final shuffling = request.shuffleMode != ShuffleModeMessage.none;
    await _player.setShuffle(shuffling);
    _dataController.add(PlayerDataMessage(
      shuffleMode: shuffling ? ShuffleModeMessage.all : ShuffleModeMessage.none,
    ));
    return SetShuffleModeResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    if (request.index != null) {
      await _player.jump(request.index!);
      if (!_playing) await _player.pause();
    }

    final position = request.position;
    if (position != null) {
      _position = position;
      final start = _currentMedia?.start;
      var nativePosition = position;
      if (start != null) nativePosition += start;
      if (_player.state.duration.inSeconds > 0) {
        await _player.seek(nativePosition);
      } else {
        _setPosition = nativePosition;
      }
    } else {
      _position = Duration.zero;
    }
    _updatePlaybackEvent();
    return SeekResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest request) async {
    for (final source in request.children) {
      await _player.add(_convertAudioSourceIntoMediaKit(source));
      final length = _player.state.playlist.medias.length;
      if (length <= 1) continue;
      if (request.index < (length - 1) && request.index >= 0) {
        await _player.move(length, request.index);
      }
    }
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest request) async {
    for (var i = request.startIndex; i < request.endIndex; i++) {
      await _player.remove(request.startIndex);
    }
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(ConcatenatingMoveRequest request) {
    return _player
        .move(
          request.currentIndex,
          request.currentIndex > request.newIndex ? request.newIndex : request.newIndex + 1,
        )
        .then((_) => ConcatenatingMoveResponse());
  }

  Future<void> release() async {
    NativeAudioDspEngine.unregisterPlayer(_player, id: id);
    _mediaOpened = false;
    _abortPendingLoad();
    await _player.dispose();
    for (final sub in _streamSubscriptions) {
      unawaited(sub.cancel());
    }
    _streamSubscriptions.clear();
  }

  Media _convertAudioSourceIntoMediaKit(AudioSourceMessage audioSource) {
    switch (audioSource) {
      case final UriAudioSourceMessage uriSource:
        return Media(uriSource.uri, httpHeaders: audioSource.headers);
      case final ClippingAudioSourceMessage clippingSource:
        return Media(clippingSource.child.uri, start: clippingSource.start, end: clippingSource.end);
      default:
        throw UnsupportedError('${audioSource.runtimeType} is currently not supported');
    }
  }
}
