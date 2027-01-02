import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/repositories/models/youtube_models.dart';
import 'revanced_settings_page.dart';

enum SponsorBlockAction { autoSkip, manualSkip, off }

class SponsorBlockCategoryMeta {
  const SponsorBlockCategoryMeta({
    required this.key,
    required this.label,
    required this.description,
    required this.color,
    required this.defaultAction,
  });

  final String key;
  final String label;
  final String description;
  final Color color;
  final SponsorBlockAction defaultAction;
}

class WatchProgressEntry {
  const WatchProgressEntry({
    required this.positionSec,
    required this.durationSec,
    required this.updatedAtMs,
  });

  factory WatchProgressEntry.fromJson(Map<String, dynamic> json) =>
      WatchProgressEntry(
        positionSec: (json['pos'] as num?)?.toInt() ?? 0,
        durationSec: (json['dur'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['ts'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'pos': positionSec,
        'dur': durationSec,
        'ts': updatedAtMs,
      };

  final int positionSec;
  final int durationSec;
  final int updatedAtMs;

  double get ratio {
    if (durationSec <= 0 || positionSec <= 0) return 0.0;
    return (positionSec / durationSec).clamp(0.0, 1.0);
  }
}

/// Evaluation result from [SponsorBlockEngine.evaluate].
class SponsorBlockDecision {
  const SponsorBlockDecision({
    this.autoSkipSegment,
    this.manualSkipSegment,
  });

  final SponsorBlockSegment? autoSkipSegment;
  final SponsorBlockSegment? manualSkipSegment;
}

/// Pure, deterministic SponsorBlock evaluation engine.
class SponsorBlockEngine {
  static SponsorBlockDecision evaluate({
    required double positionSec,
    required List<SponsorBlockSegment> segments,
    required bool enabled,
    required Map<String, SponsorBlockAction> actions,
    required Set<String> skippedUuids,
  }) {
    if (!enabled || segments.isEmpty || positionSec < 0) {
      return const SponsorBlockDecision();
    }
    for (final seg in segments) {
      if (seg.end <= seg.start) continue;
      if (positionSec >= seg.start && positionSec < seg.end - 0.35) {
        final mode = actions[seg.category] ?? SponsorBlockAction.off;
        if (mode == SponsorBlockAction.off) continue;
        if (mode == SponsorBlockAction.autoSkip &&
            !skippedUuids.contains(seg.uuid)) {
          return SponsorBlockDecision(autoSkipSegment: seg);
        }
        if (mode == SponsorBlockAction.manualSkip) {
          return SponsorBlockDecision(manualSkipSegment: seg);
        }
      }
    }
    return const SponsorBlockDecision();
  }
}

/// Complete persistent YouTube ReVanced / RVX settings store, local watch
/// progress, search history, keyword/channel filters, SponsorBlock stats, and
/// JSON backup/import/export.
class YoutubeRevancedSettings extends ChangeNotifier {
  YoutubeRevancedSettings._();

  static final YoutubeRevancedSettings instance = YoutubeRevancedSettings._();

  static const List<SponsorBlockCategoryMeta> categories = [
    SponsorBlockCategoryMeta(
      key: 'sponsor',
      label: 'Sponsor',
      description: 'Paid promotion, paid referrals, and direct advertisements',
      color: Color(0xFF00D400),
      defaultAction: SponsorBlockAction.autoSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'selfpromo',
      label: 'Unpaid / Self Promotion',
      description: 'Merch, Patreon, channel plugs, and self-sponsorships',
      color: Color(0xFFFFFF00),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'interaction',
      label: 'Interaction Reminder',
      description: 'Like, subscribe, and notification bell reminders',
      color: Color(0xFFCC00FF),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'intro',
      label: 'Intermission / Intro',
      description: 'Intro animations, pauses, and static title cards',
      color: Color(0xFF00FFFF),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'outro',
      label: 'Endcards / Credits',
      description: 'Credits or YouTube endcard overlays',
      color: Color(0xFF0202ED),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'preview',
      label: 'Preview / Recap',
      description: 'Quick recap of previous episodes or preview of current video',
      color: Color(0xFF008FD6),
      defaultAction: SponsorBlockAction.manualSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'music_offtopic',
      label: 'Non-Music Section',
      description: 'Non-music intros, outros, and skits in music videos',
      color: Color(0xFFFF9900),
      defaultAction: SponsorBlockAction.autoSkip,
    ),
    SponsorBlockCategoryMeta(
      key: 'filler',
      label: 'Filler Tangent / Jokes',
      description: 'Tangential scenes added only for filler or humor',
      color: Color(0xFF7300FF),
      defaultAction: SponsorBlockAction.off,
    ),
  ];

  static const List<String> qualityChoices = [
    'Auto',
    '2160p',
    '1440p',
    '1080p',
    '720p',
    '480p',
    '360p',
  ];

  static const List<String> codecChoices = ['Auto', 'H.264', 'VP9'];
  static const List<int> seekStepChoices = [5, 10, 15, 20, 30];
  static const List<double> boostSpeedChoices = [1.5, 2.0, 2.5, 3.0];
  static const List<double> defaultSpeedChoices = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];
  static const List<int> autoHideChoices = [2, 3, 5, 8, 0]; // 0 = never
  static const List<String> startPageChoices = [
    'home',
    'subscriptions',
    'you',
    'downloads',
  ];
  static const List<String> headerLogoChoices = [
    'YouTube RV',
    'YouTube',
    'Minimal',
    'Hidden',
  ];
  static const List<String> feedLayoutChoices = [
    'Auto',
    'List',
    '2-col',
    '3-col',
    '4-col',
  ];
  static const List<String> titleLinesChoices = ['2 lines', 'Full', '1 line'];
  static const List<String> shortsLayoutChoices = ['Shelf', 'Compact'];
  static const List<String> captionLangChoices = ['auto', 'en', 'el', 'es', 'de', 'fr'];
  static const List<String> seekbarColorKeys = [
    'red',
    'accent',
    'cyan',
    'emerald',
    'gold',
    'purple',
    'pink',
    'white',
  ];
  static const List<String> captionColorKeys = ['white', 'yellow', 'cyan'];

  static const _prefsKey = 'lifeos_yt_revanced_settings_v2';
  static const _legacyPrefsKey = 'lifeos_yt_revanced_settings_v1';
  static const _progressKey = 'lifeos_yt_watch_progress_v1';
  static const _searchHistoryKey = 'lifeos_yt_search_history_v1';
  static const _localHistoryKey = 'lifeos_yt_local_history_v1';
  static const _localWatchLaterKey = 'lifeos_yt_local_watch_later_v1';

  bool _loaded = false;

  // ── 1. General ──
  String startPage = 'home';
  bool rememberLastTab = false;
  int lastVisitedTabIndex = 0;
  bool disableAutoFeedRefresh = false;
  bool confirmExitPlayer = false;
  bool openLinksExternal = true;
  String defaultSearchFilter = 'all';
  String feedTitleLines = '2 lines'; // '1 line' | '2 lines' | 'Full'
  bool sanitizeShareLinks = true;
  bool includeTimestampOnShare = true;
  bool showCopyUrlButton = true;

  // ── 2. Appearance & Theme ──
  bool amoledBlack = false;
  String headerLogoStyle = 'YouTube RV';
  bool hideSessionTimerIcon = false;
  String feedLayout = 'Auto'; // Auto | List | 2-col | 3-col | 4-col
  bool roundedFeedThumbnails = false;
  bool hideChannelAvatarsOnCards = false;
  bool compactFeedCards = false;

  // ── 3. Feed & Layout Filters ──
  bool hideFilterBar = false;
  bool hideSubsChannelStrip = false;
  bool hideWatchedVideos = false;
  bool hideLiveInFeed = false;
  bool hideUpcomingInFeed = false;
  bool hideMixPlaylists = false;
  bool hideMembersOnly = true;
  bool hidePremiumContent = true;
  List<String> keywordFilters = [];
  List<String> blockedChannels = [];

  // ── 4. Shorts ──
  bool hideShorts = false; // master kill switch across ALL surfaces
  bool hideShortsInSubs = false;
  bool hideShortsInSearch = false;
  bool hideShortsShelf = false;
  bool hideShortsOnChannels = false;
  bool hideShortsInRelated = false;
  String shortsLayout = 'Shelf'; // Shelf | Compact
  bool hideShortsBadge = false;

  // ── 5. Navigation & Toolbar ──
  bool wideSearchBar = false;
  bool hideSubscriptionsNavTab = false;
  bool hideYouNavTab = false;
  bool hideNavLabels = false;
  bool showDownloadsShortcut = false;

  // ── 6. Video & Quality ──
  String defaultQuality = 'Auto';
  String preferredCodec = 'Auto'; // Auto | H.264 | VP9
  double defaultSpeed = 1.0;
  bool customSpeedChips = true; // unlocks 1.1x, 1.2x, 2.5x, 3.0x in picker
  bool rememberSpeedPerVideo = false;
  bool autoRepeatDefault = false;
  bool autoplayNext = true;
  bool backgroundPlayback = true;
  bool audioOnlyDefault = false;
  final Map<String, double> perVideoSpeeds = {};

  // ── 7. Player Controls & Overlay ──
  bool hidePrevNextButtons = false;
  bool hideAutoplayToggle = false;
  bool hideCaptionsButton = false;
  bool hideQualityButton = false;
  bool hideLoopButton = false;
  bool hideLockButton = false;
  bool hideSettingsButton = false;
  bool hideMinimizeButton = false;
  bool showRemainingTimeDefault = false;
  bool compactFullscreenControls = false;
  double playerOverlayOpacity = 0.80; // 0.2 .. 0.95
  bool hidePlayerButtonBg = false;
  int autoHideSeconds = 3; // 0 = never
  bool ambientMode = true;
  bool bypassAmbientRestrictions = true;
  bool hideEndScreenCards = false;
  bool hidePlayerWatermark = true;
  bool hideFullscreenPanelsButton = false;

  // ── 8. Seekbar & Progress Bar ──
  String seekbarColorKey = 'red';
  bool showThumbnailProgress = true;
  double thumbnailProgressHeight = 3.5; // 2.0 .. 5.0
  bool hideBufferedBar = false;
  bool showChapterMarkers = true;
  bool showSponsorSegmentsOnSeekbar = true;
  bool seekbarTapToSeek = true;
  bool showCurrentChapterInBar = true;

  // ── 9. Swipe & Gesture Controls ──
  bool enableBrightnessSwipe = true;
  bool enableVolumeSwipe = true;
  bool enableHorizontalSeekSwipe = true;
  double swipeSensitivity = 1.0; // 0.5 .. 2.0
  bool enablePortraitSwipes = false;
  bool ignoreSwipesWhenLocked = true;
  bool enableDoubleTapSeek = true;
  int seekStepSeconds = 10;
  bool enableLongPressBoost = true;
  double longPressBoostSpeed = 2.0;

  // ── 10. Watch Page & Action Buttons ──
  bool hideActionLike = false;
  bool hideActionDislike = false;
  bool hideActionShare = false;
  bool hideActionDownload = false;
  bool hideActionSave = false;
  bool hideActionAudio = false;
  bool hideActionQuality = false;
  bool hideActionSponsorBlock = false;
  bool hideActionExternal = false;
  bool hideCommentsSection = false;
  bool hideChaptersStrip = false;
  bool hideSubscribeButton = false;
  bool hideRelatedVideos = false;
  bool autoExpandDescription = false;
  bool showExactViewsInWatch = false;

  // ── 11. SponsorBlock ──
  bool sponsorBlockEnabled = true;
  bool sbShowSkipToast = true;
  int sbToastDurationSeconds = 5;
  int sbSkippedCount = 0;
  double sbSecondsSaved = 0.0;
  final Map<String, SponsorBlockAction> categoryActions = {
    for (final c in categories) c.key: c.defaultAction,
  };

  // ── 12. Return YouTube Dislike ──
  bool rydEnabled = true;
  bool rydShowPercentage = false;
  bool rydShowRatioBar = true;
  bool rydCompactPill = false;

  // ── 13. DeArrow & Alternative Thumbnails ──
  bool deArrowEnabled = false;
  bool deArrowReplaceTitle = true;
  bool deArrowReplaceThumbnail = true;

  // ── 14. Captions & Subtitles ──
  bool autoEnableCaptions = false;
  String preferredCaptionLang = 'auto';
  double captionFontScale = 1.0; // 0.8 .. 1.6
  double captionBgOpacity = 0.78; // 0.0 .. 0.95
  String captionColorKey = 'white';
  bool showCaptionsInMiniPlayer = false;

  // ── 15. Local State ──
  bool rememberPosition = true;
  List<String> searchHistory = [];
  List<YoutubeVideo> localHistory = [];
  List<YoutubeVideo> localWatchLater = [];
  final Map<String, WatchProgressEntry> watchProgress = {};

  static Color colorForCategory(String category) {
    for (final c in categories) {
      if (c.key == category) return c.color;
    }
    return const Color(0xFF00D400);
  }

  static Color resolveSeekbarColor(String key, Color defaultRed, Color accent) {
    switch (key) {
      case 'accent':
        return accent;
      case 'cyan':
        return const Color(0xFF00E5FF);
      case 'emerald':
        return const Color(0xFF00E676);
      case 'gold':
        return const Color(0xFFFFD54F);
      case 'purple':
        return const Color(0xFFBB86FC);
      case 'pink':
        return const Color(0xFFFF4081);
      case 'white':
        return Colors.white;
      case 'red':
      default:
        return defaultRed;
    }
  }

  static Color resolveCaptionColor(String key) {
    switch (key) {
      case 'yellow':
        return const Color(0xFFFFEA00);
      case 'cyan':
        return const Color(0xFF80D8FF);
      case 'white':
      default:
        return Colors.white;
    }
  }

  Color seekbarColor(Color defaultRed, Color accent) =>
      resolveSeekbarColor(seekbarColorKey, defaultRed, accent);

  Color get captionColor => resolveCaptionColor(captionColorKey);

  List<double> get availableSpeedOptions => customSpeedChips
      ? const [0.25, 0.5, 0.75, 1.0, 1.1, 1.2, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
      : const [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

  int? get maxTitleLines {
    switch (feedTitleLines) {
      case 'Full':
        return null;
      case '1 line':
        return 1;
      default:
        return 2;
    }
  }

  /// Formats a YouTube share URL obeying `sanitizeShareLinks` & timestamp settings.
  String formatShareUrl(String videoId, {int seconds = 0}) {
    final cleanId = Uri.encodeComponent(videoId.trim());
    final includeTs = includeTimestampOnShare && seconds > 5;
    if (sanitizeShareLinks) {
      return includeTs
          ? 'https://youtu.be/$cleanId?t=$seconds'
          : 'https://youtu.be/$cleanId';
    }
    return includeTs
        ? 'https://www.youtube.com/watch?v=$cleanId&t=${seconds}s'
        : 'https://www.youtube.com/watch?v=$cleanId';
  }

  /// Returns true if a video should be hidden by ReVanced Feed/Keyword/Channel filters.
  bool shouldHideVideo(
    YoutubeVideo v, {
    String context = 'home',
  }) {
    if (v.isShort) {
      if (hideShorts) return true; // Master kill switch across ALL surfaces
      if (context == 'home' && hideShortsShelf) return true;
      if (context == 'subscriptions' && hideShortsInSubs) return true;
      if (context == 'search' && hideShortsInSearch) return true;
      if (context == 'channel' && hideShortsOnChannels) return true;
      if (context == 'related' && hideShortsInRelated) return true;
    }
    if (hideWatchedVideos && (v.isWatched || getProgressRatio(v.id) >= 0.94)) {
      return true;
    }
    if (hideLiveInFeed && v.live) return true;
    if (hideUpcomingInFeed && v.isUpcoming) return true;
    if (hideMixPlaylists && v.isMix) return true;
    if (hideMembersOnly) {
      if (v.isMembersOnly) return true;
      final metaLow = '${v.views} ${v.published}'.toLowerCase();
      if (metaLow.contains('members only') || metaLow.contains('members-only')) {
        return true;
      }
    }
    if (hidePremiumContent) {
      if (v.isPaid || v.isPremium) return true;
      final metaLow = '${v.title} ${v.views} ${v.published}'.toLowerCase();
      if (metaLow.contains('buy or rent') ||
          metaLow.contains('rent or buy') ||
          metaLow.contains('youtube premium') ||
          metaLow.contains('available for purchase')) {
        return true;
      }
    }

    if (blockedChannels.isNotEmpty) {
      final lowUp = v.uploader.toLowerCase();
      final lowCid = v.channelId.toLowerCase();
      for (final b in blockedChannels) {
        final lb = b.trim().toLowerCase();
        if (lb.isEmpty) continue;
        if (lb == lowCid || (lowUp.isNotEmpty && lb == lowUp)) {
          return true;
        }
      }
    }

    if (keywordFilters.isNotEmpty) {
      final haystack = '${v.title} ${v.uploader}'.toLowerCase();
      for (final kw in keywordFilters) {
        final lkw = kw.trim().toLowerCase();
        if (lkw.isNotEmpty && haystack.contains(lkw)) {
          return true;
        }
      }
    }
    return false;
  }

  Map<String, dynamic> toSettingsMap() => {
        // General
        'start_page': startPage,
        'remember_last_tab': rememberLastTab,
        'last_tab_idx': lastVisitedTabIndex,
        'disable_auto_refresh': disableAutoFeedRefresh,
        'confirm_exit_player': confirmExitPlayer,
        'open_links_external': openLinksExternal,
        'default_search_filter': defaultSearchFilter,
        'feed_title_lines': feedTitleLines,
        'sanitize_share_links': sanitizeShareLinks,
        'include_ts_share': includeTimestampOnShare,
        'show_copy_url_btn': showCopyUrlButton,
        // Appearance
        'amoled_black': amoledBlack,
        'header_logo_style': headerLogoStyle,
        'hide_session_timer': hideSessionTimerIcon,
        'feed_layout': feedLayout,
        'rounded_thumbs': roundedFeedThumbnails,
        'hide_card_avatars': hideChannelAvatarsOnCards,
        'compact_cards': compactFeedCards,
        // Feed filters
        'hide_filter_bar': hideFilterBar,
        'hide_subs_strip': hideSubsChannelStrip,
        'hide_watched': hideWatchedVideos,
        'hide_live': hideLiveInFeed,
        'hide_upcoming': hideUpcomingInFeed,
        'hide_mix': hideMixPlaylists,
        'hide_members': hideMembersOnly,
        'hide_premium_paid': hidePremiumContent,
        'keywords': keywordFilters,
        'blocked_channels': blockedChannels,
        // Shorts
        'hide_shorts': hideShorts,
        'hide_shorts_subs': hideShortsInSubs,
        'hide_shorts_search': hideShortsInSearch,
        'hide_shorts_channels': hideShortsOnChannels,
        'hide_shorts_related': hideShortsInRelated,
        'hide_shorts_shelf': hideShortsShelf,
        'shorts_layout': shortsLayout,
        'hide_shorts_badge': hideShortsBadge,
        // Nav
        'wide_search_bar': wideSearchBar,
        'hide_subs_nav': hideSubscriptionsNavTab,
        'hide_you_nav': hideYouNavTab,
        'hide_nav_labels': hideNavLabels,
        'show_downloads_shortcut': showDownloadsShortcut,
        // Video & quality
        'default_quality': defaultQuality,
        'preferred_codec': preferredCodec,
        'default_speed': defaultSpeed,
        'custom_speed_chips': customSpeedChips,
        'remember_speed_video': rememberSpeedPerVideo,
        'auto_repeat': autoRepeatDefault,
        'autoplay': autoplayNext,
        'bg_play': backgroundPlayback,
        'audio_only_default': audioOnlyDefault,
        // Player controls
        'hide_prev_next': hidePrevNextButtons,
        'hide_autoplay_btn': hideAutoplayToggle,
        'hide_cc_btn': hideCaptionsButton,
        'hide_quality_btn': hideQualityButton,
        'hide_loop_btn': hideLoopButton,
        'hide_lock_btn': hideLockButton,
        'hide_settings_btn': hideSettingsButton,
        'hide_minimize_btn': hideMinimizeButton,
        'show_remaining_default': showRemainingTimeDefault,
        'compact_fs_controls': compactFullscreenControls,
        'overlay_opacity': playerOverlayOpacity,
        'hide_player_btn_bg': hidePlayerButtonBg,
        'auto_hide_sec': autoHideSeconds,
        'ambient': ambientMode,
        'bypass_ambient': bypassAmbientRestrictions,
        'hide_end_cards': hideEndScreenCards,
        'hide_watermark': hidePlayerWatermark,
        'hide_fs_panels_btn': hideFullscreenPanelsButton,
        // Seekbar
        'seekbar_color': seekbarColorKey,
        'show_thumb_progress': showThumbnailProgress,
        'thumb_progress_h': thumbnailProgressHeight,
        'hide_buffered_bar': hideBufferedBar,
        'show_chapter_markers': showChapterMarkers,
        'show_sb_seekbar': showSponsorSegmentsOnSeekbar,
        'seekbar_tap': seekbarTapToSeek,
        'show_chapter_bar': showCurrentChapterInBar,
        // Swipe & gestures
        'swipe_brightness': enableBrightnessSwipe,
        'swipe_volume': enableVolumeSwipe,
        'swipe_seek': enableHorizontalSeekSwipe,
        'swipe_sensitivity': swipeSensitivity,
        'portrait_swipes': enablePortraitSwipes,
        'ignore_swipes_locked': ignoreSwipesWhenLocked,
        'double_tap_seek': enableDoubleTapSeek,
        'seek_step': seekStepSeconds,
        'long_press_boost': enableLongPressBoost,
        'boost_speed': longPressBoostSpeed,
        // Watch page
        'hide_act_like': hideActionLike,
        'hide_act_dislike': hideActionDislike,
        'hide_act_share': hideActionShare,
        'hide_act_download': hideActionDownload,
        'hide_act_save': hideActionSave,
        'hide_act_audio': hideActionAudio,
        'hide_act_quality': hideActionQuality,
        'hide_act_sb': hideActionSponsorBlock,
        'hide_act_ext': hideActionExternal,
        'hide_comments': hideCommentsSection,
        'hide_chapters_strip': hideChaptersStrip,
        'hide_subscribe_btn': hideSubscribeButton,
        'hide_related': hideRelatedVideos,
        'auto_expand_desc': autoExpandDescription,
        'show_exact_views': showExactViewsInWatch,
        // SponsorBlock
        'sb': sponsorBlockEnabled,
        'sb_toast': sbShowSkipToast,
        'sb_toast_sec': sbToastDurationSeconds,
        'sb_skipped_count': sbSkippedCount,
        'sb_seconds_saved': sbSecondsSaved,
        'categories': {
          for (final e in categoryActions.entries) e.key: e.value.name,
        },
        // RYD
        'ryd': rydEnabled,
        'ryd_pct': rydShowPercentage,
        'ryd_ratio_bar': rydShowRatioBar,
        'ryd_compact': rydCompactPill,
        // DeArrow
        'dearrow': deArrowEnabled,
        'dearrow_title': deArrowReplaceTitle,
        'dearrow_thumb': deArrowReplaceThumbnail,
        // Captions
        'auto_captions': autoEnableCaptions,
        'caption_lang': preferredCaptionLang,
        'caption_scale': captionFontScale,
        'caption_bg_opacity': captionBgOpacity,
        'caption_color': captionColorKey,
        'captions_miniplayer': showCaptionsInMiniPlayer,
        // Misc
        'remember_pos': rememberPosition,
      };

  void applySettingsMap(Map<dynamic, dynamic> map) {
    bool b(String k, bool d) => map.containsKey(k) ? map[k] == true : d;
    int i(String k, int d) => (map[k] as num?)?.toInt() ?? d;
    double d(String k, double def) => (map[k] as num?)?.toDouble() ?? def;
    String s(String k, String def) {
      final val = map[k]?.toString() ?? '';
      return val.isNotEmpty ? val : def;
    }

    startPage = startPageChoices.contains(s('start_page', startPage))
        ? s('start_page', startPage)
        : 'home';
    rememberLastTab = b('remember_last_tab', rememberLastTab);
    lastVisitedTabIndex = i('last_tab_idx', lastVisitedTabIndex).clamp(0, 2);
    disableAutoFeedRefresh = b('disable_auto_refresh', disableAutoFeedRefresh);
    confirmExitPlayer = b('confirm_exit_player', confirmExitPlayer);
    openLinksExternal = b('open_links_external', openLinksExternal);
    defaultSearchFilter = s('default_search_filter', defaultSearchFilter);
    feedTitleLines = titleLinesChoices.contains(s('feed_title_lines', feedTitleLines))
        ? s('feed_title_lines', feedTitleLines)
        : '2 lines';
    sanitizeShareLinks = b('sanitize_share_links', sanitizeShareLinks);
    includeTimestampOnShare = b('include_ts_share', includeTimestampOnShare);
    showCopyUrlButton = b('show_copy_url_btn', showCopyUrlButton);

    amoledBlack = b('amoled_black', amoledBlack);
    headerLogoStyle = headerLogoChoices.contains(s('header_logo_style', headerLogoStyle))
        ? s('header_logo_style', headerLogoStyle)
        : 'YouTube RV';
    hideSessionTimerIcon = b('hide_session_timer', hideSessionTimerIcon);
    feedLayout = feedLayoutChoices.contains(s('feed_layout', feedLayout))
        ? s('feed_layout', feedLayout)
        : 'Auto';
    roundedFeedThumbnails = b('rounded_thumbs', roundedFeedThumbnails);
    hideChannelAvatarsOnCards = b('hide_card_avatars', hideChannelAvatarsOnCards);
    compactFeedCards = b('compact_cards', compactFeedCards);

    hideFilterBar = b('hide_filter_bar', hideFilterBar);
    hideSubsChannelStrip = b('hide_subs_strip', hideSubsChannelStrip);
    hideWatchedVideos = b('hide_watched', hideWatchedVideos);
    hideLiveInFeed = b('hide_live', hideLiveInFeed);
    hideUpcomingInFeed = b('hide_upcoming', hideUpcomingInFeed);
    hideMixPlaylists = b('hide_mix', hideMixPlaylists);
    hideMembersOnly = b('hide_members', hideMembersOnly);
    hidePremiumContent = b('hide_premium_paid', hidePremiumContent);
    if (map['keywords'] is List) {
      keywordFilters = (map['keywords'] as List)
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    if (map['blocked_channels'] is List) {
      blockedChannels = (map['blocked_channels'] as List)
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }

    hideShorts = b('hide_shorts', hideShorts);
    hideShortsInSubs = b('hide_shorts_subs', hideShortsInSubs);
    hideShortsInSearch = b('hide_shorts_search', hideShortsInSearch);
    hideShortsOnChannels = b('hide_shorts_channels', hideShortsOnChannels);
    hideShortsInRelated = b('hide_shorts_related', hideShortsInRelated);
    hideShortsShelf = b('hide_shorts_shelf', hideShortsShelf);
    shortsLayout = shortsLayoutChoices.contains(s('shorts_layout', shortsLayout))
        ? s('shorts_layout', shortsLayout)
        : 'Shelf';
    hideShortsBadge = b('hide_shorts_badge', hideShortsBadge);

    wideSearchBar = b('wide_search_bar', wideSearchBar);
    hideSubscriptionsNavTab = b('hide_subs_nav', hideSubscriptionsNavTab);
    hideYouNavTab = b('hide_you_nav', hideYouNavTab);
    hideNavLabels = b('hide_nav_labels', hideNavLabels);
    showDownloadsShortcut = b('show_downloads_shortcut', showDownloadsShortcut);

    final dq = s('default_quality', defaultQuality);
    if (qualityChoices.contains(dq)) defaultQuality = dq;
    final pc = s('preferred_codec', preferredCodec);
    if (codecChoices.contains(pc)) preferredCodec = pc;
    defaultSpeed = d('default_speed', defaultSpeed).clamp(0.25, 3.0);
    customSpeedChips = b('custom_speed_chips', customSpeedChips);
    rememberSpeedPerVideo = b('remember_speed_video', rememberSpeedPerVideo);
    autoRepeatDefault = b('auto_repeat', autoRepeatDefault);
    autoplayNext = b('autoplay', autoplayNext);
    backgroundPlayback = b('bg_play', backgroundPlayback);
    audioOnlyDefault = b('audio_only_default', audioOnlyDefault);

    hidePrevNextButtons = b('hide_prev_next', hidePrevNextButtons);
    hideAutoplayToggle = b('hide_autoplay_btn', hideAutoplayToggle);
    hideCaptionsButton = b('hide_cc_btn', hideCaptionsButton);
    hideQualityButton = b('hide_quality_btn', hideQualityButton);
    hideLoopButton = b('hide_loop_btn', hideLoopButton);
    hideLockButton = b('hide_lock_btn', hideLockButton);
    hideSettingsButton = b('hide_settings_btn', hideSettingsButton);
    hideMinimizeButton = b('hide_minimize_btn', hideMinimizeButton);
    showRemainingTimeDefault = b('show_remaining_default', showRemainingTimeDefault);
    compactFullscreenControls = b('compact_fs_controls', compactFullscreenControls);
    playerOverlayOpacity = d('overlay_opacity', playerOverlayOpacity).clamp(0.2, 0.95);
    hidePlayerButtonBg = b('hide_player_btn_bg', hidePlayerButtonBg);
    final ah = i('auto_hide_sec', autoHideSeconds);
    if (autoHideChoices.contains(ah)) autoHideSeconds = ah;
    ambientMode = b('ambient', ambientMode);
    bypassAmbientRestrictions = b('bypass_ambient', bypassAmbientRestrictions);
    hideEndScreenCards = b('hide_end_cards', hideEndScreenCards);
    hidePlayerWatermark = b('hide_watermark', hidePlayerWatermark);
    hideFullscreenPanelsButton = b('hide_fs_panels_btn', hideFullscreenPanelsButton);

    final sbk = s('seekbar_color', seekbarColorKey);
    if (seekbarColorKeys.contains(sbk)) seekbarColorKey = sbk;
    showThumbnailProgress = b('show_thumb_progress', showThumbnailProgress);
    thumbnailProgressHeight =
        d('thumb_progress_h', thumbnailProgressHeight).clamp(2.0, 5.0);
    hideBufferedBar = b('hide_buffered_bar', hideBufferedBar);
    showChapterMarkers = b('show_chapter_markers', showChapterMarkers);
    showSponsorSegmentsOnSeekbar =
        b('show_sb_seekbar', showSponsorSegmentsOnSeekbar);
    seekbarTapToSeek = b('seekbar_tap', seekbarTapToSeek);
    showCurrentChapterInBar = b('show_chapter_bar', showCurrentChapterInBar);

    enableBrightnessSwipe = b('swipe_brightness', enableBrightnessSwipe);
    enableVolumeSwipe = b('swipe_volume', enableVolumeSwipe);
    enableHorizontalSeekSwipe = b('swipe_seek', enableHorizontalSeekSwipe);
    swipeSensitivity = d('swipe_sensitivity', swipeSensitivity).clamp(0.5, 2.0);
    enablePortraitSwipes = b('portrait_swipes', enablePortraitSwipes);
    ignoreSwipesWhenLocked = b('ignore_swipes_locked', ignoreSwipesWhenLocked);
    enableDoubleTapSeek = b('double_tap_seek', enableDoubleTapSeek);
    final step = i('seek_step', seekStepSeconds);
    if (seekStepChoices.contains(step)) seekStepSeconds = step;
    enableLongPressBoost = b('long_press_boost', enableLongPressBoost);
    final bs = d('boost_speed', longPressBoostSpeed);
    if (boostSpeedChoices.contains(bs)) longPressBoostSpeed = bs;

    hideActionLike = b('hide_act_like', hideActionLike);
    hideActionDislike = b('hide_act_dislike', hideActionDislike);
    hideActionShare = b('hide_act_share', hideActionShare);
    hideActionDownload = b('hide_act_download', hideActionDownload);
    hideActionSave = b('hide_act_save', hideActionSave);
    hideActionAudio = b('hide_act_audio', hideActionAudio);
    hideActionQuality = b('hide_act_quality', hideActionQuality);
    hideActionSponsorBlock = b('hide_act_sb', hideActionSponsorBlock);
    hideActionExternal = b('hide_act_ext', hideActionExternal);
    hideCommentsSection = b('hide_comments', hideCommentsSection);
    hideChaptersStrip = b('hide_chapters_strip', hideChaptersStrip);
    hideSubscribeButton = b('hide_subscribe_btn', hideSubscribeButton);
    hideRelatedVideos = b('hide_related', hideRelatedVideos);
    autoExpandDescription = b('auto_expand_desc', autoExpandDescription);
    showExactViewsInWatch = b('show_exact_views', showExactViewsInWatch);

    sponsorBlockEnabled = b('sb', sponsorBlockEnabled);
    sbShowSkipToast = b('sb_toast', sbShowSkipToast);
    sbToastDurationSeconds = i('sb_toast_sec', sbToastDurationSeconds).clamp(2, 10);
    sbSkippedCount = i('sb_skipped_count', sbSkippedCount).clamp(0, 1000000);
    sbSecondsSaved = d('sb_seconds_saved', sbSecondsSaved).clamp(0, 1e9);
    final rawCats = map['categories'];
    if (rawCats is Map) {
      for (final entry in rawCats.entries) {
        final k = entry.key.toString();
        final v = entry.value.toString();
        for (final a in SponsorBlockAction.values) {
          if (a.name == v) {
            categoryActions[k] = a;
            break;
          }
        }
      }
    }

    rydEnabled = b('ryd', rydEnabled);
    rydShowPercentage = b('ryd_pct', rydShowPercentage);
    rydShowRatioBar = b('ryd_ratio_bar', rydShowRatioBar);
    rydCompactPill = b('ryd_compact', rydCompactPill);

    deArrowEnabled = b('dearrow', deArrowEnabled);
    deArrowReplaceTitle = b('dearrow_title', deArrowReplaceTitle);
    deArrowReplaceThumbnail = b('dearrow_thumb', deArrowReplaceThumbnail);

    autoEnableCaptions = b('auto_captions', autoEnableCaptions);
    preferredCaptionLang = s('caption_lang', preferredCaptionLang);
    captionFontScale = d('caption_scale', captionFontScale).clamp(0.8, 1.6);
    captionBgOpacity = d('caption_bg_opacity', captionBgOpacity).clamp(0.0, 0.95);
    final ck = s('caption_color', captionColorKey);
    if (captionColorKeys.contains(ck)) captionColorKey = ck;
    showCaptionsInMiniPlayer = b('captions_miniplayer', showCaptionsInMiniPlayer);

    rememberPosition = b('remember_pos', rememberPosition);
  }

  String exportSettingsJson() =>
      const JsonEncoder.withIndent('  ').convert(toSettingsMap());

  bool importSettingsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return false;
      applySettingsMap(decoded);
      unawaited(_saveSettings());
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> resetAllToDefaults() async {
    startPage = 'home';
    rememberLastTab = false;
    lastVisitedTabIndex = 0;
    disableAutoFeedRefresh = false;
    confirmExitPlayer = false;
    openLinksExternal = true;
    defaultSearchFilter = 'all';
    feedTitleLines = '2 lines';
    sanitizeShareLinks = true;
    includeTimestampOnShare = true;
    showCopyUrlButton = true;
    amoledBlack = false;
    headerLogoStyle = 'YouTube RV';
    hideSessionTimerIcon = false;
    feedLayout = 'Auto';
    roundedFeedThumbnails = false;
    hideChannelAvatarsOnCards = false;
    compactFeedCards = false;
    hideFilterBar = false;
    hideSubsChannelStrip = false;
    hideWatchedVideos = false;
    hideLiveInFeed = false;
    hideUpcomingInFeed = false;
    hideMixPlaylists = false;
    hideMembersOnly = true;
    hidePremiumContent = true;
    keywordFilters = [];
    blockedChannels = [];
    hideShorts = false;
    hideShortsInSubs = false;
    hideShortsInSearch = false;
    hideShortsOnChannels = false;
    hideShortsInRelated = false;
    hideShortsShelf = false;
    shortsLayout = 'Shelf';
    hideShortsBadge = false;
    wideSearchBar = false;
    hideSubscriptionsNavTab = false;
    hideYouNavTab = false;
    hideNavLabels = false;
    showDownloadsShortcut = false;
    defaultQuality = 'Auto';
    preferredCodec = 'Auto';
    defaultSpeed = 1.0;
    customSpeedChips = true;
    rememberSpeedPerVideo = false;
    autoRepeatDefault = false;
    autoplayNext = true;
    backgroundPlayback = true;
    audioOnlyDefault = false;
    hidePrevNextButtons = false;
    hideAutoplayToggle = false;
    hideCaptionsButton = false;
    hideQualityButton = false;
    hideLoopButton = false;
    hideLockButton = false;
    hideSettingsButton = false;
    hideMinimizeButton = false;
    showRemainingTimeDefault = false;
    compactFullscreenControls = false;
    playerOverlayOpacity = 0.80;
    hidePlayerButtonBg = false;
    autoHideSeconds = 3;
    ambientMode = true;
    bypassAmbientRestrictions = true;
    hideEndScreenCards = false;
    hidePlayerWatermark = true;
    hideFullscreenPanelsButton = false;
    seekbarColorKey = 'red';
    showThumbnailProgress = true;
    thumbnailProgressHeight = 3.5;
    hideBufferedBar = false;
    showChapterMarkers = true;
    showSponsorSegmentsOnSeekbar = true;
    seekbarTapToSeek = true;
    showCurrentChapterInBar = true;
    enableBrightnessSwipe = true;
    enableVolumeSwipe = true;
    enableHorizontalSeekSwipe = true;
    swipeSensitivity = 1.0;
    enablePortraitSwipes = false;
    ignoreSwipesWhenLocked = true;
    enableDoubleTapSeek = true;
    seekStepSeconds = 10;
    enableLongPressBoost = true;
    longPressBoostSpeed = 2.0;
    hideActionLike = false;
    hideActionDislike = false;
    hideActionShare = false;
    hideActionDownload = false;
    hideActionSave = false;
    hideActionAudio = false;
    hideActionQuality = false;
    hideActionSponsorBlock = false;
    hideActionExternal = false;
    hideCommentsSection = false;
    hideChaptersStrip = false;
    hideSubscribeButton = false;
    hideRelatedVideos = false;
    autoExpandDescription = false;
    showExactViewsInWatch = false;
    sponsorBlockEnabled = true;
    sbShowSkipToast = true;
    sbToastDurationSeconds = 5;
    for (final c in categories) {
      categoryActions[c.key] = c.defaultAction;
    }
    rydEnabled = true;
    rydShowPercentage = false;
    rydShowRatioBar = true;
    rydCompactPill = false;
    deArrowEnabled = false;
    deArrowReplaceTitle = true;
    deArrowReplaceThumbnail = true;
    autoEnableCaptions = false;
    preferredCaptionLang = 'auto';
    captionFontScale = 1.0;
    captionBgOpacity = 0.78;
    captionColorKey = 'white';
    showCaptionsInMiniPlayer = false;
    rememberPosition = true;
    await _saveSettings();
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey) ?? prefs.getString(_legacyPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw);
        if (map is Map) {
          applySettingsMap(map);
        }
      }

      final rawProg = prefs.getString(_progressKey);
      if (rawProg != null && rawProg.isNotEmpty) {
        final map = jsonDecode(rawProg);
        if (map is Map) {
          for (final e in map.entries) {
            if (e.value is Map) {
              watchProgress[e.key.toString()] = WatchProgressEntry.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
            }
          }
        }
      }

      searchHistory =
          List<String>.from(prefs.getStringList(_searchHistoryKey) ?? const []);

      final rawHist = prefs.getString(_localHistoryKey);
      if (rawHist != null && rawHist.isNotEmpty) {
        final list = jsonDecode(rawHist);
        if (list is List) {
          localHistory = list
              .whereType<Map>()
              .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
              .toList();
        }
      }

      final rawWl = prefs.getString(_localWatchLaterKey);
      if (rawWl != null && rawWl.isNotEmpty) {
        final list = jsonDecode(rawWl);
        if (list is List) {
          localWatchLater = list
              .whereType<Map>()
              .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
              .toList();
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  void update(VoidCallback mutation) {
    mutation();
    unawaited(_saveSettings());
  }

  void recordSponsorSkip(double secondsSaved) {
    if (secondsSaved <= 0) return;
    sbSkippedCount++;
    sbSecondsSaved += secondsSaved;
    unawaited(_saveSettings());
  }

  void recordVideoSpeed(String videoId, double speed) {
    if (!rememberSpeedPerVideo || videoId.isEmpty) return;
    perVideoSpeeds[videoId] = speed;
    if (perVideoSpeeds.length > 100) {
      perVideoSpeeds.remove(perVideoSpeeds.keys.first);
    }
  }

  double speedForVideo(String videoId) {
    if (rememberSpeedPerVideo && perVideoSpeeds.containsKey(videoId)) {
      return perVideoSpeeds[videoId]!;
    }
    return defaultSpeed;
  }

  void addKeywordFilter(String kw) {
    final clean = kw.trim();
    if (clean.isEmpty) return;
    if (!keywordFilters.any((e) => e.toLowerCase() == clean.toLowerCase())) {
      keywordFilters.add(clean);
      unawaited(_saveSettings());
    }
  }

  void removeKeywordFilter(String kw) {
    keywordFilters.remove(kw);
    unawaited(_saveSettings());
  }

  void blockChannel(String nameOrId) {
    final clean = nameOrId.trim();
    if (clean.isEmpty) return;
    if (!blockedChannels.any((e) => e.toLowerCase() == clean.toLowerCase())) {
      blockedChannels.add(clean);
      unawaited(_saveSettings());
    }
  }

  void unblockChannel(String nameOrId) {
    blockedChannels.remove(nameOrId);
    unawaited(_saveSettings());
  }

  Future<void> clearBlockedChannels() async {
    blockedChannels = [];
    await _saveSettings();
  }

  // Convenience setters preserved for backward compatibility
  void setSponsorBlockEnabled(bool v) => update(() => sponsorBlockEnabled = v);
  void setCategoryAction(String category, SponsorBlockAction action) =>
      update(() => categoryActions[category] = action);
  void setRydEnabled(bool v) => update(() => rydEnabled = v);
  void setHideShorts(bool v) => update(() => hideShorts = v);
  void setAutoplayNext(bool v) => update(() => autoplayNext = v);
  void setBackgroundPlayback(bool v) => update(() => backgroundPlayback = v);
  void setAmbientMode(bool v) => update(() => ambientMode = v);
  void setRememberPosition(bool v) => update(() => rememberPosition = v);
  void setDefaultQuality(String quality) => update(() => defaultQuality = quality);
  void setSeekStepSeconds(int seconds) => update(() => seekStepSeconds = seconds);

  Future<void> _saveSettings() async {
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(toSettingsMap()));
    } catch (_) {}
  }

  void recordSearchQuery(String query) {
    final clean = query.trim();
    if (clean.isEmpty) return;
    searchHistory.removeWhere((q) => q.toLowerCase() == clean.toLowerCase());
    searchHistory.insert(0, clean);
    if (searchHistory.length > 25) {
      searchHistory = searchHistory.sublist(0, 25);
    }
    notifyListeners();
    unawaited(_persistSearchHistory());
  }

  void removeSearchQuery(String query) {
    searchHistory.remove(query);
    notifyListeners();
    unawaited(_persistSearchHistory());
  }

  Future<void> clearSearchHistory() async {
    searchHistory = [];
    notifyListeners();
    await _persistSearchHistory();
  }

  Future<void> _persistSearchHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_searchHistoryKey, searchHistory);
    } catch (_) {}
  }

  void recordWatchedVideo(YoutubeVideo video) {
    if (video.id.isEmpty) return;
    localHistory.removeWhere((v) => v.id == video.id);
    localHistory.insert(0, video);
    if (localHistory.length > 60) {
      localHistory = localHistory.sublist(0, 60);
    }
    notifyListeners();
    unawaited(_persistLocalLists());
  }

  bool isInWatchLater(String videoId) =>
      localWatchLater.any((v) => v.id == videoId);

  bool toggleWatchLater(YoutubeVideo video) {
    final existed = isInWatchLater(video.id);
    if (existed) {
      localWatchLater.removeWhere((v) => v.id == video.id);
    } else {
      localWatchLater.insert(0, video);
      if (localWatchLater.length > 100) {
        localWatchLater = localWatchLater.sublist(0, 100);
      }
    }
    notifyListeners();
    unawaited(_persistLocalLists());
    return !existed;
  }

  Future<void> _persistLocalLists() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _localHistoryKey,
        jsonEncode(localHistory.map((v) => v.toJson()).toList()),
      );
      await prefs.setString(
        _localWatchLaterKey,
        jsonEncode(localWatchLater.map((v) => v.toJson()).toList()),
      );
    } catch (_) {}
  }

  void saveWatchProgress(String videoId, Duration position, Duration duration) {
    if (!rememberPosition || videoId.isEmpty || duration.inSeconds < 15) return;
    final posSec = position.inSeconds;
    final durSec = duration.inSeconds;
    if (posSec >= (durSec * 0.95).round()) {
      watchProgress[videoId] = WatchProgressEntry(
        positionSec: durSec,
        durationSec: durSec,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } else if (posSec >= 5) {
      watchProgress[videoId] = WatchProgressEntry(
        positionSec: posSec,
        durationSec: durSec,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    } else {
      return;
    }
    if (watchProgress.length > 150) {
      final entries = watchProgress.entries.toList()
        ..sort((a, b) => b.value.updatedAtMs.compareTo(a.value.updatedAtMs));
      watchProgress
        ..clear()
        ..addEntries(entries.take(120));
    }
    unawaited(_persistWatchProgress());
  }

  Duration? getResumePosition(String videoId) {
    if (!rememberPosition) return null;
    final e = watchProgress[videoId];
    if (e == null || e.durationSec <= 0) return null;
    if (e.positionSec < 8 || e.ratio >= 0.94) return null;
    return Duration(seconds: e.positionSec);
  }

  double getProgressRatio(String videoId) => watchProgress[videoId]?.ratio ?? 0.0;

  Future<void> clearWatchHistory() async {
    localHistory = [];
    watchProgress.clear();
    notifyListeners();
    await _persistLocalLists();
    await _persistWatchProgress();
  }

  Future<void> _persistWatchProgress() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _progressKey,
        jsonEncode({
          for (final e in watchProgress.entries) e.key: e.value.toJson(),
        }),
      );
    } catch (_) {}
  }
}

/// Opens the full searchable YouTube ReVanced Settings screen.
class RevancedSettingsSheet {
  static Future<void> show(BuildContext context) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const RevancedSettingsPage()),
    );
  }
}
