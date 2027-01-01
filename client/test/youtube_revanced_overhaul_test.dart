import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/repositories/models/youtube_models.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_player_controller_adapter.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_player_screen.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_revanced_settings.dart';
import 'package:lifeos_client/theme/app_skin_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestAdapter implements YoutubePlaybackAdapter {
  final ValueNotifier<YoutubePlaybackSnapshot> _state = ValueNotifier(
    const YoutubePlaybackSnapshot(),
  );
  final List<String> openedUrls = [];
  final List<Duration> seeks = [];
  final List<double> speeds = [];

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
    openedUrls.add(url);
    _state.value = YoutubePlaybackSnapshot(
      initialized: true,
      playing: autoPlay,
      position: const Duration(seconds: 40),
      duration: const Duration(minutes: 10),
      buffered: const Duration(minutes: 3),
      volume: 1.0,
      speed: 1.0,
    );
  }

  @override
  Future<void> play() async =>
      _state.value = _state.value.copyWith(playing: true);

  @override
  Future<void> pause() async =>
      _state.value = _state.value.copyWith(playing: false);

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    _state.value = _state.value.copyWith(position: position);
  }

  @override
  Future<void> setVolume(double volume) async =>
      _state.value = _state.value.copyWith(volume: volume);

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speeds.add(speed);
    _state.value = _state.value.copyWith(speed: speed);
  }

  @override
  Future<void> setLooping(bool looping) async {}

  @override
  Widget buildVideoView({required BoxFit fit}) =>
      Container(color: Colors.black);

  @override
  Future<void> dispose() async => _state.dispose();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SponsorBlockEngine', () {
    const segments = [
      SponsorBlockSegment(
        uuid: 'sp-1',
        category: 'sponsor',
        start: 30.0,
        end: 65.0,
      ),
      SponsorBlockSegment(
        uuid: 'in-1',
        category: 'intro',
        start: 5.0,
        end: 15.0,
      ),
      SponsorBlockSegment(
        uuid: 'fl-1',
        category: 'filler',
        start: 90.0,
        end: 110.0,
      ),
    ];

    const actions = {
      'sponsor': SponsorBlockAction.autoSkip,
      'intro': SponsorBlockAction.manualSkip,
      'filler': SponsorBlockAction.off,
    };

    test('triggers autoSkip once per UUID and respects manualSkip & off', () {
      final skipped = <String>{};

      // Inside autoSkip sponsor segment
      final d1 = SponsorBlockEngine.evaluate(
        positionSec: 32.0,
        segments: segments,
        enabled: true,
        actions: actions,
        skippedUuids: skipped,
      );
      expect(d1.autoSkipSegment?.uuid, 'sp-1');
      expect(d1.manualSkipSegment, isNull);

      // Already skipped -> must not loop endlessly if user presses Undo
      skipped.add('sp-1');
      final d2 = SponsorBlockEngine.evaluate(
        positionSec: 35.0,
        segments: segments,
        enabled: true,
        actions: actions,
        skippedUuids: skipped,
      );
      expect(d2.autoSkipSegment, isNull);

      // Inside manualSkip intro segment
      final d3 = SponsorBlockEngine.evaluate(
        positionSec: 8.0,
        segments: segments,
        enabled: true,
        actions: actions,
        skippedUuids: skipped,
      );
      expect(d3.manualSkipSegment?.uuid, 'in-1');
      expect(d3.autoSkipSegment, isNull);

      // Inside off filler segment
      final d4 = SponsorBlockEngine.evaluate(
        positionSec: 95.0,
        segments: segments,
        enabled: true,
        actions: actions,
        skippedUuids: skipped,
      );
      expect(d4.autoSkipSegment, isNull);
      expect(d4.manualSkipSegment, isNull);

      // Master toggle off
      final d5 = SponsorBlockEngine.evaluate(
        positionSec: 32.0,
        segments: segments,
        enabled: false,
        actions: actions,
        skippedUuids: const {},
      );
      expect(d5.autoSkipSegment, isNull);
    });
  });

  group('ReVanced Models & Watch Progress', () {
    test('ReturnYouTubeDislike compact formatting', () {
      expect(ReturnYouTubeDislikeData.formatCompactCount(420), '420');
      expect(ReturnYouTubeDislikeData.formatCompactCount(1540), '1.5K');
      expect(ReturnYouTubeDislikeData.formatCompactCount(12500), '13K');
      expect(ReturnYouTubeDislikeData.formatCompactCount(2450000), '2.5M');
      expect(ReturnYouTubeDislikeData.formatCompactCount(1500000000), '1.5B');
    });

    test('parses watch details, comments, qualities & captions', () {
      final watch = YoutubeWatchDetails.fromJson({
        'id': 'dQw4w9WgXcQ',
        'title': 'Releasing My AI Model',
        'views': '2,450,123 views',
        'short_views': '2.4M views',
        'like_count': '215K',
        'channel_id': 'UC-lHJZR3Gqxm24_Vd_AJ5Yw',
        'channel_name': 'PewDiePie',
        'chapters': [
          {'title': 'Intro', 'start_sec': 0},
          {'title': 'Benchmarks', 'start_sec': 125},
        ],
        'related': [
          {'id': 'H9NJenpBV2I', 'title': 'Related', 'is_short': true},
        ],
      });
      expect(watch.chapters.length, 2);
      expect(watch.chapters[1].start, const Duration(seconds: 125));
      expect(watch.related.first.isShort, isTrue);

      final meta = YoutubeStreamMeta.fromJson({
        'id': 'dQw4w9WgXcQ',
        'live': false,
        'mp4': 'https://rr1.googlevideo.com/v.mp4',
        'qualities': [
          {'label': '720p', 'height': 720, 'itag': 22, 'url': 'https://rr1.googlevideo.com/720'},
          {'label': '360p', 'height': 360, 'itag': 18, 'url': 'https://rr1.googlevideo.com/360'},
        ],
        'captions': [
          {'lang_code': 'en', 'name': 'English', 'base_url': 'https://www.youtube.com/api/timedtext?lang=en'},
        ],
      });
      expect(meta.qualities.length, 2);
      expect(meta.captions.single.langCode, 'en');
    });

    test('saves and resumes watch progress cleanly', () {
      final s = YoutubeRevancedSettings.instance;
      s.saveWatchProgress(
        'vidResume01',
        const Duration(seconds: 90),
        const Duration(seconds: 300),
      );
      expect(s.getResumePosition('vidResume01'), const Duration(seconds: 90));
      expect(s.getProgressRatio('vidResume01'), closeTo(0.3, 0.01));

      // Completed video (>95%) must not resume at end
      s.saveWatchProgress(
        'vidResume01',
        const Duration(seconds: 295),
        const Duration(seconds: 300),
      );
      expect(s.getResumePosition('vidResume01'), isNull);
    });
  });

  testWidgets('Watch Page renders action pills & quality switcher cleanly on mobile',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final adapters = <_TestAdapter>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: [AppSkinExtension(AppSkinManager.currentSkin)],
        ),
        home: YoutubePlayerScreen(
          video: const YoutubeVideo(
            id: 'dQw4w9WgXcQ',
            title: 'Releasing My AI Model',
            uploader: 'PewDiePie',
            channelId: 'UC-lHJZR3Gqxm24_Vd_AJ5Yw',
            views: '2.4M views',
          ),
          adapterFactory: () {
            final a = _TestAdapter();
            adapters.add(a);
            return a;
          },
          streamResolver: (id) async => const YoutubeStreamMeta(
            id: 'dQw4w9WgXcQ',
            live: false,
            mp4: 'https://rr1.googlevideo.com/videoplayback?itag=22',
            qualities: [
              YoutubeStreamQuality(
                label: '720p',
                height: 720,
                itag: 22,
                url: 'https://rr1.googlevideo.com/videoplayback?itag=22',
              ),
              YoutubeStreamQuality(
                label: '360p',
                height: 360,
                itag: 18,
                url: 'https://rr1.googlevideo.com/videoplayback?itag=18',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Releasing My AI Model'), findsOneWidget);
    expect(find.text('PewDiePie'), findsOneWidget);
    expect(find.text('Share'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Subscribe'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Switch quality to 360p via Settings -> Quality
    await tester.tap(find.byKey(const Key('revanced_settings_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Quality'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('360p'));
    await tester.pumpAndSettle();

    expect(adapters.length, 2);
    expect(adapters.last.openedUrls.single, contains('itag=18'));
    expect(adapters.last.seeks, contains(const Duration(seconds: 40)));
  });
}
