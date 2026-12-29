import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/repositories/models/youtube_models.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_player_controller_adapter.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_player_screen.dart';
import 'package:lifeos_client/theme/app_skin_manager.dart';

class _FakeYoutubePlaybackAdapter implements YoutubePlaybackAdapter {
  _FakeYoutubePlaybackAdapter();

  final Duration duration = const Duration(minutes: 4);

  final ValueNotifier<YoutubePlaybackSnapshot> _state = ValueNotifier(
    const YoutubePlaybackSnapshot(),
  );

  String? openedUrl;
  bool? openedIsLive;
  final List<Duration> seeks = [];
  final List<double> speeds = [];
  final List<double> volumes = [];
  bool loopState = false;
  bool disposed = false;

  @override
  ValueListenable<YoutubePlaybackSnapshot> get state => _state;

  @override
  String get engineName => 'fake';

  @override
  Future<void> open(
    String url, {
    required bool isLive,
    bool autoPlay = true,
    Map<String, String>? httpHeaders,
  }) async {
    openedUrl = url;
    openedIsLive = isLive;
    _state.value = YoutubePlaybackSnapshot(
      initialized: true,
      playing: autoPlay,
      position: const Duration(seconds: 30),
      duration: isLive ? Duration.zero : duration,
      buffered: isLive ? Duration.zero : const Duration(minutes: 1),
      volume: 1.0,
      speed: 1.0,
    );
  }

  @override
  Future<void> play() async {
    _state.value = _state.value.copyWith(playing: true);
  }

  @override
  Future<void> pause() async {
    _state.value = _state.value.copyWith(playing: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    _state.value = _state.value.copyWith(position: position);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
    _state.value = _state.value.copyWith(volume: volume.clamp(0.0, 1.0));
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speeds.add(speed);
    _state.value = _state.value.copyWith(speed: speed.clamp(0.25, 2.0));
  }

  @override
  Future<void> setLooping(bool looping) async {
    loopState = looping;
  }

  @override
  Widget buildVideoView({required BoxFit fit}) {
    return Container(
      key: ValueKey('video_view_${fit.name}'),
      color: Colors.blueGrey.shade900,
    );
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _state.dispose();
  }
}

Widget _wrap(Widget child, {Size size = const Size(1280, 720)}) {
  return MaterialApp(
    theme: ThemeData.dark().copyWith(
      extensions: [AppSkinExtension(AppSkinManager.currentSkin)],
    ),
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: child,
    ),
  );
}

void main() {
  const v1 = YoutubeVideo(
    id: 'dQw4w9WgXcQ',
    title: 'Sample Video One',
    uploader: 'Channel One',
  );
  const v2 = YoutubeVideo(
    id: 'H9NJenpBV2I',
    title: 'Sample Video Two',
    uploader: 'Channel Two',
  );

  testWidgets('renders ReVanced controls cleanly on desktop and mobile widths',
      (tester) async {
    final adapter = _FakeYoutubePlaybackAdapter();

    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap(YoutubePlayerScreen(
      video: v1,
      playlist: const [v1, v2],
      initialIndex: 0,
      adapterFactory: () => adapter,
      streamResolver: (id) async => YoutubeStreamMeta(
        id: id,
        live: false,
        mp4: 'https://rr1.googlevideo.com/videoplayback?id=$id',
      ),
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(adapter.openedUrl, contains('dQw4w9WgXcQ'));
    expect(find.text('Sample Video One'), findsOneWidget);
    expect(find.byKey(const Key('revanced_lock_button')), findsOneWidget);
    expect(find.byKey(const Key('revanced_speed_button')), findsOneWidget);
    expect(find.byKey(const Key('revanced_fit_button')), findsOneWidget);
    expect(find.byKey(const Key('revanced_fullscreen_button')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Compact mobile viewport must not overflow either
    await tester.binding.setSurfaceSize(const Size(360, 620));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('lock toggle hides controls and unlock restores them',
      (tester) async {
    final adapter = _FakeYoutubePlaybackAdapter();
    await tester.binding.setSurfaceSize(const Size(800, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap(
      YoutubePlayerScreen(
        video: v1,
        adapterFactory: () => adapter,
        streamResolver: (id) async => YoutubeStreamMeta(
          id: id,
          live: false,
          mp4: 'https://rr1.googlevideo.com/videoplayback?id=$id',
        ),
      ),
      size: const Size(800, 480),
    ));
    await tester.pump();

    await tester.tap(find.byKey(const Key('revanced_lock_button')));
    await tester.pump();

    expect(find.byKey(const Key('revanced_play_pause_button')), findsNothing);
    expect(find.byKey(const Key('revanced_unlock_button')), findsOneWidget);

    await tester.tap(find.byKey(const Key('revanced_unlock_button')));
    await tester.pump();

    expect(find.byKey(const Key('revanced_play_pause_button')), findsOneWidget);
  });

  testWidgets('speed picker, fit toggle, and next video button work',
      (tester) async {
    final adapters = <_FakeYoutubePlaybackAdapter>[];
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap(YoutubePlayerScreen(
      video: v1,
      playlist: const [v1, v2],
      initialIndex: 0,
      adapterFactory: () {
        final a = _FakeYoutubePlaybackAdapter();
        adapters.add(a);
        return a;
      },
      streamResolver: (id) async => YoutubeStreamMeta(
        id: id,
        live: false,
        mp4: 'https://rr1.googlevideo.com/videoplayback?id=$id',
      ),
    )));
    await tester.pump();

    // Speed picker -> 1.5x
    await tester.tap(find.byKey(const Key('revanced_speed_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1.5x'));
    await tester.pumpAndSettle();
    expect(adapters.first.speeds, contains(1.5));

    // Fit toggle -> BoxFit.cover
    expect(find.byKey(const ValueKey('video_view_contain')), findsOneWidget);
    await tester.tap(find.byKey(const Key('revanced_fit_button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('video_view_cover')), findsOneWidget);

    // Next video navigates to v2
    await tester.tap(find.byTooltip('Next video'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Sample Video Two'), findsOneWidget);
    expect(adapters.length, 2);
    expect(adapters.first.disposed, isTrue);
  });

  testWidgets('surfaces real stream resolution error and retry/open buttons',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap(
      YoutubePlayerScreen(
        video: v1,
        adapterFactory: () => _FakeYoutubePlaybackAdapter(),
        streamResolver: (id) async => YoutubeStreamMeta(
          id: id,
          live: false,
          error: 'HTTP 502: bridge unreachable',
        ),
      ),
      size: const Size(900, 600),
    ));
    await tester.pump();

    expect(find.text('Could not play this video'), findsOneWidget);
    expect(find.text('HTTP 502: bridge unreachable'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Open on YouTube'), findsOneWidget);
  });
}
