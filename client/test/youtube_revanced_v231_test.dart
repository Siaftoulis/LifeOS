import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/repositories/models/youtube_models.dart';
import 'package:lifeos_client/core/repositories/youtube_repository.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/revanced_settings_page.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_client_dashboard.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_revanced_settings.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/youtube_client/youtube_shorts_viewer.dart';
import 'package:lifeos_client/theme/app_skin_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await YoutubeRevancedSettings.instance.resetAllToDefaults();
  });

  tearDown(() async {
    await YoutubeRevancedSettings.instance.resetAllToDefaults();
  });

  group('YoutubeRevancedSettings v2.3.1', () {
    test('JSON export/import roundtrips settings and reset restores defaults',
        () async {
      final s = YoutubeRevancedSettings.instance;
      s.amoledBlack = true;
      s.headerLogoStyle = 'Minimal';
      s.feedLayout = '3-col';
      s.roundedFeedThumbnails = true;
      s.hideChannelAvatarsOnCards = true;
      s.compactFeedCards = true;
      s.hideFilterBar = true;
      s.hideSubsChannelStrip = true;
      s.hideWatchedVideos = true;
      s.hideLiveInFeed = true;
      s.hideUpcomingInFeed = true;
      s.hideMixPlaylists = true;
      s.hideMembersOnly = true;
      s.addKeywordFilter('clickbait');
      s.blockChannel('SpamChannel');
      s.hideShorts = true;
      s.hideShortsInSubs = true;
      s.hideShortsInSearch = true;
      s.shortsLayout = 'Compact';
      s.hideShortsBadge = true;
      s.wideSearchBar = true;
      s.hideSubscriptionsNavTab = true;
      s.hideNavLabels = true;
      s.showDownloadsShortcut = true;
      s.defaultQuality = '1080p';
      s.preferredCodec = 'VP9';
      s.defaultSpeed = 1.5;
      s.customSpeedChips = false;
      s.rememberSpeedPerVideo = true;
      s.autoRepeatDefault = true;
      s.audioOnlyDefault = true;
      s.seekbarColorKey = 'cyan';
      s.thumbnailProgressHeight = 4.5;
      s.hideBufferedBar = true;
      s.seekbarTapToSeek = false;
      s.enablePortraitSwipes = true;
      s.swipeSensitivity = 1.4;
      s.longPressBoostSpeed = 2.5;
      s.hideActionShare = true;
      s.hideCommentsSection = true;
      s.rydShowPercentage = true;
      s.rydShowRatioBar = false;
      s.deArrowEnabled = true;
      s.autoEnableCaptions = true;
      s.preferredCaptionLang = 'el';
      s.captionFontScale = 1.3;
      s.captionColorKey = 'yellow';
      s.autoHideSeconds = 5;
      s.recordSponsorSkip(42.5);

      final exported = s.exportSettingsJson();
      await s.resetAllToDefaults();
      expect(s.amoledBlack, isFalse);
      expect(s.feedLayout, 'Auto');
      expect(s.keywordFilters, isEmpty);
      expect(s.blockedChannels, isEmpty);
      expect(s.customSpeedChips, isTrue);

      final ok = s.importSettingsJson(exported);
      expect(ok, isTrue);
      expect(s.amoledBlack, isTrue);
      expect(s.headerLogoStyle, 'Minimal');
      expect(s.feedLayout, '3-col');
      expect(s.roundedFeedThumbnails, isTrue);
      expect(s.hideChannelAvatarsOnCards, isTrue);
      expect(s.compactFeedCards, isTrue);
      expect(s.hideFilterBar, isTrue);
      expect(s.hideSubsChannelStrip, isTrue);
      expect(s.hideWatchedVideos, isTrue);
      expect(s.hideLiveInFeed, isTrue);
      expect(s.hideUpcomingInFeed, isTrue);
      expect(s.hideMixPlaylists, isTrue);
      expect(s.hideMembersOnly, isTrue);
      expect(s.keywordFilters, contains('clickbait'));
      expect(s.blockedChannels, contains('SpamChannel'));
      expect(s.hideShorts, isTrue);
      expect(s.hideShortsInSubs, isTrue);
      expect(s.hideShortsInSearch, isTrue);
      expect(s.shortsLayout, 'Compact');
      expect(s.hideShortsBadge, isTrue);
      expect(s.wideSearchBar, isTrue);
      expect(s.hideSubscriptionsNavTab, isTrue);
      expect(s.hideNavLabels, isTrue);
      expect(s.showDownloadsShortcut, isTrue);
      expect(s.defaultQuality, '1080p');
      expect(s.preferredCodec, 'VP9');
      expect(s.defaultSpeed, 1.5);
      expect(s.customSpeedChips, isFalse);
      expect(s.rememberSpeedPerVideo, isTrue);
      expect(s.autoRepeatDefault, isTrue);
      expect(s.audioOnlyDefault, isTrue);
      expect(s.seekbarColorKey, 'cyan');
      expect(s.thumbnailProgressHeight, 4.5);
      expect(s.hideBufferedBar, isTrue);
      expect(s.seekbarTapToSeek, isFalse);
      expect(s.enablePortraitSwipes, isTrue);
      expect(s.swipeSensitivity, closeTo(1.4, 0.001));
      expect(s.longPressBoostSpeed, 2.5);
      expect(s.hideActionShare, isTrue);
      expect(s.hideCommentsSection, isTrue);
      expect(s.rydShowPercentage, isTrue);
      expect(s.rydShowRatioBar, isFalse);
      expect(s.deArrowEnabled, isTrue);
      expect(s.autoEnableCaptions, isTrue);
      expect(s.preferredCaptionLang, 'el');
      expect(s.captionFontScale, closeTo(1.3, 0.001));
      expect(s.captionColorKey, 'yellow');
      expect(s.autoHideSeconds, 5);
      expect(s.sbSkippedCount, greaterThanOrEqualTo(1));

      expect(s.importSettingsJson('not valid json'), isFalse);
    });

    test('shouldHideVideo filters Shorts per surface, flags, keywords & channels',
        () {
      final s = YoutubeRevancedSettings.instance;
      const shortVid = YoutubeVideo(
        id: 'short000001',
        title: 'Quick tip',
        uploader: 'CreatorA',
        isShort: true,
      );
      const liveVid = YoutubeVideo(
        id: 'live0000001',
        title: 'Live stream',
        uploader: 'CreatorB',
        live: true,
      );
      const upcomingVid = YoutubeVideo(
        id: 'upcom000001',
        title: 'Premiere tonight',
        uploader: 'CreatorC',
        isUpcoming: true,
      );
      const mixVid = YoutubeVideo(
        id: 'mix00000001',
        title: 'My Mix',
        uploader: 'YouTube',
        isMix: true,
      );
      const membersVid = YoutubeVideo(
        id: 'membr000001',
        title: 'VIP stream',
        uploader: 'CreatorD',
        isMembersOnly: true,
      );
      const watchedVid = YoutubeVideo(
        id: 'watch000001',
        title: 'Already seen',
        uploader: 'CreatorE',
        isWatched: true,
      );
      const normalVid = YoutubeVideo(
        id: 'norm0000001',
        title: 'Deep dive into Go concurrency',
        uploader: 'Gopher',
        channelId: 'UCgopher123',
      );

      // Per-surface Shorts toggles work independently when master kill switch is off
      expect(s.shouldHideVideo(shortVid, context: 'home'), isFalse);
      expect(s.shouldHideVideo(shortVid, context: 'channel'), isFalse);
      expect(s.shouldHideVideo(shortVid, context: 'related'), isFalse);
      expect(s.shouldHideVideo(liveVid), isFalse);

      // Default ON: Members-only and Premium/Paid content are hidden automatically
      expect(s.hideMembersOnly, isTrue);
      expect(s.hidePremiumContent, isTrue);
      expect(s.shouldHideVideo(membersVid), isTrue);
      const paidVid = YoutubeVideo(
        id: 'paid0000001',
        title: 'Blockbuster Movie',
        uploader: 'YouTube Movies',
        isPaid: true,
      );
      const premiumVid = YoutubeVideo(
        id: 'prem0000001',
        title: 'Originals Series',
        uploader: 'YouTube',
        isPremium: true,
      );
      const rentTextVid = YoutubeVideo(
        id: 'rent0000001',
        title: 'Indie Film (Buy or rent)',
        uploader: 'Cinema',
      );
      expect(s.shouldHideVideo(paidVid), isTrue);
      expect(s.shouldHideVideo(premiumVid), isTrue);
      expect(s.shouldHideVideo(rentTextVid), isTrue);
      s.hidePremiumContent = false;
      expect(s.shouldHideVideo(paidVid), isFalse);
      expect(s.shouldHideVideo(premiumVid), isFalse);
      s.hidePremiumContent = true;

      s.hideShortsShelf = true;
      expect(s.shouldHideVideo(shortVid, context: 'home'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'subscriptions'), isFalse);
      s.hideShortsShelf = false;

      s.hideShortsInSubs = true;
      s.hideShortsInSearch = true;
      s.hideShortsOnChannels = true;
      s.hideShortsInRelated = true;
      expect(s.shouldHideVideo(shortVid, context: 'subscriptions'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'search'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'channel'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'related'), isTrue);
      s.hideShortsInSubs = false;
      s.hideShortsInSearch = false;
      s.hideShortsOnChannels = false;
      s.hideShortsInRelated = false;

      // Master kill switch hides Shorts across ALL surfaces
      s.hideShorts = true;
      expect(s.shouldHideVideo(shortVid, context: 'home'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'subscriptions'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'search'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'channel'), isTrue);
      expect(s.shouldHideVideo(shortVid, context: 'related'), isTrue);

      // Flags
      s.hideLiveInFeed = true;
      s.hideUpcomingInFeed = true;
      s.hideMixPlaylists = true;
      s.hideMembersOnly = true;
      s.hideWatchedVideos = true;
      expect(s.shouldHideVideo(liveVid), isTrue);
      expect(s.shouldHideVideo(upcomingVid), isTrue);
      expect(s.shouldHideVideo(mixVid), isTrue);
      expect(s.shouldHideVideo(membersVid), isTrue);
      expect(s.shouldHideVideo(watchedVid), isTrue);
      expect(s.shouldHideVideo(normalVid), isFalse);

      // Keyword & blocked channel filters (case-insensitive)
      s.addKeywordFilter('CONCURRENCY');
      expect(s.shouldHideVideo(normalVid), isTrue);
      s.removeKeywordFilter('CONCURRENCY');
      expect(s.shouldHideVideo(normalVid), isFalse);

      s.blockChannel('ucgopher123');
      expect(s.shouldHideVideo(normalVid), isTrue);
      s.unblockChannel('ucgopher123');
      expect(s.shouldHideVideo(normalVid), isFalse);
    });

    test('formatShareUrl, speed options, title lines & colors work cleanly', () {
      final s = YoutubeRevancedSettings.instance;
      expect(s.formatShareUrl('dQw4w9WgXcQ'), 'https://youtu.be/dQw4w9WgXcQ');
      expect(
        s.formatShareUrl('dQw4w9WgXcQ', seconds: 42),
        'https://youtu.be/dQw4w9WgXcQ?t=42',
      );
      expect(
        s.formatShareUrl('dQw4w9WgXcQ', seconds: 3),
        'https://youtu.be/dQw4w9WgXcQ',
      );
      s.includeTimestampOnShare = false;
      expect(
        s.formatShareUrl('dQw4w9WgXcQ', seconds: 42),
        'https://youtu.be/dQw4w9WgXcQ',
      );
      s.sanitizeShareLinks = false;
      s.includeTimestampOnShare = true;
      expect(
        s.formatShareUrl('dQw4w9WgXcQ', seconds: 42),
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s',
      );

      expect(s.availableSpeedOptions, contains(1.1));
      expect(s.availableSpeedOptions, contains(3.0));
      s.customSpeedChips = false;
      expect(s.availableSpeedOptions, isNot(contains(1.1)));
      expect(s.availableSpeedOptions, isNot(contains(3.0)));

      s.feedTitleLines = '1 line';
      expect(s.maxTitleLines, 1);
      s.feedTitleLines = 'Full';
      expect(s.maxTitleLines, isNull);
      s.feedTitleLines = '2 lines';
      expect(s.maxTitleLines, 2);

      s.rememberSpeedPerVideo = true;
      s.defaultSpeed = 1.0;
      s.recordVideoSpeed('vidA', 1.75);
      expect(s.speedForVideo('vidA'), 1.75);
      expect(s.speedForVideo('vidB'), 1.0);

      expect(
        YoutubeRevancedSettings.resolveSeekbarColor(
          'cyan',
          Colors.red,
          Colors.blue,
        ),
        const Color(0xFF00E5FF),
      );
      expect(
        YoutubeRevancedSettings.resolveSeekbarColor(
          'accent',
          Colors.red,
          Colors.blue,
        ),
        Colors.blue,
      );
      expect(
        YoutubeRevancedSettings.resolveCaptionColor('yellow'),
        const Color(0xFFFFEA00),
      );
    });

    test('parses YoutubeVideo flags, YoutubeFeedResult & DeArrowData JSON', () {
      final regular = YoutubeVideo.fromJson({
        'id': 'vid00000001',
        'title': 'Full video',
        'is_mix': true,
        'is_members_only': true,
        'is_upcoming': false,
        'is_watched': true,
      });
      final shortItem = YoutubeVideo.fromJson({
        'id': 'sht00000001',
        'title': 'Portrait short',
        'is_short': true,
        'thumbnail': 'https://i.ytimg.com/vi/sht00000001/oar2.jpg',
      });
      final feed = YoutubeFeedResult(
        items: [regular],
        shorts: [shortItem],
        fallback: true,
        chips: const [YoutubeFeedChip(label: 'All')],
      );
      expect(feed.items.single.isMix, isTrue);
      expect(feed.items.single.isMembersOnly, isTrue);
      expect(feed.items.single.isWatched, isTrue);
      expect(feed.shorts.single.isShort, isTrue);
      expect(feed.shorts.single.thumbnail, contains('oar2.jpg'));
      expect(feed.fallback, isTrue);

      final da = DeArrowData.fromJson({
        'id': 'vid00000001',
        'title': 'Clean Non-Clickbait Title',
        'thumbnail': 'https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=vid00000001',
        'unavailable': false,
      });
      expect(da.title, 'Clean Non-Clickbait Title');
      expect(da.thumbnail, contains('dearrow-thumb.ajay.app'));
      expect(da.unavailable, isFalse);
    });
  });

  testWidgets(
      'YoutubeClientDashboard wraps bottom nav in SafeArea and respects nav/AMOLED settings',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() {
      YoutubeRepository.instance.dispose();
      return tester.binding.setSurfaceSize(null);
    });

    final s = YoutubeRevancedSettings.instance;
    await s.ensureLoaded();
    s.update(() {
      s.amoledBlack = true;
      s.wideSearchBar = true;
      s.hideSubscriptionsNavTab = true;
      s.showDownloadsShortcut = true;
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: [AppSkinExtension(AppSkinManager.currentSkin)],
        ),
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(390, 844),
            padding: EdgeInsets.only(bottom: 48),
          ),
          child: YoutubeClientDashboard(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final safeAreaFinder = find.byKey(const Key('yt_bottom_nav_safe_area'));
    expect(safeAreaFinder, findsOneWidget);
    final safeArea = tester.widget<SafeArea>(safeAreaFinder);
    expect(safeArea.top, isFalse);
    expect(safeArea.bottom, isTrue);

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Subscriptions'), findsNothing);
    expect(find.text('Downloads'), findsOneWidget);
    expect(find.text('You'), findsOneWidget);
  });

  testWidgets(
      'RevancedSettingsPage renders all categories and filters live via search bar',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: [AppSkinExtension(AppSkinManager.currentSkin)],
        ),
        home: const RevancedSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('ReVanced Settings'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Appearance & Theme'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('revanced_settings_search_field')),
      'SponsorBlock',
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.text('SponsorBlock'),
      ),
      findsOneWidget,
    );
    expect(find.text('Appearance & Theme'), findsNothing);

    await tester.enterText(
      find.byKey(const Key('revanced_settings_search_field')),
      'DeArrow',
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.text('DeArrow & Alternative Thumbnails'),
      ),
      findsOneWidget,
    );
    expect(find.text('Swipe & Gesture Controls'), findsNothing);
  });

  testWidgets(
      'YoutubeShortsViewer renders Short metadata and recovers cleanly on missing stream',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const items = [
      YoutubeVideo(
        id: 'short000001',
        title: 'First Vertical Short',
        uploader: 'DemoCreator',
        views: '12K views',
        isShort: true,
      ),
      YoutubeVideo(
        id: 'short000002',
        title: 'Second Vertical Short',
        uploader: 'DemoCreator',
        isShort: true,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: [AppSkinExtension(AppSkinManager.currentSkin)],
        ),
        home: YoutubeShortsViewer(
          shorts: items,
          streamResolver: (id) async => const YoutubeStreamMeta(
            id: 'short000001',
            live: false,
            error: 'Stream unavailable',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Shorts'), findsOneWidget);
    expect(find.text('First Vertical Short'), findsOneWidget);
    expect(find.text('DemoCreator'), findsOneWidget);
    expect(find.text('Could not play this Short'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
  });
}
