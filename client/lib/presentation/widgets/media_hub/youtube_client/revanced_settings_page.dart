import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import 'youtube_revanced_settings.dart';

/// Full-screen searchable YouTube ReVanced / RVX Settings Hub containing every
/// customization category wired directly into LifeOS YouTube.
class RevancedSettingsPage extends StatefulWidget {
  const RevancedSettingsPage({super.key});

  @override
  State<RevancedSettingsPage> createState() => _RevancedSettingsPageState();
}

class _RevancedSettingsPageState extends State<RevancedSettingsPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _keywordCtrl = TextEditingController();
  final TextEditingController _channelCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    _keywordCtrl.dispose();
    _channelCtrl.dispose();
    super.dispose();
  }

  bool _matches(String title, String subtitle) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return title.toLowerCase().contains(q) || subtitle.toLowerCase().contains(q);
  }

  String _fmtSaved(double sec) {
    if (sec >= 3600) {
      return '${(sec / 3600).toStringAsFixed(1)}h';
    }
    if (sec >= 60) {
      return '${(sec / 60).toStringAsFixed(1)}m';
    }
    return '${sec.round()}s';
  }

  Future<void> _exportJson(BuildContext context) async {
    final json = YoutubeRevancedSettings.instance.exportSettingsJson();
    await Clipboard.setData(ClipboardData(text: json));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ReVanced settings JSON copied to clipboard')),
      );
    }
  }

  Future<void> _importJsonDialog(BuildContext context, AppSkin skin) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: skin.bg1,
        title: Text('Import Settings JSON', style: TextStyle(color: skin.fg)),
        content: TextField(
          controller: ctrl,
          maxLines: 8,
          style: TextStyle(color: skin.fg, fontSize: 12),
          decoration: InputDecoration(
            hintText: 'Paste exported ReVanced JSON here...',
            hintStyle: TextStyle(color: skin.textMuted),
            filled: true,
            fillColor: skin.bg0,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: skin.textMuted)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: skin.accent),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Import', style: TextStyle(color: LifeTokens.contrastOn(skin.accent))),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      final success = YoutubeRevancedSettings.instance.importSettingsJson(ctrl.text);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            success ? 'Settings imported successfully' : 'Invalid settings JSON',
          ),
        ),
      );
    }
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final s = YoutubeRevancedSettings.instance;

    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final bg = s.amoledBlack ? Colors.black : skin.bg0;
        final cardBg = s.amoledBlack ? const Color(0xFF0E0E0E) : skin.bg1;

        final sections = <Widget>[
          // Search results flat header when searching
          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.tune_rounded,
            color: skin.accent,
            title: 'General',
            subtitle: 'Start page, refresh, links, sharing & titles',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _dropdownRow(
                skin: skin,
                title: 'Start Page',
                subtitle: 'Default tab when opening YouTube',
                value: s.startPage,
                options: YoutubeRevancedSettings.startPageChoices,
                labelOf: (v) => v[0].toUpperCase() + v.substring(1),
                onChanged: (v) => s.update(() => s.startPage = v),
              ),
              _toggle(skin, 'Remember Last Tab', 'Restore the last visited tab on reopen',
                  s.rememberLastTab, (v) => s.update(() => s.rememberLastTab = v)),
              _toggle(skin, 'Disable Auto Feed Refresh', 'Keep current feed items without auto-reloading',
                  s.disableAutoFeedRefresh, (v) => s.update(() => s.disableAutoFeedRefresh = v)),
              _toggle(skin, 'Confirm Before Exiting Player', 'Ask once before closing an active video',
                  s.confirmExitPlayer, (v) => s.update(() => s.confirmExitPlayer = v)),
              _toggle(skin, 'Open Links in External Browser', 'Launch YouTube links outside the embedded view',
                  s.openLinksExternal, (v) => s.update(() => s.openLinksExternal = v)),
              _chipsRow(skin, 'Default Search Filter',
                  const ['all', 'videos', 'live', 'today', 'week'],
                  s.defaultSearchFilter, (v) => s.update(() => s.defaultSearchFilter = v)),
              _chipsRow(skin, 'Feed Card Title Lines',
                  YoutubeRevancedSettings.titleLinesChoices,
                  s.feedTitleLines, (v) => s.update(() => s.feedTitleLines = v)),
              _toggle(skin, 'Sanitize Sharing Links', 'Strip tracking parameters and output clean youtu.be URLs',
                  s.sanitizeShareLinks, (v) => s.update(() => s.sanitizeShareLinks = v)),
              _toggle(skin, 'Include Timestamp on Share', 'Append ?t=<sec> when sharing mid-video',
                  s.includeTimestampOnShare, (v) => s.update(() => s.includeTimestampOnShare = v)),
              _toggle(skin, 'Show Copy URL Button', 'Expose quick clean-link copy button on Watch page',
                  s.showCopyUrlButton, (v) => s.update(() => s.showCopyUrlButton = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.palette_rounded,
            color: skin.purple,
            title: 'Appearance & Theme',
            subtitle: 'AMOLED black, header logo, grid density & cards',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'AMOLED True Black Theme', 'Use pure #000000 backgrounds across YouTube tab',
                  s.amoledBlack, (v) => s.update(() => s.amoledBlack = v)),
              _chipsRow(skin, 'Header Logo Style',
                  YoutubeRevancedSettings.headerLogoChoices,
                  s.headerLogoStyle, (v) => s.update(() => s.headerLogoStyle = v)),
              _toggle(skin, 'Hide LifeOS Session Timer Icon', 'Remove the focus-points timer icon from the header',
                  s.hideSessionTimerIcon, (v) => s.update(() => s.hideSessionTimerIcon = v)),
              _chipsRow(skin, 'Feed Layout Density',
                  YoutubeRevancedSettings.feedLayoutChoices,
                  s.feedLayout, (v) => s.update(() => s.feedLayout = v)),
              _toggle(skin, 'Rounded Thumbnails on Mobile', 'Apply rounded corners to full-width feed thumbnails',
                  s.roundedFeedThumbnails, (v) => s.update(() => s.roundedFeedThumbnails = v)),
              _toggle(skin, 'Hide Channel Avatars on Cards', 'Show cleaner text-only metadata rows in feeds',
                  s.hideChannelAvatarsOnCards, (v) => s.update(() => s.hideChannelAvatarsOnCards = v)),
              _toggle(skin, 'Compact Horizontal Feed Cards', 'Use compact side-by-side thumbnail cards on mobile',
                  s.compactFeedCards, (v) => s.update(() => s.compactFeedCards = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.filter_alt_rounded,
            color: skin.orange,
            title: 'Feed & Content Filters',
            subtitle: 'Hide clutter, watched, live, mixes, members & keywords',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Hide Topic Filter Bar', 'Remove the Home chip strip above the feed',
                  s.hideFilterBar, (v) => s.update(() => s.hideFilterBar = v)),
              _toggle(skin, 'Hide Subscriptions Channel Strip', 'Hide the horizontal avatar row in Subscriptions',
                  s.hideSubsChannelStrip, (v) => s.update(() => s.hideSubsChannelStrip = v)),
              _toggle(skin, 'Hide Watched Videos', 'Filter out videos watched >= 94%',
                  s.hideWatchedVideos, (v) => s.update(() => s.hideWatchedVideos = v)),
              _toggle(skin, 'Hide Live Streams in Feed', 'Exclude ongoing live streams from Home & search',
                  s.hideLiveInFeed, (v) => s.update(() => s.hideLiveInFeed = v)),
              _toggle(skin, 'Hide Upcoming Premieres', 'Exclude scheduled upcoming videos',
                  s.hideUpcomingInFeed, (v) => s.update(() => s.hideUpcomingInFeed = v)),
              _toggle(skin, 'Hide Mix Playlists', 'Hide auto-generated Mix/Radio cards in feeds',
                  s.hideMixPlaylists, (v) => s.update(() => s.hideMixPlaylists = v)),
              _toggle(skin, 'Hide Members-Only Videos', 'Exclude channel-membership locked videos',
                  s.hideMembersOnly, (v) => s.update(() => s.hideMembersOnly = v)),
              _toggle(skin, 'Hide Premium & Paid Content', 'Exclude YouTube Premium, Buy/Rent movies & paid offers',
                  s.hidePremiumContent, (v) => s.update(() => s.hidePremiumContent = v)),
              if (_matches('Keyword Content Filter', 'Block videos by title or channel keywords'))
                _keywordEditor(skin, s),
              if (_matches('Blocked Channels', 'Manage channels hidden from feeds'))
                _blockedChannelsEditor(skin, s),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.bolt_rounded,
            color: skin.red,
            title: 'Shorts',
            subtitle: 'Master Shorts kill switch, per-surface filters & 9:16 viewer',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Disable Shorts Completely', 'Remove Shorts everywhere: Home, Subscriptions, Search, Channels & Related',
                  s.hideShorts, (v) => s.update(() => s.hideShorts = v)),
              _toggle(skin, 'Hide Shorts in Subscriptions', 'Remove Shorts from Subscriptions feed',
                  s.hideShortsInSubs, (v) => s.update(() => s.hideShortsInSubs = v)),
              _toggle(skin, 'Hide Shorts in Search', 'Exclude Shorts from search results',
                  s.hideShortsInSearch, (v) => s.update(() => s.hideShortsInSearch = v)),
              _toggle(skin, 'Hide Shorts on Channels', 'Hide the Shorts tab & cards inside channel pages',
                  s.hideShortsOnChannels, (v) => s.update(() => s.hideShortsOnChannels = v)),
              _toggle(skin, 'Hide Shorts in Related', 'Exclude Shorts from Up Next & related video lists',
                  s.hideShortsInRelated, (v) => s.update(() => s.hideShortsInRelated = v)),
              _toggle(skin, 'Hide Shorts Shelf', 'Collapse the horizontal Shorts carousel on Home',
                  s.hideShortsShelf, (v) => s.update(() => s.hideShortsShelf = v)),
              _chipsRow(skin, 'Shorts Shelf Layout',
                  YoutubeRevancedSettings.shortsLayoutChoices,
                  s.shortsLayout, (v) => s.update(() => s.shortsLayout = v)),
              _toggle(skin, 'Hide Shorts Badge', 'Remove the red SHORTS overlay label on Shorts cards',
                  s.hideShortsBadge, (v) => s.update(() => s.hideShortsBadge = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.dock_rounded,
            color: skin.blue,
            title: 'Navigation & Toolbar',
            subtitle: 'Wide search bar & bottom navigation bar items',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Enable Wide Search Bar', 'Replace the search icon with an inline search field',
                  s.wideSearchBar, (v) => s.update(() => s.wideSearchBar = v)),
              _toggle(skin, 'Hide Subscriptions Tab', 'Remove Subscriptions from the bottom bar',
                  s.hideSubscriptionsNavTab, (v) => s.update(() => s.hideSubscriptionsNavTab = v)),
              _toggle(skin, 'Hide You / Library Tab', 'Remove You tab from the bottom bar',
                  s.hideYouNavTab, (v) => s.update(() => s.hideYouNavTab = v)),
              _toggle(skin, 'Hide Navigation Labels', 'Show compact icon-only bottom navigation bar',
                  s.hideNavLabels, (v) => s.update(() => s.hideNavLabels = v)),
              _toggle(skin, 'Show Downloads Shortcut', 'Show server vault downloads button in the header',
                  s.showDownloadsShortcut, (v) => s.update(() => s.showDownloadsShortcut = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.high_quality_rounded,
            color: skin.aqua,
            title: 'Video & Quality',
            subtitle: 'Default quality, codec, playback speed & background',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _chipsRow(skin, 'Default Video Quality',
                  YoutubeRevancedSettings.qualityChoices,
                  s.defaultQuality, (v) => s.update(() => s.defaultQuality = v)),
              _chipsRow(skin, 'Preferred Codec Mode',
                  YoutubeRevancedSettings.codecChoices,
                  s.preferredCodec, (v) => s.update(() => s.preferredCodec = v)),
              _chipsRow(skin, 'Default Playback Speed',
                  YoutubeRevancedSettings.defaultSpeedChoices.map((e) => '${e}x').toList(),
                  '${s.defaultSpeed}x',
                  (v) => s.update(() => s.defaultSpeed = double.tryParse(v.replaceAll('x', '')) ?? 1.0)),
              _toggle(skin, 'Custom Extended Speed Steps', 'Include 1.1x, 1.2x, 2.5x and 3.0x in speed picker',
                  s.customSpeedChips, (v) => s.update(() => s.customSpeedChips = v)),
              _toggle(skin, 'Remember Speed Per Video', 'Keep selected speed for each video during session',
                  s.rememberSpeedPerVideo, (v) => s.update(() => s.rememberSpeedPerVideo = v)),
              _toggle(skin, 'Auto-Repeat Videos by Default', 'Loop every video continuously unless turned off',
                  s.autoRepeatDefault, (v) => s.update(() => s.autoRepeatDefault = v)),
              _toggle(skin, 'Autoplay Next Video', 'Play Up Next / Related video automatically on end',
                  s.autoplayNext, (v) => s.update(() => s.autoplayNext = v)),
              _toggle(skin, 'Background & Minimized Playback', 'Keep playing in mini-player or screen-off',
                  s.backgroundPlayback, (v) => s.update(() => s.backgroundPlayback = v)),
              _toggle(skin, 'Start in Audio-Only Mode', 'Open videos as audio stream by default to save data',
                  s.audioOnlyDefault, (v) => s.update(() => s.audioOnlyDefault = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.smart_display_rounded,
            color: skin.green,
            title: 'Player Controls & Overlay',
            subtitle: 'Toggle buttons, scrim opacity, ambient mode & auto-hide',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Hide Previous / Next Buttons', 'Hide skip arrows in player center',
                  s.hidePrevNextButtons, (v) => s.update(() => s.hidePrevNextButtons = v)),
              _toggle(skin, 'Hide Autoplay Switch', 'Remove autoplay toggle pill from player top bar',
                  s.hideAutoplayToggle, (v) => s.update(() => s.hideAutoplayToggle = v)),
              _toggle(skin, 'Hide Captions (CC) Button', 'Remove CC toggle from player top bar',
                  s.hideCaptionsButton, (v) => s.update(() => s.hideCaptionsButton = v)),
              _toggle(skin, 'Hide Quality Badge', 'Remove quality selector pill from top bar',
                  s.hideQualityButton, (v) => s.update(() => s.hideQualityButton = v)),
              _toggle(skin, 'Hide Loop Button', 'Remove repeat/loop button from player top bar',
                  s.hideLoopButton, (v) => s.update(() => s.hideLoopButton = v)),
              _toggle(skin, 'Hide Lock Screen Button', 'Remove touch-lock icon from player top bar',
                  s.hideLockButton, (v) => s.update(() => s.hideLockButton = v)),
              _toggle(skin, 'Hide Player Settings Gear', 'Remove settings icon inside player overlay',
                  s.hideSettingsButton, (v) => s.update(() => s.hideSettingsButton = v)),
              _toggle(skin, 'Hide Collapse / Minimize Chevron', 'Show Back arrow instead of minimize chevron',
                  s.hideMinimizeButton, (v) => s.update(() => s.hideMinimizeButton = v)),
              _toggle(skin, 'Show Remaining Time by Default', 'Display countdown time instead of elapsed time',
                  s.showRemainingTimeDefault, (v) => s.update(() => s.showRemainingTimeDefault = v)),
              _toggle(skin, 'Compact Fullscreen Controls', 'Shrink overlay button sizes in fullscreen',
                  s.compactFullscreenControls, (v) => s.update(() => s.compactFullscreenControls = v)),
              _toggle(skin, 'Hide Button Circle Backgrounds', 'Remove dark circular backdrops behind transport icons',
                  s.hidePlayerButtonBg, (v) => s.update(() => s.hidePlayerButtonBg = v)),
              _sliderRow(skin, 'Overlay Background Opacity',
                  '${(s.playerOverlayOpacity * 100).round()}%',
                  s.playerOverlayOpacity, 0.2, 0.95,
                  (v) => s.update(() => s.playerOverlayOpacity = v)),
              _chipsRow(skin, 'Auto-Hide Controls Delay',
                  YoutubeRevancedSettings.autoHideChoices
                      .map((e) => e == 0 ? 'Never' : '${e}s').toList(),
                  s.autoHideSeconds == 0 ? 'Never' : '${s.autoHideSeconds}s',
                  (v) => s.update(() => s.autoHideSeconds = v == 'Never' ? 0 : (int.tryParse(v.replaceAll('s', '')) ?? 3))),
              _toggle(skin, 'Ambient Mode Glow', 'Render subtle glow behind the video player',
                  s.ambientMode, (v) => s.update(() => s.ambientMode = v)),
              _toggle(skin, 'Hide End-Screen Overlay Cards', 'Suppress related suggestion prompts at video end',
                  s.hideEndScreenCards, (v) => s.update(() => s.hideEndScreenCards = v)),
              _toggle(skin, 'Hide Channel Watermark', 'Keep video frame clear of channel branding logos',
                  s.hidePlayerWatermark, (v) => s.update(() => s.hidePlayerWatermark = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.linear_scale_rounded,
            color: skin.red,
            title: 'Seekbar & Progress Bar',
            subtitle: 'Custom colors, tap-to-seek, chapter ticks & heights',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              if (_matches('Custom Seekbar Color', 'Change seekbar and thumbnail progress color'))
                _seekbarColorPicker(skin, s),
              _toggle(skin, 'Show Progress Bar on Thumbnails', 'Display watched bar along card bottoms',
                  s.showThumbnailProgress, (v) => s.update(() => s.showThumbnailProgress = v)),
              _sliderRow(skin, 'Thumbnail Progress Height',
                  '${s.thumbnailProgressHeight.toStringAsFixed(1)}px',
                  s.thumbnailProgressHeight, 2.0, 5.0,
                  (v) => s.update(() => s.thumbnailProgressHeight = v)),
              _toggle(skin, 'Hide Buffered Progress Track', 'Show only active seekbar progress line',
                  s.hideBufferedBar, (v) => s.update(() => s.hideBufferedBar = v)),
              _toggle(skin, 'Show Chapter Divider Markers', 'Render notch ticks between chapters on seekbar',
                  s.showChapterMarkers, (v) => s.update(() => s.showChapterMarkers = v)),
              _toggle(skin, 'Show SponsorBlock Spans on Seekbar', 'Render colored segment bars on the timeline',
                  s.showSponsorSegmentsOnSeekbar, (v) => s.update(() => s.showSponsorSegmentsOnSeekbar = v)),
              _toggle(skin, 'Enable Seekbar Tap-to-Seek', 'Jump directly when tapping any point on the bar',
                  s.seekbarTapToSeek, (v) => s.update(() => s.seekbarTapToSeek = v)),
              _toggle(skin, 'Show Current Chapter Title', 'Display active chapter name beside timestamps',
                  s.showCurrentChapterInBar, (v) => s.update(() => s.showCurrentChapterInBar = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.swipe_rounded,
            color: skin.yellow,
            title: 'Swipe & Gesture Controls',
            subtitle: 'Brightness, volume, seek step, sensitivity & 2x hold',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Brightness Swipe (Left Side)', 'Vertical drag on left half dims/brightens player',
                  s.enableBrightnessSwipe, (v) => s.update(() => s.enableBrightnessSwipe = v)),
              _toggle(skin, 'Volume Swipe (Right Side)', 'Vertical drag on right half adjusts audio volume',
                  s.enableVolumeSwipe, (v) => s.update(() => s.enableVolumeSwipe = v)),
              _toggle(skin, 'Horizontal Swipe to Seek', 'Drag sideways across video to scrub position',
                  s.enableHorizontalSeekSwipe, (v) => s.update(() => s.enableHorizontalSeekSwipe = v)),
              _sliderRow(skin, 'Swipe Sensitivity',
                  '${s.swipeSensitivity.toStringAsFixed(1)}x',
                  s.swipeSensitivity, 0.5, 2.0,
                  (v) => s.update(() => s.swipeSensitivity = v)),
              _toggle(skin, 'Enable Vertical Swipes in Portrait', 'Allow brightness/volume gestures outside fullscreen',
                  s.enablePortraitSwipes, (v) => s.update(() => s.enablePortraitSwipes = v)),
              _toggle(skin, 'Ignore Swipes When Locked', 'Prevent accidental drags while screen lock is active',
                  s.ignoreSwipesWhenLocked, (v) => s.update(() => s.ignoreSwipesWhenLocked = v)),
              _toggle(skin, 'Enable Double-Tap Seek', 'Double-tap left/right edges to jump backward/forward',
                  s.enableDoubleTapSeek, (v) => s.update(() => s.enableDoubleTapSeek = v)),
              _chipsRow(skin, 'Double-Tap Seek Step',
                  YoutubeRevancedSettings.seekStepChoices.map((e) => '${e}s').toList(),
                  '${s.seekStepSeconds}s',
                  (v) => s.update(() => s.seekStepSeconds = int.tryParse(v.replaceAll('s', '')) ?? 10)),
              _toggle(skin, 'Long-Press Speed Boost', 'Hold anywhere on the video for temporary fast-forward',
                  s.enableLongPressBoost, (v) => s.update(() => s.enableLongPressBoost = v)),
              _chipsRow(skin, 'Long-Press Boost Speed',
                  YoutubeRevancedSettings.boostSpeedChoices.map((e) => '${e}x').toList(),
                  '${s.longPressBoostSpeed}x',
                  (v) => s.update(() => s.longPressBoostSpeed = double.tryParse(v.replaceAll('x', '')) ?? 2.0)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.view_quilt_rounded,
            color: skin.blue,
            title: 'Watch Page & Action Buttons',
            subtitle: 'Show/hide action pills, comments, chapters & related',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Hide Like Button', 'Remove Like from Watch page pill row',
                  s.hideActionLike, (v) => s.update(() => s.hideActionLike = v)),
              _toggle(skin, 'Hide Dislike Button', 'Remove Dislike from Watch page pill row',
                  s.hideActionDislike, (v) => s.update(() => s.hideActionDislike = v)),
              _toggle(skin, 'Hide Share Button', 'Remove Share pill',
                  s.hideActionShare, (v) => s.update(() => s.hideActionShare = v)),
              _toggle(skin, 'Hide Download Button', 'Remove Server Vault Download pill',
                  s.hideActionDownload, (v) => s.update(() => s.hideActionDownload = v)),
              _toggle(skin, 'Hide Save / Watch Later Button', 'Remove Save pill',
                  s.hideActionSave, (v) => s.update(() => s.hideActionSave = v)),
              _toggle(skin, 'Hide Audio-Only Toggle Pill', 'Remove Audio background switch pill',
                  s.hideActionAudio, (v) => s.update(() => s.hideActionAudio = v)),
              _toggle(skin, 'Hide Quality Pill', 'Remove quality switcher pill under video',
                  s.hideActionQuality, (v) => s.update(() => s.hideActionQuality = v)),
              _toggle(skin, 'Hide SponsorBlock Pill', 'Remove SB segment counter pill under video',
                  s.hideActionSponsorBlock, (v) => s.update(() => s.hideActionSponsorBlock = v)),
              _toggle(skin, 'Hide Open on YouTube Pill', 'Remove external browser button pill',
                  s.hideActionExternal, (v) => s.update(() => s.hideActionExternal = v)),
              _toggle(skin, 'Hide Comments Section', 'Remove comments card beneath video details',
                  s.hideCommentsSection, (v) => s.update(() => s.hideCommentsSection = v)),
              _toggle(skin, 'Hide Chapters Strip', 'Hide horizontal chapter chips under action pills',
                  s.hideChaptersStrip, (v) => s.update(() => s.hideChaptersStrip = v)),
              _toggle(skin, 'Hide Subscribe Button', 'Hide Subscribe button on channel row',
                  s.hideSubscribeButton, (v) => s.update(() => s.hideSubscribeButton = v)),
              _toggle(skin, 'Hide Related / Up Next Feed', 'Distraction-free Watch page with no recommendations',
                  s.hideRelatedVideos, (v) => s.update(() => s.hideRelatedVideos = v)),
              _toggle(skin, 'Auto-Expand Description', 'Open full video description immediately',
                  s.autoExpandDescription, (v) => s.update(() => s.autoExpandDescription = v)),
              _toggle(skin, 'Show Exact View Count', 'Use full comma-separated view counts on Watch page',
                  s.showExactViewsInWatch, (v) => s.update(() => s.showExactViewsInWatch = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.shield_rounded,
            color: const Color(0xFF00D400),
            title: 'SponsorBlock',
            subtitle:
                '${s.sbSkippedCount} segments skipped · ${_fmtSaved(s.sbSecondsSaved)} saved',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Enable SponsorBlock', 'Skip sponsored segments, intros, outros & reminders',
                  s.sponsorBlockEnabled, (v) => s.update(() => s.sponsorBlockEnabled = v)),
              _toggle(skin, 'Show Skip Notification Toast', 'Display toast with 1-tap Undo after auto-skipping',
                  s.sbShowSkipToast, (v) => s.update(() => s.sbShowSkipToast = v)),
              _chipsRow(skin, 'Skip Toast Duration',
                  const ['3s', '5s', '8s'],
                  '${s.sbToastDurationSeconds}s',
                  (v) => s.update(() => s.sbToastDurationSeconds = int.tryParse(v.replaceAll('s', '')) ?? 5)),
              for (final cat in YoutubeRevancedSettings.categories)
                if (_matches(cat.label, cat.description))
                  _sbCategoryRow(cat, s, skin),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.thumb_down_alt_rounded,
            color: skin.orange,
            title: 'Return YouTube Dislike',
            subtitle: 'Community dislike counts, percentage & ratio bar',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Enable Return YouTube Dislike', 'Restore community dislike counts on Watch pages',
                  s.rydEnabled, (v) => s.update(() => s.rydEnabled = v)),
              _toggle(skin, 'Show Dislikes as Percentage', 'Show % ratio instead of raw dislike count',
                  s.rydShowPercentage, (v) => s.update(() => s.rydShowPercentage = v)),
              _toggle(skin, 'Show Like / Dislike Ratio Bar', 'Draw green/red sentiment bar under action buttons',
                  s.rydShowRatioBar, (v) => s.update(() => s.rydShowRatioBar = v)),
              _toggle(skin, 'Compact Like / Dislike Pill', 'Tighter horizontal padding on rating pill',
                  s.rydCompactPill, (v) => s.update(() => s.rydCompactPill = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.auto_fix_high_rounded,
            color: skin.aqua,
            title: 'DeArrow & Alternative Thumbnails',
            subtitle: 'Replace clickbait titles & thumbnails via sponsor.ajay.app',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Enable DeArrow', 'Fetch crowd-sourced non-clickbait branding on Watch page',
                  s.deArrowEnabled, (v) => s.update(() => s.deArrowEnabled = v)),
              _toggle(skin, 'Replace Titles with DeArrow', 'Prefer community clean titles when available',
                  s.deArrowReplaceTitle, (v) => s.update(() => s.deArrowReplaceTitle = v)),
              _toggle(skin, 'Replace Thumbnails with DeArrow', 'Use clean video-frame thumbnails when available',
                  s.deArrowReplaceThumbnail, (v) => s.update(() => s.deArrowReplaceThumbnail = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.closed_caption_rounded,
            color: skin.fg,
            title: 'Captions & Subtitles',
            subtitle: 'Auto-captions, language, font scale, opacity & color',
            initiallyExpanded: _query.isNotEmpty,
            items: [
              _toggle(skin, 'Auto-Enable Captions', 'Turn on subtitles automatically when a video starts',
                  s.autoEnableCaptions, (v) => s.update(() => s.autoEnableCaptions = v)),
              _chipsRow(skin, 'Preferred Caption Language',
                  YoutubeRevancedSettings.captionLangChoices,
                  s.preferredCaptionLang,
                  (v) => s.update(() => s.preferredCaptionLang = v)),
              _sliderRow(skin, 'Caption Font Scale',
                  '${(s.captionFontScale * 100).round()}%',
                  s.captionFontScale, 0.8, 1.6,
                  (v) => s.update(() => s.captionFontScale = v)),
              _sliderRow(skin, 'Caption Background Opacity',
                  '${(s.captionBgOpacity * 100).round()}%',
                  s.captionBgOpacity, 0.0, 0.95,
                  (v) => s.update(() => s.captionBgOpacity = v)),
              _chipsRow(skin, 'Caption Text Color',
                  YoutubeRevancedSettings.captionColorKeys,
                  s.captionColorKey,
                  (v) => s.update(() => s.captionColorKey = v)),
              _toggle(skin, 'Show Captions in Mini-Player', 'Display subtitle text while player is docked',
                  s.showCaptionsInMiniPlayer, (v) => s.update(() => s.showCaptionsInMiniPlayer = v)),
            ],
          ),

          _buildCategory(
            skin: skin,
            cardBg: cardBg,
            icon: Icons.storage_rounded,
            color: skin.textMuted,
            title: 'Miscellaneous, Backup & Data',
            subtitle: 'Watch memory, Export/Import JSON, history & reset',
            initiallyExpanded: true,
            items: [
              _toggle(skin, 'Remember Watch Position', 'Save resume offsets and show progress bars on cards',
                  s.rememberPosition, (v) => s.update(() => s.rememberPosition = v)),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: skin.accent,
                        foregroundColor: LifeTokens.contrastOn(skin.accent),
                      ),
                      onPressed: () => _exportJson(context),
                      icon: const Icon(Icons.upload_rounded, size: 17),
                      label: const Text('Export JSON'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: skin.fg,
                        side: BorderSide(color: skin.fg.withValues(alpha: 0.2)),
                      ),
                      onPressed: () => _importJsonDialog(context, skin),
                      icon: const Icon(Icons.download_rounded, size: 17),
                      label: const Text('Import JSON'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: skin.fg,
                        side: BorderSide(color: skin.fg.withValues(alpha: 0.2)),
                      ),
                      onPressed: () async {
                        await s.clearSearchHistory();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Search history cleared')),
                          );
                        }
                      },
                      icon: const Icon(Icons.history_toggle_off_rounded, size: 17),
                      label: const Text('Clear Searches'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: skin.orange,
                        side: BorderSide(color: skin.orange.withValues(alpha: 0.35)),
                      ),
                      onPressed: () async {
                        await s.clearWatchHistory();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Watch history & progress cleared')),
                          );
                        }
                      },
                      icon: const Icon(Icons.delete_sweep_rounded, size: 17),
                      label: const Text('Clear Watch Data'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: skin.red,
                        side: BorderSide(color: skin.red.withValues(alpha: 0.4)),
                      ),
                      onPressed: () async {
                        await s.resetAllToDefaults();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('All ReVanced settings reset to defaults')),
                          );
                        }
                      },
                      icon: const Icon(Icons.restore_rounded, size: 17),
                      label: const Text('Reset All'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ];

        return Scaffold(
          backgroundColor: bg,
          appBar: AppBar(
            backgroundColor: bg,
            elevation: 0,
            iconTheme: IconThemeData(color: skin.fg),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ReVanced Settings',
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  'Full YouTube & RVX Customization · LifeOS',
                  style: TextStyle(color: skin.textMuted, fontSize: 11),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Export settings JSON',
                icon: Icon(Icons.share_outlined, color: skin.fg, size: 20),
                onPressed: () => _exportJson(context),
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                  child: TextField(
                    key: const Key('revanced_settings_search_field'),
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v.trim()),
                    style: TextStyle(color: skin.fg, fontSize: 14),
                    decoration: InputDecoration(
                      hintText: 'Search all ReVanced settings...',
                      hintStyle: TextStyle(color: skin.textMuted, fontSize: 13.5),
                      prefixIcon: Icon(Icons.search_rounded, color: skin.accent, size: 20),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: Icon(Icons.clear_rounded, color: skin.textMuted, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            ),
                      filled: true,
                      fillColor: cardBg,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 28),
                    children: sections,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCategory({
    required AppSkin skin,
    required Color cardBg,
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required List<Widget> items,
    bool initiallyExpanded = false,
  }) {
    final visible = items.where((w) => w is! SizedBox).toList();
    if (visible.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: skin.fg.withValues(alpha: 0.08)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: ValueKey('rv_cat_${title}_${_query.isNotEmpty}'),
            initiallyExpanded: initiallyExpanded,
            tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
          leading: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 19),
          ),
          title: Text(
            title,
            style: TextStyle(
              color: skin.fg,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: skin.textMuted, fontSize: 11.5),
          ),
          children: visible,
          ),
        ),
      ),
    );
  }

  Widget _toggle(
    AppSkin skin,
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    if (!_matches(title, subtitle)) return const SizedBox.shrink();
    return SwitchListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      title: Text(
        title,
        style: TextStyle(color: skin.fg, fontSize: 13, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(color: skin.textMuted, fontSize: 11),
      ),
      activeThumbColor: skin.accent,
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _sliderRow(
    AppSkin skin,
    String title,
    String readout,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    if (!_matches(title, readout)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                readout,
                style: TextStyle(
                  color: skin.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            activeColor: skin.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _chipsRow(
    AppSkin skin,
    String title,
    List<String> options,
    String selected,
    ValueChanged<String> onSelected,
  ) {
    if (!_matches(title, options.join(' '))) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: skin.fg,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final opt in options)
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    opt,
                    style: TextStyle(
                      color: selected == opt
                          ? LifeTokens.contrastOn(skin.accent)
                          : skin.fg,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  selected: selected == opt,
                  selectedColor: skin.accent,
                  backgroundColor: skin.bg0,
                  side: BorderSide(color: skin.fg.withValues(alpha: 0.1)),
                  onSelected: (_) => onSelected(opt),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dropdownRow({
    required AppSkin skin,
    required String title,
    required String subtitle,
    required String value,
    required List<String> options,
    required String Function(String) labelOf,
    required ValueChanged<String> onChanged,
  }) {
    if (!_matches(title, subtitle)) return const SizedBox.shrink();
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      title: Text(title, style: TextStyle(color: skin.fg, fontSize: 13, fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle, style: TextStyle(color: skin.textMuted, fontSize: 11)),
      trailing: DropdownButton<String>(
        value: options.contains(value) ? value : options.first,
        dropdownColor: skin.bg2,
        underline: const SizedBox.shrink(),
        style: TextStyle(color: skin.accent, fontSize: 12.5, fontWeight: FontWeight.w700),
        items: options
            .map((o) => DropdownMenuItem(value: o, child: Text(labelOf(o))))
            .toList(),
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  Widget _seekbarColorPicker(AppSkin skin, YoutubeRevancedSettings s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Custom Seekbar Color',
            style: TextStyle(color: skin.fg, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              for (final k in YoutubeRevancedSettings.seekbarColorKeys)
                GestureDetector(
                  onTap: () => s.update(() => s.seekbarColorKey = k),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: YoutubeRevancedSettings.resolveSeekbarColor(k, skin.red, skin.accent),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: s.seekbarColorKey == k ? Colors.white : Colors.white24,
                        width: s.seekbarColorKey == k ? 2.5 : 1,
                      ),
                    ),
                    child: s.seekbarColorKey == k
                        ? const Icon(Icons.check_rounded, size: 16, color: Colors.black)
                        : null,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sbCategoryRow(
    SponsorBlockCategoryMeta cat,
    YoutubeRevancedSettings settings,
    AppSkin skin,
  ) {
    final current = settings.categoryActions[cat.key] ?? cat.defaultAction;
    String labelFor(SponsorBlockAction a) {
      switch (a) {
        case SponsorBlockAction.autoSkip:
          return 'Auto';
        case SponsorBlockAction.manualSkip:
          return 'Button';
        case SponsorBlockAction.off:
          return 'Off';
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: cat.color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cat.label,
                  style: TextStyle(
                    color: skin.fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  cat.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: skin.textMuted, fontSize: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Container(
            decoration: BoxDecoration(
              color: skin.bg0,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final a in SponsorBlockAction.values)
                  InkWell(
                    borderRadius: BorderRadius.circular(7),
                    onTap: () => settings.setCategoryAction(cat.key, a),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: current == a ? skin.accent : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(
                        labelFor(a),
                        style: TextStyle(
                          color: current == a
                              ? LifeTokens.contrastOn(skin.accent)
                              : skin.textMuted,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _keywordEditor(AppSkin skin, YoutubeRevancedSettings s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Keyword Content Filter',
            style: TextStyle(color: skin.fg, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keywordCtrl,
                  style: TextStyle(color: skin.fg, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Block keyword (e.g. "reaction", "sponsored")',
                    hintStyle: TextStyle(color: skin.textMuted, fontSize: 12),
                    isDense: true,
                    filled: true,
                    fillColor: skin.bg0,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (v) {
                    s.addKeywordFilter(v);
                    _keywordCtrl.clear();
                  },
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                icon: Icon(Icons.add_circle_rounded, color: skin.accent),
                onPressed: () {
                  s.addKeywordFilter(_keywordCtrl.text);
                  _keywordCtrl.clear();
                },
              ),
            ],
          ),
          if (s.keywordFilters.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final kw in s.keywordFilters)
                  InputChip(
                    label: Text(kw, style: TextStyle(color: skin.fg, fontSize: 11.5)),
                    onDeleted: () => s.removeKeywordFilter(kw),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _blockedChannelsEditor(AppSkin skin, YoutubeRevancedSettings s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Blocked Channels (${s.blockedChannels.length})',
                style: TextStyle(color: skin.fg, fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              if (s.blockedChannels.isNotEmpty)
                TextButton(
                  onPressed: () => s.clearBlockedChannels(),
                  child: Text('Clear all', style: TextStyle(color: skin.red, fontSize: 11.5)),
                ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _channelCtrl,
                  style: TextStyle(color: skin.fg, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Channel name or UC... ID',
                    hintStyle: TextStyle(color: skin.textMuted, fontSize: 12),
                    isDense: true,
                    filled: true,
                    fillColor: skin.bg0,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (v) {
                    s.blockChannel(v);
                    _channelCtrl.clear();
                  },
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                icon: Icon(Icons.block_rounded, color: skin.red),
                onPressed: () {
                  s.blockChannel(_channelCtrl.text);
                  _channelCtrl.clear();
                },
              ),
            ],
          ),
          if (s.blockedChannels.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final ch in s.blockedChannels)
                  InputChip(
                    label: Text(ch, style: TextStyle(color: skin.fg, fontSize: 11.5)),
                    onDeleted: () => s.unblockChannel(ch),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
