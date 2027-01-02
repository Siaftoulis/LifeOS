## LifeOS v2.3.5 (Build #130)

### Playback Loading Fixes, Swipe-Down Motion & Vertical Shorts Viewer
* **Eliminated Infinite Stream Loading (`bridge.go`, `youtube_repository.dart`, `youtube_player_controller_adapter.dart`, `youtube_player_screen.dart`)**: Added hard timeouts across the entire playback resolution chain (20s overall / 11s per `yt-dlp` call on the daemon, 14s on `YoutubeRepository.streams()`, 15s fallback resolver timeout, 3s on `registerQualityDashMpd`, and 10s on `MediaKit` and `VideoPlayer` `open()`/`initialize()`). Added a monotonic `_resolveGen` cancellation guard in `YoutubePlayerScreen._resolveAndPlay()`, disposed any prior adapter before retrying, prevented overlapping mid-playback error retries while `_resolving` is active, and added a back/drag-dismiss control on the loading overlay.
* **YouTube-Style Swipe-Down Fullscreen Exit & Drag-to-Minimize (`revanced_video_controls.dart`, `youtube_player_screen.dart`, `youtube_playback_coordinator.dart`)**: Routed center-zone vertical drags (and full-frame drags when brightness/volume swipes are disabled) to exit fullscreen (`delta > 72px` or fling velocity `> 480`) in landscape, or interactively drag-shrink the portrait Watch Page (translate, scale `1.0 -> 0.88`, rounded top corners `0 -> 20px`, fading scrim, spring-back cancel animation) into the persistent live mini-player with zero rebuffering while keeping left/right edge brightness and volume swipes intact.
* **Dedicated Vertical Shorts Viewer (`youtube_shorts_viewer.dart`, `youtube_client_dashboard.dart`, `youtube_channel_page.dart`)**: Added a fullscreen 9:16 vertical swipe `PageView.builder` player with a single active playback adapter (immediately disposing outgoing Shorts), timeout-bounded resolution with `Retry` / `Next` recovery, next-Short prefetching, tap play/pause, double-tap heart Like burst, right-side Like (RYD) / Dislike / Share / Mute / Open Full Player rail, clickable channel attribution, bottom progress bar, and a quick `Disable Shorts Completely` menu action.
* **Master Shorts Kill Switch & Premium/Paid Content Filtering (`google_account.go`, `bridge.go`, `youtube_models.dart`, `youtube_revanced_settings.dart`, `revanced_settings_page.dart`, `youtube_channel_page.dart`, `youtube_player_screen.dart`)**: Turned `hideShorts` (`Disable Shorts Completely`) into a master kill switch hiding Shorts across Home, Subscriptions, Search, Channels (including hiding the channel `Shorts` tab), and Related/Up Next (fixing Up Next to filter with `context: 'related'`), and added `hideShortsOnChannels` and `hideShortsInRelated`. Detected `is_paid` and `is_premium` flags in both `parseYTLockupViewModel` and `parseYTVideoRenderer`, and enabled `hideMembersOnly` and `hidePremiumContent` (`Hide Premium & Paid Content`) by default with metadata text fallbacks.
* **Performance, Tab Keep-Alive & Smooth Transitions (`media_hub_dashboard.dart`, `youtube_playback_coordinator.dart`, `youtube_client_dashboard.dart`, `youtube_player_screen.dart`)**: Wrapped all four Media Hub tabs (`Music`, `Movies`, `Gallery`, `YouTube`) in `_KeepAliveTab` (`AutomaticKeepAliveClientMixin` + `RepaintBoundary`) to eliminate destroy/reload lag when switching tabs. Removed per-tick `notifyListeners()` from `YoutubePlaybackCoordinator._onMinimizedAdapterUpdate()` so the dashboard stops rebuilding on every playback position tick. Added shared 240ms slide-up route transitions (`buildYoutubeSlideUpRoute`), `RepaintBoundary` isolation around player stage, Shorts cards, and mini-player bar, and bounded thumbnail `cacheWidth` decode sizes.

### Tests
* Added `TestParsePaidAndPremiumDetection` in `backend/host-daemon/internal/youtube/revanced_test.go` (`go test -race ./internal/youtube/...`, `go vet`, and Linux cross-compile pass).
* Updated `client/test/youtube_revanced_v231_test.dart` for master `hideShorts` across all surfaces, default-on `hideMembersOnly` / `hidePremiumContent` filtering, and a `YoutubeShortsViewer` smoke/error-recovery widget test.
* Verified `flutter analyze --no-pub --no-fatal-infos` (0 errors) and `flutter test --no-pub` across `youtube_revanced_v231_test.dart`, `youtube_revanced_controls_test.dart`, `youtube_revanced_overhaul_test.dart`, `google_login_webview_test.dart`, and `semver_and_ota_test.dart` (31/31 pass).

---

## LifeOS v2.3.4 (Build #129)

### Alpha Release Visibility & Alphabetical Batch Update Ordering (`a < b < c`)
* **Ascending Single-Letter Batch Patch Ordering (`semver.go`, `semver.dart`)**: Extended both the Go daemon and Flutter client `SemVer` comparators so single lowercase letter post-release batch updates (`-a`, `-b`, `-c`, ..., `-z`) sort alphabetically after their base release (`2.3.2 < 2.3.2-a < 2.3.2-b < 2.3.2-c < 2.3.3`), while keeping multi-character SemVer pre-releases (`-alpha.1`, `-beta.1`, `-rc.1`) strictly below the base release.
* **Include Alpha & Prerelease Builds in OTA Discovery (`updates.go`, `ota_update_service.dart`, `release.yml`)**: Switched both the host daemon (`GetLatestRelease`) and Flutter client fallback (`fetchLatestRelease`) from `/releases/latest` (which hides prereleases) to `/releases?per_page=20`, filtering out drafts and selecting the highest-version published release. Sorted `ListReleases` / `fetchAvailableReleases` newest-first using the updated comparator. Removed `--exclude-pre-releases` from the LDP1 delta patch base lookup in `release.yml` so delta patches chain across batch/alpha releases.
* **Channel Badges in Update Screen (`ota_update_service.dart`, `system_updates_widget.dart`)**: Inferred `alpha`, `beta`, `rc`, and `patch` channels from GitHub prerelease flags and single-letter batch suffixes, and rendered `ALPHA` / `PATCH` / `BETA` / `RC` badges on release chips in `SystemUpdatesWidget`.

### Tests
* Added batch suffix ordering assertions in `backend/host-daemon/internal/version/version_test.go` and `client/test/semver_and_ota_test.dart`, plus `TestPickLatestFromGitHubListIncludesAlphasAndOrdersBatchLetters` in `backend/host-daemon/internal/system/updates_test.go`.
* Verified `go test -race ./internal/version ./internal/system`, `go vet`, Linux cross-compile, `flutter analyze --no-fatal-infos`, and `flutter test` (`semver_and_ota_test.dart` + `ota_update_service_test.dart`, 11/11 pass).

---

## LifeOS v2.3.3 (Build #128)

### SemVer 2.0 Patch Promotion (Replaces v2.3.2-a for OTA)
* **Promoted `v2.3.2-a` Fixes to `v2.3.3`**: Under strict SemVer 2.0.0 precedence (`OtaUpdateService.isNewer` and daemon `SemVer.Compare`), a pre-release tag `2.3.2-a` sorts lower than `2.3.2`, preventing automatic OTA detection on clients already running `v2.3.2`. `v2.3.3` (`Build #128`) supersedes `v2.3.2-a` with the exact same verified fixes so all `v2.3.2` devices receive the update automatically.

### YouTube Playback & Authenticated Stream Resolution Fixes (Included from v2.3.2-a)
* **Authenticated InnerTube `/player` Fallback (`innertube_player.go`)**: Retries `/youtubei/v1/player` with the connected Google Account `Cookie`, `Authorization: SAPISIDHASH`, `X-Origin`, and `X-Goog-AuthUser` headers across `MWEB`, `WEB_SAFARI`, and `VISIONOS` when unauthenticated clients return non-`OK` playability.
* **Replaced Dead `TVHTML5_SIMPLY_EMBEDDED_PLAYER` with Verified `IOS` 20.10.4 HLS (`innertube_player.go`, `direct_youtube_video_resolver.dart`)**: Removed `TVHTML5_SIMPLY_EMBEDDED_PLAYER` (`HTTP 403 Forbidden`) and added `IOS` `20.10.4` (`hlsOnly`, zero-PO fast path) alongside `VISIONOS` `1.02`.
* **Human-Readable Playability Errors & VOD HLS Fix (`innertube_player.go`, `bridge.go`, `router.go`)**: Preserves `playabilityStatus.reason` (and `errorScreen` fallbacks), skips the 18s live HLS fallback on terminal VOD errors, raises `writeJSONError` truncation from `200` to `260` characters, and stops `runYtDlpResolveStream` from marking non-live VOD `.m3u8` streams as `Live`.
* **Unclipped 16:9 Mobile Error Overlay (`youtube_player_screen.dart`)**: Compact layout keeping `Retry` and `Open on YouTube` buttons fully visible inside 16:9 mobile player containers.

---

## LifeOS v2.3.2-a (Build #127)

### YouTube Playback & Authenticated Stream Resolution Fixes
* **Authenticated InnerTube `/player` Fallback (`innertube_player.go`)**: Retries `/youtubei/v1/player` with the connected Google Account `Cookie`, `Authorization: SAPISIDHASH`, `X-Origin`, and `X-Goog-AuthUser` headers across `MWEB`, `WEB_SAFARI`, and `VISIONOS` when unauthenticated clients return non-`OK` playability (unlocking playback for members-only, age-restricted, private, and login-gated videos when the signed-in account has access).
* **Replaced Dead `TVHTML5_SIMPLY_EMBEDDED_PLAYER` with Verified `IOS` 20.10.4 HLS (`innertube_player.go`, `direct_youtube_video_resolver.dart`)**: Removed `TVHTML5_SIMPLY_EMBEDDED_PLAYER` (now returning `HTTP 403 Forbidden` from YouTube) and added `IOS` `20.10.4` (`hlsOnly`, zero-PO fast path) alongside `VISIONOS` `1.02` on both the Go daemon and Flutter client. Removed the unused `isEmbed` parameter from `_VideoClientSpec`.
* **Human-Readable Playability Errors & VOD HLS Fix (`innertube_player.go`, `bridge.go`, `router.go`)**: Extracted `playabilityStatus.reason` (plus `errorScreen` offer/message fallbacks) into a typed `innerTubePlayabilityError`, surfaced clean reasons (such as channel membership tier requirements) instead of truncated `bridge /streams?... 500 Internal Server Error` dumps, skipped the 18-second live HLS fallback on terminal VOD errors, raised `writeJSONError` truncation from `200` to `260` characters, and stopped `runYtDlpResolveStream` from falsely marking non-live VOD `.m3u8` streams as `Live`.
* **Unclipped 16:9 Mobile Error Overlay (`youtube_player_screen.dart`)**: Tightened padding, icon size, font sizes, and button density in the playback error card so the `Retry` and `Open on YouTube` buttons remain fully visible inside 16:9 mobile player containers.

### Tests
* Added `TestParsePlayabilityReasonMembersOnly` and `TestInnerTubeClientsDropDeadEmbedAndIncludeIOS` in `backend/host-daemon/internal/youtube/innertube_player_test.go` (`go test -race ./internal/youtube/...` 17/17 pass, `go vet`, and Linux cross-compile pass).
* Verified `flutter analyze --no-fatal-infos` and `flutter test` across `youtube_revanced_overhaul_test.dart`, `youtube_revanced_controls_test.dart`, `youtube_revanced_v231_test.dart`, and `google_login_webview_test.dart` (23/23 pass).

---

## LifeOS v2.3.2 (Build #126)

### One-Tap In-App Google Sign-In WebView (Android & Windows)
* **Embedded Google Login via `webview_flutter` (Android) & Edge WebView2 (Windows) (`google_login_webview.dart`, `google_login_webview_io.dart`, `google_login_webview_web.dart`)**: Added a native fullscreen Google Sign-In flow that automatically captures `HttpOnly` authentication cookies (`SAPISID`/`__Secure-3PAPISID` plus `SID`/`__Secure-3PSID`/`__Secure-1PSID`/`LOGIN_INFO`) and the active `authuser` index after returning to YouTube or YouTube Music, then uploads them encrypted (`AES-256-GCM`) to the LifeOS daemon and triggers library sync for both YouTube and YouTube Music.
* **Android System WebView User-Agent & Raw Cookie Bridge (`MainActivity.kt`, `google_login_webview_io.dart`)**: Strips Android `; wv` and `Version/X.Y` tokens so Google Sign-In does not block the embedded WebView with `403 disallowed_useragent`, enables third-party cookies, and adds the `com.lifeos.app/cookies` native `CookieManager` channel to read exact raw cookie headers without `webview_flutter_android`'s `split('=').last` truncation bug on values containing `=`. Includes Clear Cookies, Reload, and manual Done controls.
* **Windows Microsoft Edge WebView2 Integration (`webview_flutter_windows`, `google_login_webview_io.dart`)**: Checks `WebviewController.getWebViewVersion()` at launch, offers a direct Evergreen WebView2 Runtime installer button if missing, keeps sign-in popups in-window (`sameWindow`), reads native `HttpOnly` cookies via `getCookies()`, and releases Win32 focus on close.
* **Streamlined Google Account Screen (`ytm_sync_sheet.dart`)**: Promotes `Sign in with Google` as the primary action on Android and Windows while keeping manual `Cookie` / `headers_auth.json` paste inside an expandable fallback section (expanded automatically on Web).

### Dependency Pinning & CI Compatibility
* **Pinned Flutter 3.44.9 Lockfile Hygiene (`client/pubspec.yaml`, `client/pubspec.lock`)**: Added `webview_flutter: ^4.14.1`, `webview_flutter_android: ^4.14.1`, and `webview_flutter_windows: ^1.4.0` while keeping `client/pubspec.lock` strictly aligned with Dart `>=3.12.0 <4.0.0` / Flutter `>=3.44.0` (`webview_flutter_wkwebview: 3.26.2`, no `3.47+` SDK bumps).
* **Tests & CI Verification (`client/test/google_login_webview_test.dart`, `.github/workflows/release.yml`)**: Added 8 unit/widget tests covering cookie parsing with `=`, domain precedence, auth validation, host matching, `authuser` extraction, Android UA sanitization, and `YtmSyncSheet` rendering, and registered the test file in the pinned Flutter `3.44.9` GitHub Actions release workflow.

---

## LifeOS v2.3.1 (Build #125)

### Feed, Shorts & Android Navigation Fixes
* **Fixed Android 3-Button Navigation Collision (`youtube_client_dashboard.dart`, `youtube_channel_page.dart`, `youtube_player_screen.dart`)**: Wrapped the YouTube bottom navigation bar in `ColoredBox` + `SafeArea(top: false)` (and increased height to `58px`, `48px` when labels are hidden) so destinations never collide with Android's system navigation bar. Added bottom `SafeArea(top: false)` guards to the mobile watch sheet and channel page scroll views.
* **Deterministic Home Feed, Ad Stripping & Unauthenticated Fallback (`google_account.go`, `bridge.go`)**: Replaced Go random map iteration with deterministic priority-ordered extraction (`ytPriorityWalkKeys` + sorted remaining keys), stripped ad renderers (`adSlotRenderer`, `promotedSparklesWebRenderer`, `inFeedAdLayoutRenderer`, `displayAdRenderer`, `bannerPromoRenderer`, `searchPyvRenderer`, `statementBannerRenderer`, `brandVideoSingletonRenderer`, `promotedVideoRenderer`, `sparkleAdRenderer`), supported `videoWithContextRenderer`, pinned the `All` chip first while dropping empty-token non-All chips (`Custom feed`, `Your feed`), added a `"Back to All"` recovery action on empty topic chips, and added `"popular videos today"` search fallback (`fallback: true`) when unauthenticated `FEwhat_to_watch` returns zero items.
* **Authentic 9:16 Portrait Shorts Shelf & Fixed Shorts Thumbnails (`google_account.go`, `youtube_client_dashboard.dart`, `youtube_channel_page.dart`)**: Updated `parseYTShortsLockup` for YouTube's 2026/2027 `shortsLockupViewModel` schema (`thumbnailViewModel.image.sources` and `reelWatchEndpoint.thumbnail.thumbnails`, scoring `h > w` portrait variants and falling back to `oar2.jpg` instead of letterboxed `hqdefault.jpg`). Separated `shorts` from regular feed `items` on both backend and client so Shorts render in a horizontal 9:16 portrait shelf (and portrait grid on Channel Shorts tabs) rather than full-width 16:9 cards. Enriched items with `is_mix`, `is_members_only`, `is_upcoming`, and `is_watched` badges, plus deterministic colored fallback avatars.

### Complete YouTube ReVanced / RVX Settings & Customization Suite
* **Searchable 15-Category ReVanced Settings Hub (`youtube_revanced_settings.dart`, `revanced_settings_page.dart`)**: Upgraded the persistent store (`lifeos_yt_revanced_settings_v2`, with automatic migration from `v1`) and built a full-screen searchable settings page (`Material`-backed expandable categories) covering General, Appearance & Theme (`amoledBlack`, `headerLogoStyle`, `hideSessionTimerIcon`, `feedLayout`, `roundedFeedThumbnails`, `hideChannelAvatarsOnCards`, `compactFeedCards`), Feed & Content Filters (`hideFilterBar`, `hideSubsChannelStrip`, `hideWatchedVideos`, `hideLiveInFeed`, `hideUpcomingInFeed`, `hideMixPlaylists`, `hideMembersOnly`, keyword filters, blocked channels), Shorts (per-surface hiding, `Shelf`/`Compact` layout, badge toggle), Navigation & Toolbar (`wideSearchBar`, tab visibility, labels, Downloads shortcut), Video & Quality (quality, codec preference `Auto`/`H.264`/`VP9`, speed defaults, custom speed chips, per-video speed memory, auto-repeat, autoplay, background playback, audio-only default), Player Controls & Overlay (individual button visibility, remaining-time default, compact fullscreen controls, overlay opacity, button background toggle, auto-hide timeout including never, Ambient Mode, end cards/watermark/fullscreen panel toggles), Seekbar & Progress Bar (color presets, thumbnail progress height/toggle, hide buffered bar, chapter markers, SponsorBlock seekbar segments, tap-to-seek, chapter label), Swipe & Gesture Controls (brightness, volume, horizontal seek, sensitivity, portrait swipes, lock-screen ignore, double-tap seek step, long-press boost speed), Watch Page & Action Buttons (individual toggles for Like, Dislike, Share, Download, Save, Audio, Quality, SponsorBlock, External, Comments, Chapters, Subscribe, Related, auto-expand description, exact view counts), SponsorBlock (per-category modes, toast toggle/duration, skip count and time-saved stats), Return YouTube Dislike (percentage, ratio bar, compact pill), DeArrow, Captions (auto-enable, preferred language, font scale, background opacity, color, mini-player caption info), and Miscellaneous/Backup (JSON export/import, clear searches/watch data, reset all).
* **Live Wiring & DeArrow Proxy (`revanced.go`, `router.go`, `revanced_video_controls.dart`, `youtube_player_screen.dart`, `youtube_playback_coordinator.dart`)**: Added TTL-cached `/api/v1/youtube/dearrow` proxy endpoint (clean titles and `dearrow-thumb.ajay.app` thumbnails). Wired every settings category live across the dashboard, 3-dot video menu (`Block channel`, sanitized share links), video controls overlay, Watch Page (RYD like/dislike ratio bar, DeArrow title/thumbnail, `PopScope` exit confirmation, codec/speed/repeat/captions defaults), Channel page, and minimized SponsorBlock time-saved tracking. Fixed `IntrinsicWidth` horizontal layout sizing on the Watch Page Like/Dislike pill, wide search bar compact logo behavior on narrow mobile screens, and `Material` ink splash rendering on `RevancedSettingsPage` cards.

### Tests
* Added `TestFeedDeterministicOrderShortsAdsAndChips` and `TestHandleDeArrow` in `backend/host-daemon/internal/youtube/revanced_test.go` (`go test -race`, `go vet ./...`, and Linux cross-compile pass).
* Added `client/test/youtube_revanced_v231_test.dart` covering settings JSON export/import/reset roundtrip, `shouldHideVideo` filtering across surfaces/keywords/channels, `formatShareUrl`, speed/color helpers, `YoutubeVideo`/`DeArrowData` parsing, dashboard `SafeArea` bottom nav/AMOLED/wide-search layout, and `RevancedSettingsPage` live search filtering (67/67 Flutter tests and `flutter analyze --no-fatal-infos` pass).

---

## LifeOS v2.3.0 (Build #124)

### YouTube Stream HTTP 500 Panic Fix & Multi-Quality Playback Engine
* **Eliminated `HTTP 500: Internal stream resolver error` Crash (`bridge.go`, `router.go`, `innertube_player.go`)**: Fixed a Go typed-nil interface panic in `bridgeCall` where passing `(*bytes.Buffer)(nil)` to `http.NewRequest` triggered a nil-pointer dereference inside `net/http` whenever `newpipe-bridge` was healthy, breaking all `/api/v1/youtube/streams` lookups. Expanded the pure-Go InnerTube resolver with `TVHTML5_SIMPLY_EMBEDDED_PLAYER` and `MWEB` fallbacks, added multi-quality extraction (Auto HLS, progressive MP4 heights, audio-only stream, and timedtext captions), added `?itag=` and `?audio=1` support to `/api/v1/youtube/stream` with signed URLs, and added nil-safe DB guards.
* **Concurrent On-Device Video Resolver & Background Playback Adapter (`direct_youtube_video_resolver.dart`, `youtube_player_controller_adapter.dart`)**: Replaced sequential client timeouts with concurrent InnerTube client racing (`VISIONOS`, `TVHTML5_SIMPLY_EMBEDDED_PLAYER`, `WEB_SAFARI`, `MWEB`) with a 7s cap, switched CDN stream probes to YouTube's native `&range=0-1023` query style, exposed all selectable video/audio qualities (including desktop VP9 up to 4K via on-demand static DASH `.mpd` registration) and caption tracks, enabled `allowBackgroundPlayback: true` and automatic ExoPlayer `VideoFormat.hls`/`VideoFormat.dash` hints on Android/iOS, and widened playback speed up to `3.0x`.

### Full YouTube ReVanced Experience with LifeOS Integration
* **New YouTube & ReVanced Daemon Endpoints (`revanced.go`, `google_account.go`)**: Added `/api/v1/youtube/watch` (full description, views, publish date, likes, channel details, structured and description-parsed chapters, related Up Next feed, and comments token), `/api/v1/youtube/comments` (modern `commentEntityPayload` and legacy renderer pagination), `/api/v1/youtube/channel` (banner, avatar, handle, subscribers, Videos/Shorts/Live/Playlists tabs), `/api/v1/youtube/sponsorblock` (TTL-cached `sponsor.ajay.app` segments), `/api/v1/youtube/ryd` (TTL-cached Return YouTube Dislike counts), `/api/v1/youtube/suggest` (live search autocomplete), `/api/v1/youtube/captions` (SSRF-allowlisted JSON3/XML subtitle parser), and `/api/v1/youtube/action` (authenticated Like, Dislike, Subscribe, and Watch Later). Enriched feed and search items with `channel_avatar`, `is_short`, pagination `continuation`, and Home topic `chips`.
* **ReVanced Controls, SponsorBlock & Captions (`revanced_video_controls.dart`, `youtube_revanced_settings.dart`)**: Upgraded the video player overlay with colored SponsorBlock timeline markers, per-category auto-skip / manual Skip button / off modes, a 1-tap Undo auto-skip toast, seekbar chapter dividers with a live current chapter indicator, rendered subtitle/caption overlay with `CC` track picker, Autoplay toggle switch, Quality selector, minimize-to-mini-player control, and a full ReVanced Preferences sheet (SponsorBlock categories, Return YouTube Dislike, Hide Shorts, Ambient Mode, default quality, double-tap seek step, background playback, and watch position memory).
* **Authentic Watch Page, Channel Page & Persistent Mini-Player (`youtube_player_screen.dart`, `youtube_channel_page.dart`, `youtube_playback_coordinator.dart`, `youtube_client_dashboard.dart`)**: Rebuilt the YouTube Watch Page with sticky 16:9 mobile and two-column desktop layouts, Ambient Mode glow, expandable description, clickable chapters, Like/Dislike with Return YouTube Dislike counts, Share, Video/Audio Server Vault Downloads, Watch Later, interactive Comments bottom sheet, and Up Next/Related autoplay. Added `YoutubeChannelPage` and `YoutubePlaybackCoordinator` so minimizing a video docks a live persistent bottom mini-player without rebuffering while coordinating audio focus with LifeOS Music. Rebuilt `YoutubeClientDashboard` with Home/Subscriptions/You navigation, full-bleed 16:9 mobile cards and responsive desktop grids, red watch-progress bars, live search suggestions and history, Hide Shorts filtering, infinite scroll, and the LifeOS Watch Session timer chip.

### Tests
* Added `backend/host-daemon/internal/youtube/revanced_test.go` covering the `bridgeCall` nil-body regression, multi-quality InnerTube parsing, watch/chapters/related, comments, channel/Shorts detection, SponsorBlock and RYD caching, search suggestions, captions parsing/SSRF allowlist, and action fallback (`go test -race` passes).
* Added `client/test/youtube_revanced_overhaul_test.dart` covering `SponsorBlockEngine`, RYD compact formatting, ReVanced models, watch progress resume rules, and Watch Page mobile rendering with live quality switching (`flutter test` and `flutter analyze --no-fatal-infos` pass).

---

## LifeOS v2.2.9-r (Build #123)

### Zero-Lag Track Switching, Previous Navigation & Unplayable Fast-Fail
* **Rapid-Skip Burst Coalescing & Instant Outgoing Silence (`playback_controller.dart`, `playback_engine_io.dart`, `playback_engine_web.dart`, `lifeos_media_kit_player.dart`)**: Coalesced rapid back-to-back track switches (Next, Previous, and cover swipes within `280ms` using a `160ms` debounce) so skipping across dozens of tracks fires zero intermediate network or decoder requests while keeping frame-0 UI responsiveness. Immediately silences the outgoing deck via `silenceActiveForSwitch()` when standby is not primed, reports `isLoading` accurately throughout async stream resolution, debounces `SharedPreferences` metadata persistence (`350ms`), fixes `_recordCurrentTrackTelemetry` (`posMs < 3000`) to avoid SQLite history writes on instant skips, adds monotonic `_setUrlGen`, serialized `seek()` coalescing, and safe superseded-error handling to the Web engine, adds monotonic `_loadGen` to `LifeOSMediaKitPlayer`, and bounds `pause()`, `stop()`, `seek()`, and crossfade deck cleanup timeouts on native IO.
* **Accurate `previous()` Behavior & Shuffle Play History (`playback_controller.dart`)**: Added `shouldRestartCurrentTrackOnPrevious(...)` so pressing Previous during async track loading, after a playback error, or on a quick double-tap within the seek-guard window never gets trapped by a stale outgoing timestamp. Added a 64-entry `_playHistoryIds` stack so Shuffle Previous rewinds the actual played sequence and never re-picks the current track once history is exhausted. At index `0` with Repeat Off, Previous restarts locally via `seek(0)` without tearing down and re-resolving the stream.
* **Terminal Unplayable Fast-Fail & Working Auto-Skip (`direct_youtube_stream_resolver.dart`, `playback_controller.dart`, `music_dashboard_widget.dart`)**: Added `parseTerminalUnplayableReason(...)`, a 5-minute 128-entry negative unplayable cache (`getUnplayableReason`), and a `9s` `totalResolveTimeout` cap so private, deleted, copyright-blocked, or region-blocked videos fail immediately instead of stacking up to ~76 seconds of fallback timeouts (while preserving fallback retries for transient bot checks). Capped server warm-up at `10s`, skipped redundant `setUrl()` stalls when both direct and server resolution fail, fixed `next(userInitiated: false)` so `_onTrackCompleted()` propagates `isAutoSkip: true` (automatically skipping up to `2` consecutive unplayable tracks without looping), added `retryCurrentTrack()` to clear negative caches on explicit Retry, and added a 1-tap `Skip` action on the playback error snackbar.

### Smooth Cover Carousel, Zero-Jank UI & Native Android Artwork Pool
* **Gesture-Safe, Zero-`saveLayer` Cover Carousel (`poweramp_now_playing_sheet.dart`)**: Kept `PageView.builder` mounted for all non-empty queues (including single-track queues) so `1 -> N` Infinite Radio expansion never flashes or recreates the `PageController`, added `NotificationListener<ScrollNotification>` tracking `_isUserScrollingCover` so programmatic `animateToPage` never fights active user drags or flings, supported edge overscroll swipes to trigger Infinite Radio / Repeat All, routed cover swipes to `playFromCoverSwipe()`, replaced per-frame full-card `Opacity` `saveLayer` passes with `RepaintBoundary` + lightweight dim overlay, wrapped header mode pills in `FittedBox` to prevent narrow-screen overflow, and guarded `_onTracksChanged()` against unrelated library rebuilds.
* **UI Isolation & Race-Free Lyrics (`music_mini_player.dart`, `music_ambient_backdrop.dart`, `lyrics_sync_viewer.dart`)**: Exposed `crossfadeProgressNotifier` (`ValueNotifier<double>`) so 30fps Automix progress ticks update only the 2px mini-player bar without triggering full-app `ChangeNotifier` rebuilds, wired mini-player right swipe to `previous(forcePreviousTrack: true)`, shortened `MusicAmbientBackdrop` crossfade to `220ms`, and added a `_fetchGen` generation guard, 50-entry LRU cache, and `6s` timeout to `LyricsSyncViewer`.
* **Bounded Android Artwork Thread Pool & Downsampling (`MediaNotificationManager.kt`, `LifeOSWidgetProvider.kt`)**: Replaced unbounded per-skip OS threads with a shared 2-thread daemon `artExecutor`, added pre-I/O generation checks so stale skipped covers bail out immediately, added a 20-entry `LruCache<String, Bitmap>`, and switched `decodeAndScaleBitmap` to two-pass `inJustDecodeBounds` + `inSampleSize` decoding (bounded to 4 MB network reads).

### Go Host Daemon Stress Hardening & Zero-Race Stability
* **Fast-Path Rate Limiting, Cancellable Singleflight & Bridge Backoff (`security.go`, `ytstream.go`, `stream_cache.go`, `stream_cache_fill.go`)**: Routed `cache_only=1`, `metadata_only=1`, and local-library checks to a dedicated `fastMetaRateLimiter` (eliminating HTTP `429` rejections during rapid skipping), added a 512-entry TTL cache + singleflight on `enrichTrackFields`, rewrote `resolveAudioStreamInternal` with waiter-counted cancellable singleflight so skipping aborts orphaned `yt-dlp` subprocesses and frees `ytDlpSlots` immediately while keeping shared resolves alive for remaining callers, checked `bridgeNextAttempt` backoff before probing `newpipe-bridge` (with pooled HTTP clients), and switched `StartBackgroundStreamPrefetch` to bounded chunked `&range=` fetches for `googlevideo.com` URLs.
* **Bounded Lyrics, Radio, PO-Token & DB Race Fixes (`lyrics.go`, `recommendations.go`, `po_token.go`, `db.go`, `metadata_repair.go`)**: Replaced bare `http.Get()` in `HandleGetLyrics` with a pooled `6s` context-aware client, 1 MB read limit, singleflight, and 256-entry 30-minute TTL cache; added singleflight + 256-entry cap to `FetchYouTubeMusicRadioVibe`; added `visitorData` singleflight and `15s` offline negative backoff to `HandleGetPoToken`; and guarded `StartMetadataRepairWorker` with `sync.Once` plus `dbMu` to eliminate `go test -race` data races on `music.DB`.

### Automated Stress & Regression Tests
* Added `backend/host-daemon/internal/music/music_stress_test.go` (8 concurrent `-race` stress suites covering rapid `cache_only`/`metadata_only`, orphaned `yt-dlp` cancellation, shared singleflight survival, bridge backoff, chunked prefetch, lyrics cache/cancel, and offline PO-token backoff).
* Added `client/test/music_stress_and_navigation_test.dart` (13 stress and widget tests covering 50x rapid skip/swipe burst coalescing, out-of-order async cancellation, all `previous()` edge cases, Shuffle history, terminal unplayable fast-fail, bounded auto-skip chains, `crossfadeProgressNotifier` isolation, and `PowerampNowPlayingSheet` rapid cover swipes).
* Updated `client/test/direct_youtube_resolver_test.dart` and `client/test/playback_controller_radio_test.dart` to fix stale `WEB_SAFARI` probe/clientName expectations and initialize `SharedPreferences` mocks cleanly.

---

## LifeOS v2.2.9-q (Build #122)

### Seek Bounce, Rapid-Skip & Streaming Stability
* **Fixed Seek Bounce & Stale Recovery Races (`playback_controller.dart`)**: Added monotonic `_seekGen`, `_activeRecoveryId`, and a bounded seek guard window (`resolveSeekGuardPosition`) so stale pre-seek position ticks (such as a `38s` echo arriving after seeking to `4s`) never overwrite `_lastKnownPosition` or `persistPlaybackPosition`. Seeking during an active mid-track recovery now cancels the stale recovery and restarts directly at the new user target, post-`setUrl` resume seeks verify `seekGenAtLoad == _seekGen`, and seeking while `idle` stores the target offset cleanly instead of failing.
* **Serialized Rapid Scrubbing (`playback_engine_io.dart`)**: Added `_seekGen` and a single-flight coalesced seek loop (`_seekInFlight` + `_queuedSeekPosition`) so rapid back-to-back seeks execute sequentially and always land on the latest user target without overlapping ExoPlayer calls. Pending seeks are cleared automatically on `setUrl()`, `switchToStandbyIfPreloaded()`, and `stop()`.
* **Hardened Chunked Stream Proxy (`direct_chunked_stream_proxy_io.dart`)**: Bounded non-200/206 upstream `res.drain<void>()` calls with a 1-second timeout and `req.abort()` fallback, and tracked `bytesSent` against `expectedBodyBytes` so incomplete upstream loops abort the socket via `detachSocket(writeHeaders: false).destroy()` instead of closing with a truncated HTTP 206 `Content-Length`.
* **Zero-Flicker Waveform Scrubber (`waveform_seekbar.dart`)**: Switched deterministic waveform generation to a synchronous deduplicated static helper (`generateDeterministicWaveform`) to remove spinner flashes and async rebuilds on track switches, added an optimistic seek hold (`1200ms` / `1500ms` arrival tolerance) so the scrubber never snaps back while waiting for ExoPlayer, cached `Paint` objects in `_WaveformPainter`, and included active/inactive colors in `shouldRepaint`.

### Equalizer, Tone & Reverb Improvements
* **Cross-View DSP Synchronization (`poweramp_equalizer_modal.dart`, `poweramp_tone_reverb_view.dart`)**: Subscribed both the Equalizer modal/embedded tab and the Tone & Reverb view to `AudioDspService.instance.onDspChanged` (with `_isSyncingFromSelf` guards) so changes stay synchronized everywhere without drag jitter.
* **Real Tone Controls & Accurate Reverb Behavior (`poweramp_tone_reverb_view.dart`, `audio_dsp_service.dart`)**: Added Bass (`90 Hz`) and Treble (`9.5 kHz`) shelf EQ controls with `On/Off` and `Flat` buttons directly on the `Tone` tab, fixed `_resetReverb()` to call `AudioDspService.resetReverb()` (turning reverb off at `0%` mix instead of loading `Small Room`), added per-dial `defaultValue` for double-tap resets, wired `reverbPreDelayMix` into the desktop FFmpeg `aecho` early-reflection taps, and replaced misleading convolution reverb wording with accurate desktop/Android status notes.
* **Accurate Headroom & dB Readouts (`poweramp_equalizer_modal.dart`)**: Updated the Dynamic Limiter subtitle to reflect the active `-0.5 dBFS` peak guard on the 64-bit engine, updated the Auto-Preamp Compensation subtitle reactively while dragging EQ bands (explicitly showing zero hidden ducking when off), and displayed real `+X.X dB` shelf gain on the Bass and Treble rotary knobs.

### Plain-Language Download Manager Redesign
* **Fixed Lost Queue Fields & Added Helpers (`music_models.dart`, `music_repository.dart`)**: Preserved `qualityMode` and `stage` inside `DownloadQueueItem.copyWith` and `MusicRepository.loadDownloadQueue()`, added `quality_mode` to `DownloadQueueCreate`, and introduced `friendlyQualityLabel`, `friendlyStatusLabel`, and `friendlyErrorMessage`.
* **Clearer Download Options (`download_quality_dialog.dart`)**: Removed technical jargon and emojis, reorganized choices into `Save on This Device` (`Save for Offline Listening`) and `Save to Home Server Library` (`Best Available Quality` and `Quick Save`), moved lossless source setup to `Advanced quality sources`, and added YouTube `hqdefault.jpg` artwork fallback.
* **Upgraded Downloads Sheet (`download_queue_sheet.dart`)**: Added live summary counts, filter chips (`All`, `Active`, `Failed`, `Saved`), pull-to-refresh and manual refresh, plain stage and `%`/MB progress readouts, 1-tap `Retry` for failed/cancelled items, `Retry Failed` bulk action, honestly labeled `Clear History`, friendly error messages with expandable technical details, and YouTube `hqdefault.jpg` artwork fallback.

### Tests
* Added `resolveSeekGuardPosition` unit tests in `client/test/music_midtrack_recovery_test.dart`.
* Added `client/test/download_queue_and_dsp_test.dart` covering `DownloadQueueItem` `copyWith` preservation and plain-language helpers, `DownloadQueueCreate` `quality_mode` serialization, `WaveformSeekbar.generateDeterministicWaveform`, and `AudioDspService` `reverbPreDelayMix` filter wiring and `resetReverb()`.

---

## LifeOS v2.2.9-p (Build #121)

### Manual Track Switching Stability & Interruption Guards
* **Prevented Interrupted Rapid Skips from Stopping or Disposing Active `AudioPlayer` (`playback_engine_io.dart`, `playback_engine_web.dart`, `playback_engine.dart`)**: Added `_setUrlGen`, `shouldAutoPlay`, and `PlaybackEngine.isInterruptedLoadError(...)` (exported conditionally from `playback_engine.dart`). Superseded `setUrl()` calls raising `PlayerInterruptedException` no longer invoke `_recoverActiveDeckAfterFailure()` (`stop()` / `dispose()`) on the active deck. Incremented `_setUrlGen` on `pause()`, `stop()`, `switchToStandbyIfPreloaded()`, and `startCrossfade()` swaps, and wrapped `pause()`, `stop()`, and `seek()` defensively against interrupted or disposed player errors.
* **Safe Pause, Rapid Next/Prev & Restart Handling (`playback_controller.dart`)**: Cancelled in-flight `_playToken` when pausing during track load, tracked `_crossfadeTargetIndex` so rapid manual `next()` / `previous()` calls advance from the right index instead of stacking crossfades or sticking on the old track, reloaded cleanly from `00:00` in `previous()` when the player is `idle` or errored instead of calling `seek(Duration.zero)`, and caught interruption errors in `seek()`.

### Album Cover & Metadata Sync Reliability
* **Fixed Stuck Now Playing Cover Carousel (`poweramp_now_playing_sheet.dart`)**: Added bounded post-frame retries (up to 6 frames) in `_scheduleCoverPageSync` when the `PageController` is transiently unattached instead of prematurely poisoning `_lastSyncedQueueIndex`, verified actual `ctrl.page` drift in `_onPlaybackChanged`, tracked queue signature changes (`_lastNotifiedQueueSignature`) to recreate the controller cleanly when a queue is replaced, ignored `onPageChanged` callbacks from retiring `PageController` instances inside `AnimatedSwitcher`, and added repository metadata / `hqdefault.jpg` fallbacks in the carousel builder.
* **Guaranteed Enrichment & YouTube Fallback Covers (`playback_controller.dart`, `music_cover_art.dart`, `android_media_bridge.dart`)**: Ran `_applyMetadataHeal` and `_enrichTrackMetadata` across all playback paths (frame-0 cache, server hit, standby swap, direct YouTube streams, and Automix crossfades), allowed fetching missing empty covers even under Data Saver, persisted enriched metadata via `rememberTrack` and `_persistLastTrackMeta`, synthesized `https://i.ytimg.com/vi/<id>/hqdefault.jpg` when empty in `fallbackThumbnailForItem()`, radio appends, and `AndroidMediaBridge._effectiveThumbFor()` (also tracking `album` changes), and added `hqdefault.jpg` fallback with `1.34x` crop in `MusicCoverArt` when a YouTube image URL is empty or fails to load.

### Android Notification & Home Widget Thread Safety
* **Eliminated Stale Async Metadata Overwrites (`MediaNotificationManager.kt`, `LifeOSWidgetProvider.kt`)**: Added `stateLock` + `@Volatile updateGen` in `MediaNotificationManager` (setting `allowServiceUpdate = false` on async bitmap completion) so late thumbnail threads from skipped tracks never overwrite `MediaSession`, notification metadata, `cachedBitmap`, or trigger stale `startForegroundService` calls. Added `widgetLock` + shared `renderGen` per state change in `LifeOSWidgetProvider` (supporting multiple widgets) and cleared stale album bitmaps immediately when switching tracks.

### Tests
* Added `PlaybackEngine.isInterruptedLoadError` and `PlaybackController.fallbackThumbnailForItem` unit tests in `client/test/music_playback_hardening_test.dart`.

---

## LifeOS v2.2.9-o (Build #120)

### Background & Screen-Off Playback Stability
* **CPU & Wi-Fi Wake Locks (`MediaPlaybackService.kt`)**: Added `WAKE_LOCK` and `ACCESS_WIFI_STATE` permissions in `AndroidManifest.xml`, and acquired non-reference-counted `PowerManager.PARTIAL_WAKE_LOCK` (4-hour bounded timeout) plus `WifiManager.WifiLock` (`WIFI_MODE_FULL_LOW_LATENCY` on API 29+, `WIFI_MODE_FULL_HIGH_PERF` on older APIs) in `MediaPlaybackService` during active playback, releasing them on pause, stop, and `onDestroy()`.
* **ExoPlayer Network Wake Mode & Deeper Buffers**: Patched `just_audio` `AudioPlayer.java` via `client/tool/patch_appflowy.py` to set `builder.setWakeMode(C.WAKE_MODE_NETWORK)`. Added `audioLoadConfiguration` (`30s` min buffer, `60s` max buffer, `1200ms` playback start, `2500ms` after rebuffer, `prioritizeTimeOverSizeThresholds: true`) across all three `AudioPlayer` decks in `playback_engine_io.dart`.

### Universal 64-Bit Poweramp-Class Android Equalizer
* **In-Process 64-Bit Biquad DSP Engine (`PowerampAudioProcessor.kt`)**: Added a pure Kotlin `BaseAudioProcessor` executing 64-bit `Double` RBJ Direct Form II Transposed biquads directly inside ExoPlayer's `DefaultAudioSink` (injected via `ExternalAudioHook` in `patch_appflowy.py`, wired in `MainActivity.kt`, with `androidx.media3:media3-{common,exoplayer}:1.4.1` in `build.gradle.kts`). Delivers identical sound across Android 8-17 devices with zero FFT overlap-add artifacts, zero vendor AudioFX HAL bugs, and negligible screen-off CPU load.
* **Signal Chain & Open Dynamics**: Implemented smoothly ramped Preamp (`-18..+12 dB`, `8ms` ramp, zero hidden ducking), 10-band ISO peaking EQ (`31.25..16000 Hz`, `Q=1.414`, `-15..+15 dB`), Bass low-shelf (`90 Hz`, `+10.5 dB`) & Treble high-shelf (`9500 Hz`, `+10.5 dB`), per-deck 3-band DJ Isolator, clean Mid/Side StereoX widener (no comb-filter delay), and an open peak limiter (`-0.5 dBFS` / `0.944`, `0.5ms` attack, `180ms` release + C1 `tanh` soft-knee above `0.94`). Remains bit-transparent pass-through when unbound from music decks (protecting voice messages).
* **Prioritized Engine & Softened Fallback (`AndroidDspBridge.kt`)**: Prioritized `PowerampAudioProcessor` (releasing OEM `DynamicsProcessing`/`Virtualizer` effects to prevent double-EQ) and surfaced `Poweramp 64-Bit Biquad Engine` in `engineName`. Softened fallback `DynamicsProcessing` to `4:1` / `-0.5 dBFS` / `2ms` attack / `160ms` release with `+10.5 dB` tone shelves and `MAX_VIRTUALIZER_STRENGTH = 450f`.

### Desktop Parity & Tests
* **Desktop `mpv` & Legacy 5-Band Parity (`audio_dsp_service.dart`)**: Matched `+10.5 dB` Bass (`90 Hz`) and Treble (`9500 Hz`) shelves, clean M/S `stereotools` (removed comb-filter `delay=`), open `alimiter=limit=0.94:attack=2:release=140:level=disabled`, and legacy 5-band Android fallback mapping (`+10.5 dB`, `-15..15 dB` clamp). Updated `effectivePreamp` Auto-Preamp calculation for `+10.5 dB` shelves.
* **Updated Tests**: Updated `client/test/poweramp_dsp_and_metadata_test.dart` assertions for `+10.5 dB` shelves (`bass=g=5.3:f=90:w=0.7`, `treble=g=5.3:f=9500:w=0.7`), clean M/S width (`slev=1.34`), open `alimiter`, and `-11.25 dB` Auto-Preamp compensation.

---

## LifeOS v2.2.9-n (Build #119)

### Session Token Persistence & Google Account 401 Clarity
* **Fixed Single-Use Refresh Token Save Race**: Added `PreferencesService.setTokens({access, refresh})` and snapshotted `authToken.value` / `refreshToken.value` before asynchronous secure-storage writes in `PreferencesService.save()`. Updated `AuthService` (`login`, `_performRenewToken`, and `logout`) to persist access and refresh tokens together so the old consumed refresh token is never written back over a newly rotated token. Also updated `validateSession()` to return `false` on explicit HTTP `401` rejections instead of treating them as offline success.
* **Separated LifeOS JWT `401` from Upstream Google Cookie Errors**: Tagged daemon `401` rejections from `RequireAuth` and `WithAuthGate` (`backend/host-daemon/internal/auth/middleware/jwt.go`) with `X-LifeOS-Auth-Error: invalid_session`. Updated `HandleYtmConnect` and `HandleYtmSyncNow` (`backend/host-daemon/internal/music/ytm_sync.go`) to return structured JSON (`application/json`, `code: "ytm_auth_invalid"`) with `HTTP 422` and `X-Auth-Scope: upstream` when Google rejects cookies, preventing older and newer clients from mistaking Google cookie errors for LifeOS session expiry and consuming the refresh token.
* **Clear Error Reporting Across Daemon Requests & Google Account Screen**: Updated `ApiClient._sendWithAutoRefresh` to skip `renewToken()` for upstream Google/YouTube Music auth failures, added `ApiClient.extractErrorMessage` (used across `getDaemon`, `postDaemon`, `putDaemon`, `patchDaemon`, `deleteDaemon`, `postDaemonSlow`, and `getDaemonSlow`) to convert plain-text LifeOS `401` responses into a clear re-login prompt, added `MusicRepository.fetchYtmSyncStatus()`, and surfaced status errors immediately in `YtmSyncSheet` instead of silently showing `Not Connected`.

### Tests
* Added `client/test/api_client_auth_error_test.dart` covering `ApiClient.extractErrorMessage` and `ApiClient.isUpstreamAuthError`.
* Updated `backend/host-daemon/internal/auth/middleware/gate_test.go` to assert `X-LifeOS-Auth-Error: invalid_session` on `401`, and added `TestYtmConnectUpstreamAuthErrorReturns422JSON` in `backend/host-daemon/internal/music/ytm_sync_test.go`.

---

## LifeOS v2.2.9-m (Build #118)

### Equalizer Distortion & Static Fix (Android & Desktop)
* **Eliminated `10ms` FFT Distortion on `DynamicsProcessing`**: Updated `AndroidDspBridge.kt` to try `VARIANT_FAVOR_TIME_RESOLUTION` (with and without `PostEQ`) first, then fall back to `VARIANT_FAVOR_FREQUENCY_RESOLUTION` only with explicit `32.0f ms` or `21.3f ms` preferred frame durations (`DpAttempt`). Removed the default `10ms` (512-sample FFT) fallback that caused continuous crackling/static on Xiaomi/MIUI/HyperOS HALs; devices rejecting larger FFT frames now drop cleanly to Legacy 5-Band.
* **Brickwall Limiter, Safe Stage Ordering & Variant Telemetry**: Strengthened the `DynamicsProcessing.Limiter` from `4ms / 6:1 / -0.5 dBFS` to `1.0ms / 10:1 / -1.5 dBFS` (`60ms` release, `0.0 dB` post-gain), clamped PreEQ bands to `[-12, +12] dB` and Bass/Treble shelves to `+8.0 dB`, and configured `inputGain`, `PreEQ`, `Limiter`, and `PostEQ` before calling `dp.setEnabled(true)` to eliminate enable-transition pops. Surfaced the active variant in `engineName` (e.g. `DynamicsProcessing 10-Band (Time)`, `(Freq 32ms)`, `(Freq 21ms)`, or `Android FX Legacy (5-Band)`).
* **Removed Double Bass Boost & Capped Virtualizer**: Removed legacy Q15 `BassBoost` across all Android paths (since `DynamicsProcessing` PreEQ and legacy `AndroidEqualizer` already apply Bass/Treble shelves), lowered `MAX_VIRTUALIZER_STRENGTH` from `650f` to `400f` to prevent phase static on speakers/Bluetooth, and cleared cached DSP state cleanly on dead-effect errors.
* **Fixed `Auto-Preamp Compensation` & Desktop `mpv` Headroom**: Updated `AudioDspService.effectivePreamp` to include Bass/Treble tone shelves when both `autoPreamp` and `toneEnabled` are ON (preserving zero silent volume ducking when `autoPreamp` is OFF). Reduced Desktop `mpv` `bass`/`treble` max gain from `+18 dB` to `+9 dB`, tamed `stereotools` (`slev` up to `2.1`, `delay` up to `3.0ms`), and switched FFmpeg's limiter to `alimiter=limit=0.84:attack=2:release=60:level=disabled` so auto-leveling no longer boosts output back to `0 dBFS`. Matched legacy 5-band tone shelf gain (`+8.0 dB`) and `[-12, +12] dB` clamp in `_mappedAndroidGains()`.

### Tests
* Updated `client/test/poweramp_dsp_and_metadata_test.dart` to assert safe `bass`/`treble`/`stereotools`/`alimiter` (`level=disabled`) filters, `Auto-Preamp` tone-shelf compensation when ON, and zero silent ducking when OFF.

---

## LifeOS v2.2.9-l (Build #117)

### Android DSP Stability & Automix Controls
* **Fixed `DynamicsProcessing: AudioEffect: bad parameter value` Fallback**: Updated `AndroidDspBridge.kt` to configure 10-band PreEQ, 3-band PostEQ, Limiter, and input gain directly on `DynamicsProcessing.Config.Builder`, retrying across `VARIANT_FAVOR_TIME_RESOLUTION`, `VARIANT_FAVOR_FREQUENCY_RESOLUTION`, and a PostEQ-less fallback before degrading to legacy 5-band AudioFX (clearing stale `lastError` once initialization succeeds).
* **Safe AudioFX Toggles & Dead-Effect Cleanup**: Deduplicated `BassBoost` writes (`lastBbEnabled` / `lastBbStrength`), isolated `Limiter` toggle errors with accurate `limiterSupported` telemetry, released dead `DynamicsProcessing` / `Virtualizer` / `BassBoost` handles on `IllegalStateException` / `DEAD_OBJECT`, serialized `applyGlobalDsp` calls in `AudioDspService`, removed stale `AndroidEqualizer` instances when deck pipelines rebuild, and skipped redundant legacy 5-band EQ IPC when only `Dynamic Limiter` changes.
* **Fixed Stuck `Buffering Deck B...` & Transition Guards**: Bounded direct stream resolution in `_preloadStandbyHybrid` to 8 seconds and `_executeManualMix` preloading to 20 seconds with guaranteed `mixTelemetry` cleanup on error or timeout. Cancelled active crossfades cleanly when switching to `Gapless`, bounded `outgoing.stop()` to 1200ms during gapless switches, displayed honest fallback subtitles on `Dynamic Limiter`, replaced hardcoded standby isolator offsets with live `0dB` telemetry, and wrapped `mixNextNow()` in `try/catch`.

### YouTube Video Playback (HLS / Static DASH MPD / Go InnerTube Fallback)
* **Direct Device-Side YouTube Video Resolver**: Added `DirectYouTubeVideoResolver` (`VISIONOS` 1.02, `WEB_SAFARI`, and `MWEB` with `PoTokenManager`) prioritizing native seekable HLS `.m3u8` master playlists, then progressive muxed `avc1` MP4, then static two-`AdaptationSet` MPEG-DASH `.mpd` manifests (`video/mp4` + `audio/mp4`) served via `DirectChunkedStreamProxy.registerVideoDashMpdXml` (`/v/<token>.mpd`) with zero video bytes proxied through Dart.
* **In-App Player Headers & Mid-Playback Recovery**: Forwarded `httpHeaders` through `YoutubePlaybackAdapter.open` to `MediaKit` (`Media`) and `VideoPlayerController.networkUrl`. Updated `YoutubePlayerScreen` to resolve directly on the device before falling back to `/api/v1/youtube/streams`, and to retry once with a forced refresh (seeking back to the last valid position) on mid-playback errors instead of immediately failing to the external YouTube prompt.
* **Backend Pure-Go InnerTube Video Fallback & `WEB_SAFARI` Fix**: Added `backend/host-daemon/internal/youtube/innertube_player.go` (wired into `resolveVideoStream` ahead of `yt-dlp`) and widened the `yt-dlp` format selector to include `best[protocol^=m3u8]`. Fixed `WEB_SAFARI` sending `clientName: "WEB_SAFARI"` instead of `"WEB"` (which caused HTTP 400 from InnerTube) in both Go and Dart resolvers.

### Tests
* Added `client/test/direct_youtube_video_resolver_test.dart` covering HLS decoration, muxed MP4 filtering, and static two-`AdaptationSet` DASH MPD XML generation.
* Added `backend/host-daemon/internal/youtube/innertube_player_test.go` covering InnerTube payload parsing and waterfall ordering, updated `google_account_test.go` to stub `innerTubeVideoFn` deterministically, and updated `_FakeYoutubePlaybackAdapter.open` in `client/test/youtube_revanced_controls_test.dart`.

---

## LifeOS v2.2.9-k (Build #116)

### Mid-Track 403 Error Recovery & Exact-Position Resume
* **Caught `just_audio` 0.10.x Platform Errors via `errorStream`**: Subscribed `PlaybackController` directly to `player.errorStream` (with 1500ms deduplication and full subscription cleanup on dispose) so mid-track and seek HTTP 403 errors trigger recovery instead of dropping silently to `idle` and restarting at `00:00`.
* **Exact-Position Recovery Without Locking AutoMix Deck B**: Preserved `lastKnownPosition` per track ID, added optional `Duration? initialPosition` to `PlaybackEngine.setUrl` on IO and Web (keeping Deck B completely free for AutoMix preloading), and added pure testable helpers (`computeRecoveryTargetMs` with a 300ms rewind guard, `shouldResumeOnIdlePlay`, and `chooseMidTrackRecoveryAction`). On the first mid-track error, the client invalidates cached PO tokens, excludes the failed InnerTube client for that track, and reloads direct at the saved position; on a second failure, it falls back to server disk cache / live proxy at the same position. Idle `togglePlayPause()` now resumes from `lastKnownPosition` instead of restarting from `00:00`.

### Server-Side PO Token Provider & Direct URL Resolution (No `base.js` Decipherer)
* **Loopback `bgutil-pot` Rust Service Setup**: Added `backend/pot-provider/bgutil-pot.service` (systemd unit bound to `127.0.0.1:4416` with `MemoryHigh=200M`, `MemoryMax=256M`, and strict sandboxing), Docker Compose fallback (`brainicism/bgutil-ytdlp-pot-provider:2.0.2`), and installation documentation matching the verified `bgutil-pot-rs` v0.8.1 `POST /get_pot` schema.
* **JWT-Gated Go Daemon Endpoints**: Added `GET /api/v1/music/po-token` (`HandleGetPoToken` in `backend/host-daemon/internal/music/po_token.go`) with in-memory LRU caching (512 entries, capped 6h TTL), singleflight deduplication, `sw.js_data` `visitorData` caching, dedicated IP rate limiting, and `503` degradation when the provider is offline. Added `GET /api/v1/music/direct-url` (`HandleGetDirectURL`) reusing `yt-dlp` and `isAllowedRedirectURL` to return only the resolved `https://*.googlevideo.com` URL without proxying audio traffic or running custom `base.js` deciphering. Left `HandleResolveStreamURL` unchanged.
* **PO-Token-Aware InnerTube Client Wave**: Updated `DirectYouTubeStreamResolver` to race `VISIONOS` 1.02 (zero-PO fast path with `&cpn=`) alongside BotGuard-compatible `WEB_REMIX` and `MWEB` clients carrying `serviceIntegrityDimensions.poToken` plus `&pot=`/`&cpn=`, with `WEB_SAFARI` HLS `.m3u8` and `/api/v1/music/direct-url` fallback. Added `PoTokenManager` with LRU + `SharedPreferences` session caching, singleflight coalescing, `invalidate()`, exponential WebView backoff cooldown, Data Saver guards, and `preRefreshIfExpiring`.

### Android Ephemeral Hidden WebView Fallback & Foreground Pre-Refresh
* **Sandboxed Kotlin Attestation Bridge (`PoTokenWebViewBridge.kt`)**: Added `com.lifeos.app/youtube_attestation` (registered in `MainActivity.kt` with `WeakReference<Activity>` lifecycle hooks) using a minimal `loadDataWithBaseURL("https://www.youtube.com", ...)` harness with a single nonce-guarded `@JavascriptInterface` method (`PotJsBridge.report`). Enforces CSP and `shouldInterceptRequest` HTTPS host allowlists, disables navigations, file/content access, DOM storage, images, popups, and third-party cookies, omits `evalCipher` and raw token logging, handles `onRenderProcessGone`, and immediately detaches and calls `destroy()` on completion, timeout, error, or Activity teardown.
* **Foreground vs Background Handling**: Attaches a 1x1 `INVISIBLE` WebView only while a resumed Activity is live (`8s` timeout); otherwise runs a headless `applicationContext` WebView with a shorter `4s` timeout. Wired `PoTokenManager.setForegroundActivity` and proactive `<15m` `preRefreshIfExpiring` (`onlyIfCached` guard on idle resumes) into `app_lifecycle.dart`, and routed Windows/Linux/macOS/Web through a no-op stub with zero new `pubspec.yaml` dependencies.

### Tests
* Added `backend/host-daemon/internal/music/po_token_test.go` covering cache hits/refresh/schema, singleflight deduplication, `503` provider-down behavior, `direct-url` host validation, and JWT auth enforcement.
* Added `client/test/po_token_manager_test.dart` and `client/test/music_midtrack_recovery_test.dart`, and expanded `client/test/direct_youtube_resolver_test.dart` for `VISIONOS`/`WEB_REMIX`/`MWEB` PO token injection, `excludeClients`, `&pot=`/`&cpn=` preservation, `WEB_SAFARI` HLS, and server direct-url fallback.

---

## LifeOS v2.2.9-j (Build #115)

### Direct YouTube Streaming & Instant Seeking
* **Zero-Audio-Proxy Direct DASH/HLS Playback**: Prioritized the `ANDROID_VR` InnerTube client (unciphered, no PO token required) in `DirectYouTubeStreamResolver`, extracted `initRange`, `indexRange`, `approxDurationMs`, `audioChannels`, `audioSampleRate`, and `hlsManifestUrl`, and added `DirectChunkedStreamProxy.registerDashMpd` serving only a tiny static `.mpd` manifest with `<BaseURL>` pointing directly to `googlevideo.com` so audio streams directly from YouTube CDN on Android and Desktop. Forwarded `direct.headers` for `<BaseURL>` requests and disabled `just_audio`'s redundant `useProxyForRequestHeaders` loopback proxy on Android/Desktop.
* **Hardened Range Seeking (No More Stalls or Restarts to 0:00)**: Updated the fallback `DirectChunkedStreamProxy` to use YouTube's native `&range=start-end` query parameter, strictly reject upstream `200 OK` byte-0 responses on non-zero seeks (eliminating forged `206` headers), fix suffix-range `bytes=-N` and `416` handling, abort upstream requests immediately on `resp.done`, raise `maxConnectionsPerHost` to `12`, buffer 512 KB chunks cleanly away from downstream backpressure timeouts, and retry via `invalidateAndResolve` on `403`. Added mid-track seek-error recovery in `PlaybackController` (preserving `_pendingSeekTarget` with `_playToken`/`_queueSessionToken` guards) instead of dropping to `idle` and restarting at `0:00`.
* **Desktop `libmpv` & Backend `ytstream` Seeking Fixes**: Fixed `LifeOSMediaKitPlayer` zeroing position when `completed` emitted `false` and configured `force-seekable=yes` plus lavf HTTP reconnect options. Changed `WaveformSeekbar` from `onTapDown` to `onTapUp` (ignoring zero-duration seeks) and routed `LyricsSyncViewer` seeks through `PlaybackController.instance.seek`. Updated backend `ytstream.go` with sequential 2 MiB `&range=` windows (`proxyGoogleVideoChunked`), byte-0 rejection on non-zero `Range` seeks, `liveSessions` protection against mid-song cache file swaps, `Cache-Control: private, max-age=3600`, a dedicated `http.Transport`, and client `UserAgent` preservation in `resolveViaNewPipeBridge`.

### Reliable Dual-Deck Auto-DJ / AutoMix
* **Fixed Android `await play()` Crossfade Deadlock**: Replaced blocking `await player.play()` calls in `PlaybackEngine` (`startCrossfade`, `switchToStandbyIfPreloaded`, `setUrl`, `play`) with `_startNonBlockingPlay` plus a bounded `_waitUntilAudioFlowing` (900ms) check so the 50ms crossfade timer reliably starts on Android once Deck B outputs audio.
* **Track-ID Standby Tracking, Shuffle Lookahead & Analysis Retries**: Tracked standby readiness by `trackId` (`isStandbyReadyForTrack`, `preloadedTrackId`) to eliminate signed-vs-unsigned URL mismatches, deduplicated concurrent preloads, added cue pre-seeking (`updateStandbyCue`), isolated `_fadingOutPlayer` until fade-out stops, cached a deterministic `_peekedShuffleNextIndex` so Shuffle targets one consistent next track, replaced permanent `_audioFeaturesRequested` blacklisting with a 9s retry cooldown (`_audioFeaturesRetryAfter`), fixed `usedDirect` detection on crossfaded direct tracks, added a conservative 1800ms blend lead for un-analyzed YouTube tracks >60s, clamped `blendDurationMs` to remaining duration, and allowed local/vault preloading under Data Saver (plus explicit `mixNextNow()`).
* **Desktop Deck IDs & Web Clarity**: Captured lazily-initialized Desktop `mpv` player IDs via `LifeOSJustAudioMediaKit.onPlayerInitialized`, deduplicated identical `af` writes in `NativeAudioDspEngine`, kept Desktop crossfades on a glitch-free equal-power S-curve volume ramp, and added a Web info badge inside `PowerampEqualizerModal` noting native-only dual-deck Automix.

### Autoplay Radio & Next Button Fixes
* **Singleflight Radio Seeding & Parallel Start**: Replaced the bare `_isFetchingRadio` boolean in `PlaybackController` with a shared singleflight `Future<int>` (`_radioFetchInFlight`), `_queueSessionToken`, and monotonic `_skipToken` so rapid Next taps wait for the active radio fetch and advance cleanly instead of dropping silently. Started radio in parallel with `_playAt(0)` inside `playTrackAndStartRadio`, enabled radio seeding across `playQueue`/`_playAt`/cold-start resume even on direct streams, allowed Next on a 1-track queue to expand radio even with `Repeat All`, expanded offline fallback candidates (`likedTracks`, `offlineTracks`, `ytmHomeShelves`, `knownTrackMetadata`), and wrapped `PowerampQueueSheet` in a live `ListenableBuilder`.
* **Client Timeout & Backend InnerTube `/next` Fixes**: Raised `MusicRepository.getRecommendations` timeout from 5s to 18s with a direct native `DirectYouTubeStreamResolver.fetchRadioNext` fallback. Updated backend `FetchInnerTubeRadio` (`innertube_browse.go`) to unwrap `playlistPanelVideoWrapperRenderer`, always send `X-Youtube-Client-Name: 67` and `enablePersistentPlaylistPanel: true`, retry `RD<seedID>` when `RDAMVM<seedID>` returns fewer than 3 tracks, and enforce a 4-character minimum on substring seed deduplication (`recommendations.go`).

### Cover Art Sync & Rendering Performance
* **Fixed Stale Cover Art & Deck Binding in Now Playing**: Removed stale `widget.thumbnailUrl` / `widget.*` fallbacks when `_activeItem != null`, replaced `PageController` sync in `PowerampNowPlayingSheet` with monotonic `_coverSyncGen` + post-frame sync + safe controller recreation on mode/queue-size transitions + explicit `ValueKey`s, expanded `_onPlaybackChanged()` to track healed metadata/thumbnail and player identity, rebound all player streams/controls to `_activePlayer`, and updated `MusicDashboardWidget` to reflect healed metadata.
* **Eliminated Profile / Artist / Artwork Tap Lag**: Removed `PowerampStaggeredEntrance` animation storms from `ArtistDetailPage`, added sanitized/downscaled thumbnail decoding (`cacheWidth` 420/720) with `RepaintBoundary`, removed orphaned `Hero` tags, double clips, and card shadows, and memoized `_libraryMatches`. Moved `_detailStack` into a `ValueNotifier` overlay (`Positioned.fill` + `IgnorePointer` + `AnimatedSwitcher`), deferred `openArtist` post-frame after `Navigator.pop`, skipped redundant account refresh on unchanged sheet close, set `opaque: true` on `slideFromRightRoute`, removed nested full-screen `Opacity` `saveLayer`s in `MusicAmbientBackdrop`, gated `_visualizerAnim.repeat()` to visualizer mode, isolated spectrogram/waveform in `RepaintBoundary`, cached `Paint`/`Path`/shader/`TextPainter` objects, replaced `ShaderMask` and blurred shadows in `LyricsSyncViewer` with gradient scrims, capped `_extractedCoverCache` at 120 LRU entries, and removed sync `File.existsSync()` from `MusicCoverArt.build`.

### Tests
* Added Go unit tests in `innertube_browse_test.go`, `recommendations_test.go`, and `stream_cache_test.go` covering wrapper unwrapping, `RD` fallback, dedupe guards, bounded `&range=` chunking, byte-0 rejection, and bridge `UserAgent` preservation (`go test ./internal/music/...`, `-race`, `go vet`, and `go build` pass).
* Expanded `client/test/direct_youtube_resolver_test.dart` and `client/test/automix_planner_test.dart` (31/31 unit tests passing), and added `client/test/playback_controller_radio_test.dart` (`dart analyze`: 0 errors, 0 warnings across all 25 touched Dart files).

---

## LifeOS v2.2.9-i (Build #114)

### Poweramp-Accurate Equalizer Response (Removed Hidden Volume Ducking)
* **Fixed Bass & Treble Lowering Overall Volume**: Removed the forced `maxPositiveBoost` input-gain pullback and `<= 0 dBFS` clamp in `AndroidDspBridge.kt` and the legacy `_mappedAndroidGains()` fallback in `audio_dsp_service.dart`. Raising Bass, Treble, or EQ bands now delivers true audible boosts at full loudness, matching Poweramp; input gain pullback only activates when the user explicitly turns on the **Auto Preamp** toggle.
* **Poweramp-Style Musical Bass & Treble Tone Shelves**: Shaped Bass (`up to +10.5 dB` across `31.25 Hz`, `62.5 Hz` full, `125 Hz` `62%`, `250 Hz` `20%`) and Treble (`up to +10.5 dB` across `4 kHz` `25%`, `8 kHz` `72%`, `16 kHz` full) inside floating-point `DynamicsProcessing` PreEQ with widened `-15..+15 dB` band range so Tone shelves stack naturally on top of EQ presets without squashing flat or introducing Q15 `BassBoost` crackle.
* **Transparent Poweramp Peak Limiter & Fuller StereoX**: Tuned the stereo `DynamicsProcessing.Limiter` to `-0.5 dBFS`, `6:1`, `4ms` attack, `100ms` release (keeping full song loudness while cleanly catching peaks right before digital `0 dBFS`). Raised the gentle `Virtualizer` StereoX cap from `45%` to `65%` while keeping `VARIANT_FAVOR_TIME_RESOLUTION` and avoiding `forceVirtualizationMode(AUTO)` to prevent Xiaomi/HyperOS static.

---

## LifeOS v2.2.9-h (Build #113)

### Android Equalizer Static & Distortion Fix
* **Switched `DynamicsProcessing` to Low-Latency Time-Domain Mode**: Replaced `VARIANT_FAVOR_FREQUENCY_RESOLUTION` (FFT overlap-add mode, known to produce crackling/static on Xiaomi/MIUI/HyperOS audio HALs) with `VARIANT_FAVOR_TIME_RESOLUTION` in `client/android/app/src/main/kotlin/com/lifeos/app/lifeos_client/AndroidDspBridge.kt`.
* **Eliminated Double Sub-Bass Clipping**: Removed legacy Q15 integer `BassBoost` whenever `DynamicsProcessing` is active (handling Tone Bass purely in floating-point inside the 10-band PreEQ up to `+5.0 dB` instead of stacking `+6.5 dB` PreEQ + `65%` Q15 `BassBoost`).
* **Automatic Peak Headroom Compensation & Gentle Limiter**: Pulled `DynamicsProcessing` input gain down automatically by the peak positive EQ boost (clamped `<= 0 dBFS`) and clamped individual band gains to `-12..+12 dB`. Softened the stereo peak limiter from harsh `10:1` (`2ms` attack, `60ms` release) to transparent `4:1` (`8ms` attack, `120ms` release, `-1.0 dBFS`). Applied the same peak headroom compensation to the legacy 5-band `AndroidEqualizer` fallback (`_mappedAndroidGains`).
* **Eliminated Redundant Effect Mutations & Spatializer Static**: Cached last-applied band gains, input gain, limiter state, PostEQ state, and Virtualizer state in `SessionEffects` so slider updates modify only changed bands via `setPreEqBandAllChannelsTo` instead of rewriting the full effect pipeline on every tick. Removed `forceVirtualizationMode(VIRTUALIZATION_MODE_AUTO)` (which could force a distorting speaker spatializer on Xiaomi devices) and capped `Virtualizer` strength gently at `45%`. Kept `PostEQ` isolator disabled outside active Automix blends.
* **Fixed Legacy `AndroidEqualizer` Startup Race**: Added `_androidSessionResolved` in `client/lib/core/audio_dsp_service.dart` so the legacy 5-band `AndroidEqualizer` stays bypassed during startup until `attachAndroidSession` confirms whether `DynamicsProcessing` is active, preventing double-EQ static on initial track loads.

---

## LifeOS v2.2.9-g (Build #112)

### Direct Mobile YouTube Streaming Fix (Chunked Loopback Proxy & visitorData)
* **Bypassed 50x YouTube `NO_RANGE` Throttling via `DirectChunkedStreamProxy`**: Added a loopback HTTP proxy (`127.0.0.1:<ephemeral>`, `client/lib/core/music_playback/direct_chunked_stream_proxy*.dart`) that translates ExoPlayer/mpv open-ended and ranged requests into bounded `512 KB` `Range: bytes=start-end` requests against `googlevideo.com`. Live benchmarks showed `NO_RANGE` throttled to ~255 kbps (`16.3s` per 512 KB, causing `15s` timeouts), whereas `512 KB` chunked `Range` streamed a full `3.43 MB` track in `2.27s` (`12.11 Mbps`).
* **Added `visitorData` & Client-ID Headers to `DirectYouTubeStreamResolver`**: Fetched and cached fresh `visitorData` from `https://www.youtube.com/sw.js_data` (30-minute TTL, singleflight) and attached `X-Goog-Visitor-Id`, `X-YouTube-Client-Name`, `X-YouTube-Client-Version`, and `context.client.visitorData` on every InnerTube `/player` request, unblocking bot-gated music videos (such as `p2xJOQIdIFM`) from `LOGIN_REQUIRED` to `status=OK`. Captured `contentLength` and `mimeType`, and raised cellular-friendly timeouts (`perClientTimeout=4s`, `probeTimeout=3s`).
* **Restored Exact 3-Step Streaming Order**: Updated `PlaybackController._playAt` and `_preloadStandbyHybrid` to check the server cache/vault first (`1500ms` mobile-friendly timeout), stream uncached YouTube tracks directly to the device through `DirectChunkedStreamProxy`, trigger background server caching (`prefetch=1`) once playback starts (when Data Saver is off), and fall back cleanly to the server live proxy (`22s` warm-up, `20s` load) only if direct extraction or playback is blocked (`403`/PoToken).
* **Prevented Wedged ExoPlayer After Timeouts**: Updated `PlaybackEngine.setUrl` to await a bounded `1200ms` `stop()` on failure/timeout and automatically recreate the deck `AudioPlayer` instance (re-binding Android audio session and DSP) if `stop()` hangs, fixing silent subsequent track taps after failed loads. Bounded `playbackEngine.stop()` to `1500ms` in `_handlePlaybackFailure`.
* **Honest Source Badges & Timeout Labels**: Updated `_shortErrorReason` to distinguish `Timed out (direct)` vs `Timed out (server)` and updated the Now Playing badge to show `LOCAL VAULT`, `DIRECT YT`, `SERVER CACHE`, `SERVER VAULT`, or `SERVER PROXY`.

### Tests
* Extended `client/test/direct_youtube_resolver_test.dart` with `visitorData` + `X-Goog-Visitor-Id` + `X-YouTube-Client-Name` header checks, `contentLength`/`mimeType` parsing, and an end-to-end `DirectChunkedStreamProxy` test verifying both open-ended `GET` and `206` partial range streaming using bounded upstream `Range` chunks.

---

## LifeOS v2.2.9-f (Build #111)

### Direct-First YouTube Music Streaming & Automatic Metadata Healing
* **Direct Device-IP Streaming First (No More 1-2 Minute Road Stalls)**: Reordered `PlaybackController._playAt` and `_preloadStandbyHybrid` so YouTube video IDs resolve directly on the device via InnerTube (`DirectYouTubeStreamResolver`) before querying the home server disk cache or `yt-dlp`. Bounded fallback server warm-up and proxy load timeouts from `28s` (with double retries) down to a single `14s` fallback attempt so away-from-LAN playback never hangs for 1-2 minutes.
* **Updated InnerTube Client Wave & UTF-8 Decoding**: Dropped broken/bot-blocked `VISIONOS` from the primary wave, promoted `IOS` (`20.10.4`) and `ANDROID` (`20.10.38`) to primary with `ANDROID_VR` (`1.61.48`) and `IOS` (`21.03.3`) as fallback, increased range probe to `bytes=0-1023`, and decoded `/player` responses as explicit UTF-8 bytes so Greek and non-ASCII track titles never break when `charset=utf-8` is omitted.
* **Eliminated `Track <id>` / `Unknown Artist` Placeholders**: Extracted and cached `videoDetails` (`title`, `author` with `" - Topic"` stripped, `lengthSeconds`, highest-resolution thumbnail) inside `DirectYouTubeStreamResolver` even when audio stream probing falls back. Added `_applyMetadataHeal` / `_healPlaceholderMetadata` in `PlaybackController` (plus startup healing for restored preferences) and guarded `MusicRepository.rememberTrack` so placeholder labels never overwrite real cached titles or artists.

### Dynamic LifeOS Theme Matching & Top-Left Profile Header
* **Removed Red YouTube Music Logo; Moved Profile Top-Left**: Updated `_buildYtmTopBar` in `music_dashboard_widget.dart` to remove the red YouTube Music play-circle badge and place the circular Profile/Account button (with live green/orange connection dot) on the top-left, keeping page titles next to it and `Search` + `More` on the top-right.
* **Dynamic `AppSkin` Theming Across Music Module**: Replaced hardcoded dark canvas/surface colors (`0xFF030303`, `0xFF0F0F0F`, `0xFF212121`, `0xFFAAAAAA`, static `Colors.white`/`Colors.black`) with active `AppSkin` tokens (`skin.bg0`, `skin.bg1`, `skin.bg2`, `skin.fg`, `skin.textMuted`, `skin.accent`, `skin.accentContrast`) across `MusicDashboardWidget`, `PowerampBottomNavBar`, `MusicMiniPlayer`, `FeedHomeSliver`, `PowerampSearchView`, `PowerampNowPlayingSheet`, and `OfflineTracksSliver`.

### Smart Folder & Metadata Categorization for Offline & Device Music
* **New Pure-Dart `LocalLibraryOrganizer`**: Added `client/lib/core/music_playback/local_library_organizer.dart` to normalize filenames/tags (`<unknown>`, ` - Topic`, `Artist - Title`, YouTube ID suffixes), extract meaningful relative folder hierarchies (Android `/storage/emulated/0/...`, SD cards, Windows paths, and `app_flutter/music_offline` mapped to `Offline Downloads`), and classify genres by priority: explicit OS/ID3 genre tag -> folder name -> title/artist/album cues & Greek Unicode script detection.
* **Folders / Artists / Albums / Genres Views**: Upgraded both `OfflineTracksSliver` and `PhoneSongsSliver` with segmented view pills (`All`, `Folders`, `Artists`, `Albums`, `Genres`), drill-down headers with `Back` + `Play All`, and folder/artist subtitles. Merged normalized offline downloads and device `SongModel` tracks (honoring `SongModel.genre`) into the Library `Artists` and `Genres` tabs, and delegated `MusicDashboardWidget.classifyTrackGenre` to `LocalLibraryOrganizer`.

### Tests & CI Fix
* **Fixed `SQLITE_BUSY` Race in Daemon Music DB**: Passed `?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)` in the `modernc.org/sqlite` DSN in `backend/host-daemon/internal/music/db.go` so every pooled connection inherits `busy_timeout = 5000`, resolving the concurrent `CancelDownload` / `processNextDownload` lock error in `TestDownloadQueueCancellationWhileRunning`. Added `TestInitDBBusyTimeoutAppliesToEveryConnection` in `backend/host-daemon/internal/music/queue_test.go`.
* **Fixed `v2.2.9-e` CI Unit Test Failure**: Updated `client/test/poweramp_dsp_and_metadata_test.dart` to assert the real `aecho=` and `lowpass=` reverb chain instead of the removed `freeverb=` filter.
* Updated `client/test/direct_youtube_resolver_test.dart` for `IOS`/`ANDROID` primary wave, `bytes=0-1023` probing, UTF-8 Greek `videoDetails` retention, and placeholder detection helpers.
* Added `client/test/local_library_organizer_test.dart` covering folder parsing, tag/filename normalization, genre priority, and multi-axis grouping.

---

## LifeOS v2.2.9-e (Build #110)

### Native Android Hardware DSP Engine (3D Virtualizer, 10-Band EQ, Limiter, BassBoost)
* **Fixed Non-Functional Spatial 3D & Limiter on Android**: Previously Android only attached a basic 5-band `AndroidEqualizer`, leaving Spatial 3D, Dynamic Limiter, and Reverb inactive on phones. Added `AndroidDspBridge.kt` (`com.lifeos.app/audio_dsp`, registered in `MainActivity.kt`) attaching directly to each ExoPlayer deck's real `audioSessionId` via `androidAudioSessionIdStream`.
* **API 28+ `DynamicsProcessing` Pipeline**: Added native stereo `DynamicsProcessing` with preamp input gain, true 10-band ISO PreEQ (`31.25 Hz` to `16 kHz`), independent 3-band PostEQ DJ Isolator (`<=250 Hz` / `<=3.2 kHz` / `<=20 kHz`) cutting down to `-30 dB` for clean Automix bass-swaps without touching saved user EQ, and a linked stereo brickwall Limiter (`-1.5 dBFS`, `10:1`, `2ms` attack, `60ms` release). Legacy 5-band `AndroidEqualizer` is automatically bypassed whenever `DynamicsProcessing` is active to prevent double-EQ.
* **True Hardware `Virtualizer` & `BassBoost`**: Wired Android `Virtualizer` (`0..1000` strength scaled from the Spatial 3D knob with `VIRTUALIZATION_MODE_AUTO`) and hardware `BassBoost` synced with the Tone Bass knob, with automatic fallback on API 26-27 or vendor-restricted devices.
* **Fixed Broken Desktop `mpv` Reverb**: Replaced the nonexistent libavfilter `freeverb` filter in `AudioDspService` with a real 4-tap prime-delay `aecho` room reflection network plus damped `lowpass` filter, and added subtle micro-delay widening to `stereotools`.

### Mathematical DJ Automix & Harmonic Key Detection
* **Temperley / Goertzel Camelot Key Detection**: Upgraded `backend/host-daemon/internal/music/automix_analyzer.go` (`automixAnalyzerVersion = 2`) with a Hann-windowed 36-note Goertzel chromagram (C3-B5) correlated against all 24 Temperley major/minor key profiles and mapped onto the Camelot Wheel (`1A..12A`, `1B..12B`).
* **Continuous Equal-Power & 3-Band Isolator Math**: Added `AutomixCurves` (`client/lib/core/music_playback/automix_planner.dart`) implementing constant-power raised-cosine S-curve fading (`gOut^2 + gIn^2 = 1`), continuous logistic sigmoid bass-swap (`-26 dB..0 dB` centered at `t = 0.50`), Gaussian mid-range pocket dip (`-3.8 dB`), smooth high-band sweep, and logarithmic high-pass filter sweeps (`40->680 Hz` out, `420->28 Hz` in). Added Camelot compatibility scoring (tightening blends on key clashes), geometric-mean BPM meeting point (`sqrt(bpm1*bpm2)`), and bidirectional LUFS gain matching.
* **Crossfade Reliability Fixes**: Fixed premature `_isCrossfadingTrack = false` reset 50ms into blends inside `PlaybackController`, upgraded manual Quick DJ Skip to a planned `2.2s` bass-swap, added continuous `100ms` isolator updates in `PlaybackEngine`, and added `PlaybackController.mixNextNow()` to trigger a full Deck A -> Deck B blend on demand.

### Live Hardware FX Status & Dual-Deck DJ Mixer Monitor
* **Honest Live Telemetry UI**: Added a Live FX status banner at the top of the Spatial tab displaying the active engine (`DynamicsProcessing 10-Band` / `mpv lavfi 10-Band`), real Android `audioSessionId`s, and live pills for `10-Band EQ`, `3D %`, `Limiter`, `Bass %`, and `Reverb` plus any hardware error note.
* **Dual-Deck Isolator Visualizer & DJ Test Button**: Added a live crossfader balance bar, `LOW`/`MID`/`HI` isolator attenuation bars for both outgoing and incoming decks, active BPM/Camelot plan badge, and a one-tap **Mix Next Track Now (DJ Test)** button inside the Automix card.

### Tests
* Added `TestEstimateCamelotKey` in `backend/host-daemon/internal/music/automix_analyzer_test.go` (verifying C Major `8B` and A Minor `8A`).
* Added `client/test/automix_curves_test.dart` covering constant-power energy invariance, sigmoid bass-swap, Gaussian mid dip, monotonic log HPF sweeps, Camelot Wheel scoring, geometric-mean BPM sync, and bidirectional LUFS compensation.

---

## LifeOS v2.2.9-d (Build #109)

### YouTube Music Header, Logo & Integrated Equalizer
* **Removed Double Top Status-Bar Gap**: Changed `SafeArea` on Home, Explore, Library, Search overlay, and Equalizer inside `music_dashboard_widget.dart` to `top: false, bottom: false` because `CompactHubTabBar` already reserves the top status-bar inset, removing the blank band above the YouTube Music header.
* **Consistent Top-Left YouTube Music Logo & Balanced Header**: Displayed the red YouTube Music play-circle badge top-left across all tabs (`Music`, `Explore`, `Library`, `Equalizer`) with tighter vertical padding (`fromLTRB(16, 6, 8, 6)`) balanced against the Search, Google Account status, and More buttons on the right.
* **Integrated Full Poweramp-Quality Equalizer**: Kept the full 10-band EQ (`PowerampEqualizerModal` with Preamp, Auto Preamp, Limiter, Presets, Tone/Bass/Treble, and Spatial 3D) natively inside the `EQ` tab right underneath the unified YouTube Music top bar.

### Personalized YouTube Music Home Recommendations
* **Live `FEmusic_home` Shelf Endpoint**: Added `GET /api/v1/music/ytm/home` (`HandleYtmHome` in `backend/host-daemon/internal/music/ytm_sync.go`, wired in `router.go`) with 15-minute caching, `?refresh=1`, automatic cache invalidation on connect/disconnect/full sync, and parsing for both `musicResponsiveListItemRenderer` and `musicTwoRowItemRenderer` recommendation shelves.
* **Client Home Feed Wiring**: Added `YtmHomeShelf`, `ytmHomeShelves` `ValueNotifier`, and `loadYtmHome()` in `music_repository.dart` (triggered on initial load, refresh, and account sync), and updated `FeedHomeSliver` to display personalized YouTube Music shelves directly on Home.

### Playlist Contents, Playback Reliability, Search & Cover Art Fixes
* **Resilient Playlist Track Loading & Error UI**: Migrated all remaining `music_tracks` columns in `backend/host-daemon/internal/music/db.go`, updated `HandleGetPlaylistTracks` (`handlers_playlist.go`) to use nullable SQL scans, log errors, fall back to core columns on older schemas, and fill missing `hqdefault.jpg` thumbnails. Added `getPlaylistTracksStrict` in `music_repository.dart`, header cover art display, and a Retry error state in `PlaylistDetailSheet` so failed requests never falsely report empty playlists.
* **First-Tap Music Playback Recovery**: Updated `_warmStreamForPlayback` (`client/lib/core/music_playback/playback_controller.dart`) to send `&prefetch=1` when not in Data Saver mode and raised the client resolve/proxy timeout from `20s`/`25s` to `28s` to match the backend `yt-dlp` bound, with an automatic `700ms` backoff + forced re-resolve retry on transient cold-start proxy failures.
* **Fixed Stretched & Mixed-Up Cover Art**: Removed square `cacheHeight` overrides (keeping `cacheWidth` only) across `MusicCoverArt`, `MusicSearchBar`, `PowerampSearchView`, `PowerampQueueSheet`, `PowerampNowPlayingSheet`, `AlbumDetailPage`, `DownloadQueueSheet`, `DownloadQualityDialog`, and `YoutubeClientDashboard` so 16:9 and 4:3 thumbnails keep their natural aspect ratio. Added explicit `ValueKey`s, `gaplessPlayback: false`, unconditional `ClipRect` cropping for letterboxed YouTube thumbnails, and per-item `trackId`/`filePath` props across `TrackThumbnail`, `OfflineTracksSliver`, `ArtistsSliver`, `PlaylistDetailSheet`, `FeedHomeSliver`, and Library playlist rows.
* **Artist & Album Search Navigation**: Fixed local Artist and Album rows in `PowerampSearchView` to open `MusicNavigation.openArtist` / `MusicNavigation.openAlbum` instead of starting playback of the first track.

### Tests
* Added `TestYtmHomeAndPlaylistTracks` in `backend/host-daemon/internal/music/ytm_sync_test.go` covering `FEmusic_home` shelf extraction (both renderer types), caching/`?refresh=1`, and resilient `HandleGetPlaylistTracks` handling for empty/NULL metadata and missing `music_tracks` rows.

---

## LifeOS v2.2.9-c (Build #108)

### YouTube Music 1:1 Interface Redesign
* **Home-First 4-Tab Navigation**: Replaced the Poweramp colorful-circle library hub with a labeled YouTube Music bottom navigation bar (`Home`, `Explore`, `Library`, `EQ`) in `poweramp_bottom_nav_bar.dart` and `music_dashboard_widget.dart`. Added a shared top bar with the red YouTube Music logo badge, Search trigger (opening a full-screen overlay keeping mini player and navigation live), Google Account avatar with live connection dot, and overflow menu (`Settings`, `Equalizer & Automix`, `Listening stats`, `Downloads`, `Release notes`).
* **Redesigned Explore, Library, Search, Mini Player & Now Playing**: Added an Explore page with quick shortcuts (`History`, `Mixes`, `Offline`), colored-accent `Moods & genres` tiles, and `Mixes for you`. Rebuilt Library with translucent filter chips (`Playlists`, `Songs`, `Likes`, `History`, `Artists`, `Offline`, `Phone`, `Genres`, `Mixes`) and clean playlist artwork rows. Flattened `MusicMiniPlayer` into an edge-to-edge dark bar with square artwork, inline `HeartButton`, play/pause, and a flush `2px` bottom progress line. Simplified `PowerampSearchView` (adding back navigation and removing boxed `YTM ONLINE` badges) and redesigned mobile `PowerampNowPlayingSheet` with header `Song`/`Lyrics`/`Spectrum` toggle, crisp square artwork (`10px` radius), left-aligned title/artist, horizontal action chips (`Like`, `Save`, `Radio`, `Download`, `EQ`), white circular play/pause button, and `UP NEXT`/`LYRICS`/`SPECTRUM` footer. Restyled `FeedHomeSliver` mood chips and flattened the Artist Radio shelf.

### Track Metadata Backfill & History Polish
* **Automatic Orphan Track Metadata Healing**: Added `backfillMissingTrackMetadata` (`backend/host-daemon/internal/music/ytm_sync.go`) triggered 15 seconds after daemon startup to resolve missing, empty, or placeholder `Track <id>` rows across `listening_history`, `liked_songs`, and `playlist_tracks` via InnerTube `/player` `videoDetails`. Added defensive `album`, `yt_dlp_id`, and `added_at` migrations in `db.go`, logged SQL errors in `upsertSyncedTrackMetadata` with a minimal-column fallback insert, and added `https://i.ytimg.com/vi/<id>/hqdefault.jpg` fallback thumbnails.
* **Persistent Metadata on Play & Larger History Window**: Updated `HandleRecordHistory` (`handlers_history.go`) and `MusicRepository.recordListening` to upsert track metadata when recording plays. Raised default history limits from `200` to `500` in both backend and client (`loadHistory`, `getListeningHistory`), added `HistorySliver.isPlaceholderTrack` filtering on Home shelves when enough titled tracks exist, and note that Google's live `FEmusic_history` feed returns at most 30 recent tracks (use Google Takeout `watch-history.json` import for full archive history).

### YouTube Video Playback Stability & Free Testing Mode
* **Authenticated `yt-dlp` Cookie Support & Bridge Resilience**: Added `writeTempNetscapeCookies` (`backend/host-daemon/internal/youtube/bridge.go`) writing `0600` temp cookie files cleaned up via `defer os.Remove`, passing `--cookies` to `yt-dlp` in VOD and live HLS resolvers with one cookieless fallback on error. Added a 45s `bridgeCooldown` in `ensureBridge()` when `newpipe-bridge` is unavailable, `defer recover()` JSON 500 handlers in `handleStreams` and `handleStream` (`router.go`), and a 1x retry on transient closed-socket errors in `YoutubeRepository.streams`.
* **Removed Countdown Timer & Points UI**: Removed `ActiveSessionTimerOverlay`, the points balance badge, and `sessionStart`/`sessionStop` deduction snackbars from `YoutubeClientDashboard` for unrestricted YouTube testing.

### Tests
* Added `TestYtmBackfillMissingTrackMetadata` in `backend/host-daemon/internal/music/ytm_sync_test.go` and `TestWriteTempNetscapeCookiesAndBridgeCooldown` in `backend/host-daemon/internal/youtube/google_account_test.go`.

---

## LifeOS v2.2.9-b (Build #107)

### YouTube Music History & Full Account Integration
* **Durable Sync Counters (`History` No Longer Resets to 0)**: Added `refreshYtmStatsFromDB` (`backend/host-daemon/internal/music/ytm_sync.go`) called in both `RunYtmFullSync` and `getYtmSyncStatus` so `Playlists`, `Likes`, `History` (`ytm_sync` + `ytm_takeout`), and `Artists` always reflect live SQLite totals instead of overwriting `History` back to `0` after `INSERT OR IGNORE` on re-syncs.
* **Reactive History & Subscribed Artists in `MusicRepository`**: Added `listeningHistory` and `ytmArtists` `ValueNotifier`s with `loadHistory()` and `loadYtmArtists()` wired into both `load()` and `triggerYtmSync()`, plus track metadata caching from history entries.
* **New Listening History View & Subscribed Artists in Library**: Added `HistorySliver` (`client/lib/presentation/widgets/media_hub/music_library/tabs/history_sliver.dart`) wired into the Music Library hub and tabs (`History`, tab 9), and merged synced YouTube Music subscribed artists into `ArtistsSliver` (`Library -> Artists`) with combined live artist counts and tap-to-open artist pages.
* **Account-Personalized Music Home Feed (`FeedHomeSliver`)**: Wired `FeedHomeSliver` to listen live to `likedTracks`, `playlists`, `listeningHistory`, and `ytmArtists`. Added **Your playlists** (opens `PlaylistDetailSheet` from both Library Feed and Search Home) and **Subscribed artists** carousels, prioritized synced history and likes in Speed Dial, Quick Picks, and Listen Again, and suppressed generic `"top hits music"` live search on the `All` mood whenever account data is present.
* **Tests**: Added re-sync durable stats assertions in `TestYtmConnectPullAndPushSync` (`ytm_sync_test.go`).

---

## LifeOS v2.2.9-a (Build #106)

### YouTube Music & YouTube Account Sync Fixes
* **Liked Music Sync (`VLLM`)**: Updated `pullYtmLikedSongs` (`backend/host-daemon/internal/music/ytm_sync.go`) to fetch `VLLM` (YouTube Music's real Liked Music playlist browseId) instead of `FEmusic_liked_videos`, which now returns an empty `"No songs yet"` placeholder. Retained fallback to `FEmusic_liked_videos` if `VLLM` returns empty or errors.
* **Playlist & Subscribed Artist Pagination**: Added `nextContinuationData` pagination via `fetchYtmPlaylistSummaries` (up to 6 pages) and `fetchYtmLibraryArtists` (up to 8 pages) so accounts with more than one page of playlists or subscribed artists sync completely instead of truncating at page 0.
* **YouTube `WEB` Feed Parsing (`lockupViewModel`)**: Added `parseYTLockupViewModel` to `extractYTFeedItems` (`backend/host-daemon/internal/youtube/google_account.go`) supporting YouTube's newer `lockupViewModel` format used across Home (`FEwhat_to_watch`), Subscriptions (`FEsubscriptions`), History (`FEhistory`), and Liked (`VLLL`), including 1-row and 2-row metadata layouts, thumbnails, `UC*` channel IDs, durations, and `LIVE` badges.
* **Automatic Initial Sync on Connect & Startup**: Updated `YtmSyncSheet._connect` (`client/lib/presentation/widgets/media_hub/music_library/components/ytm_sync_sheet.dart`) to immediately run `triggerYtmSync()` after verifying/saving session cookies and show the synced artists count in the status banner. Added a one-shot 15s startup check in `StartYtmSyncWorker` to pull immediately when connected with `ytm_last_sync_at` unset instead of waiting 30 minutes.
* **Tests**: Updated `ytm_sync_test.go` to cover `VLLM` liked sync, `FEmusic_liked_videos` fallback, and continuation pagination for playlists/artists; added `TestExtractYTFeedItemsLockupViewModel` in `google_account_test.go`.

---

## LifeOS v2.2.8 (Build #105)

### YouTube Video Playback Fixes
* **Native Windows Video Playback (`media_kit`)**: Replaced `media_kit_libs_windows_audio` with `media_kit_libs_windows_video` (`1.0.11`) and added `media_kit_video` (`2.0.1`) so Windows desktop plays MP4 (H.264, VP9, AV1), WebM, MKV, and live HLS (`.m3u8`) natively via a single `libmpv-2.dll`, while Android/iOS/Web continue using native `video_player` with zero extra APK size.
* **Cross-Platform Playback Adapter**: Added `YoutubePlaybackAdapter` (`MediaKitYoutubePlaybackAdapter` on desktop, `VideoPlayerYoutubePlaybackAdapter` on mobile/web) unifying position, duration, buffer, volume, speed, looping, and error reporting.
* **H.264/AAC Preference & Stream Diagnostics**: Updated `backend/host-daemon/internal/youtube/bridge.go` to honor `YTDLP_PATH`, prefer H.264/AAC progressive MP4 (`avc1`), and aggregate `bridge`/`yt-dlp`/`hls` error details including stderr summaries. Added `writeJSONError` in `router.go` and an `error` field on `YoutubeStreamMeta` so playback failures surface the real reason with Retry and Open on YouTube actions instead of failing silently.

### ReVanced-Style Playback Controls
* **Interactive Gesture Overlay**: Added `RevancedVideoControls` with double-tap left/right seeking (`-10s`/`+10s`, cumulative on rapid taps) with ripple badge, long-press `2x` temporary speed boost with top indicator pill, vertical brightness scrim swipe (left half, cross-platform `0.15-1.0`) and volume swipe (right half, `0-100%`) with side-aware vertical HUD bars, and horizontal swipe-to-seek with floating `mm:ss (+-s)` preview chip.
* **Full Player Chrome & Keyboard Shortcuts**: Added screen lock mode (`Tap to unlock`), playback speed picker (`0.25x-2x`), loop toggle, buffered YouTube-red seekbar, clickable elapsed/remaining timer, `Fit`/`Fill` aspect toggle, fullscreen/orientation toggle with cleanup on dispose, compact mobile overflow menu, playlist Previous/Next navigation with auto-advance, and desktop keyboard shortcuts (`Space`/`K`, Left/Right `+-5s`, `J`/`L` `+-10s`, Up/Down volume, `M`, `F`, `<`/`>` speed, `Esc`).
* **Tests**: Added `TestYouTubeStreamsReturnsJSONDiagnosticOnFailure` in `google_account_test.go`, expanded `youtube_models_test.dart`, and added `client/test/youtube_revanced_controls_test.dart`.

---

## LifeOS v2.2.8-b (Build #104)

### Hybrid Smart Automix & Audio Playback
* **Hybrid Server/Client Smart Automix**: Added pure-Go DSP analyzer (`track_audio_features`, `ffmpeg` 8 kHz mono PCM pipe with graceful degrade when absent) computing 50ms RMS envelope, silence lead/tail trim, 500ms-smoothed outro energy cliff, BPM/confidence/beat phase, and loudness. Added pure-Dart `AutomixPlanner` with <= 8% BPM compatibility gate (including 2:1 half/double-time), `introCueMs` and `beatPhaseMs` snapping, and loudness gain matching (`incomingGainFactor`).
* **Per-Deck Android Bass-Swap & Dual-Deck Stability**: Wired per-deck `AndroidEqualizer` bass-swap offsets on Android alongside Desktop `mpv` lavfi filters in the 0.45-0.55 crossover window, added pitch-preserving `setSpeed()` tempo ramp with guaranteed `1.0x` reset, `Timer.periodic` re-entrancy guard, stall guard recovery, and a live `AutomixPlan` badge pill while crossfading.
* **Data Saver, Metadata Accuracy & Stream Stability**: Added Data Saver mode (`itag 250/249/139`, `maxSize` thumbnail scaling across 6 remaining raw `Image.network` sites, `lookaheadWindow = 1`, `precacheTrack` no-op guard), fixed `_warmStreamForPlayback(forceFetchUrl: true)` signed proxy fallback, fixed metadata race/cover-overwrite issues while preserving `maxresdefault` covers, added compilation filtering and `metadata_only=1` fast path, added backend JSON error extraction in `ApiClient`, and stopped auto-skip on user-tapped tracks.

### Unified Google Account (YouTube & YouTube Music)
* **Single Encrypted Session Store**: Shared AES-256-GCM encrypted Google session cookies and `SAPISIDHASH` signer across both YouTube Music and YouTube (`GetGoogleAccountSession`, `BuildSAPISIDHash`, `MarkGoogleAccountExpired`) via a unified `GoogleAccountSheet` accessible from LifeOS Settings, Music Settings, and the YouTube tab.
* **Bidirectional YouTube Music Sync**: Added pull sync (Liked Songs, Playlists with `ytm_set_video_id`, Listening History deduplicated by shelf section header, Subscribed Artists), safe unlike/playlist-track reconciliation, config-driven `ytm_local_user`, push outbox (Like/Unlike, Playlist Create/Rename/Add/Remove/Delete with `playlist_create` retry guard, History push via `videostatsPlaybackUrl`), reconnect outbox reset, `GET /api/v1/music/ytm/artists`, and streaming 64 MB Google Takeout `watch-history.json` import.
* **YouTube Feeds, Signed Stream Proxy & Fallbacks**: Added `GET /api/v1/youtube/{account-status,feed,subscriptions}`, InnerTube `WEB` search fallback, ID-scoped signed `/api/v1/youtube/stream` URLs (fixing 401 playback errors), HTTP `Range` (`206`) reverse-proxy with 1x retry on `403`/`410`, 20m stream cache, timeout-bounded (15s) `yt-dlp` VOD MP4 and live HLS fallbacks, and redirect/ID/path security hardening.

### Media Hub & Settings UI Enhancements
* **Full `AppSkin` Migration & Compact Headers**: Removed all remaining hardcoded `EverforestColors` and dark hex surfaces across `SettingsView`, `YoutubeClientDashboard`, `YoutubePlayerScreen`, `ActiveSessionTimerOverlay`, `MovieLibraryDashboard`, and `GalleryView`, applying `context.skin` and `LifeTokens`. Replaced redundant header bars with compact single-row controls, added YouTube feed tabs (`Home`, `Subscriptions`, `History`, `Watch Later`, `Liked`, `Downloads`), upgraded `YoutubePlayerScreen` with scrubbing/seek/retry controls, added `CHILD` lock handling on the Settings Google Account card, and replaced dead Gallery `search`/`more_vert` buttons with Refresh.

---

## LifeOS v2.2.7 (Build #103)

### Design System & WCAG 2.2 AA Accessibility
* **Centralized `LifeTokens` & Material 3 `ThemeData`**: Added `client/lib/theme/life_tokens.dart` (spacing grid, radii, touch targets, breakpoints, reduced-motion duration helper, and exact WCAG contrast ratio / foreground selection helpers) and upgraded `AppSkin.toThemeData()` to full Material 3 (`ColorScheme`, `TextTheme`, `cardTheme`, `bottomSheetTheme`, `popupMenuTheme`, `snackBarTheme`, `dividerTheme`, `listTileTheme`, `filledButtonTheme`, `outlinedButtonTheme`, `textButtonTheme`, `chipTheme`, `tabBarTheme`, `progressIndicatorTheme`) using luminance-verified `onPrimary`, `onSecondary`, and `onError` pairs.
* **13/13 Skins Pass WCAG 2.2 AA**: Calibrated hue-preserving foreground/muted colors for `everforest`, `catppuccin_latte`, `dracula`, `tokyo_night`, and `solarized_light` so all 13 built-in skins now achieve >= 4.5:1 contrast across `fg/bg0`, `textMuted/bg0`, `textMuted/bg1`, `onPrimary/primary`, and `onError/error`. Added an automated contrast regression test in `client/test/skin_theming_test.dart`.
* **Light/Dark Theme Compliance**: Replaced bare-surface hardcoded `Colors.white*`/`Colors.black*` literals with active `AppSkin` tokens across `FeedHomeSliver`, `HomeWidgetCustomizerSheet`, `PowerampMenuSheet`, `PowerampSettingsSheet`, and `MobileNavigationBar`.

### Bug Fixes, Branding & Performance
* **Music Skin Picker Contrast Bug**: Fixed candidate rows inside `PowerampSettingsSheet._showSkinPicker` rendering candidate `fg`/`textMuted` on `activeSkin.bg0` (which produced unreadable dark-on-dark or light-on-light rows across themes).
* **Removed Competitor Branding & Dead Settings**: Rebranded `PowerampMenuSheet` to `LIFEOS MUSIC`, replaced placeholder/no-op settings entries with working actions (`Look & Feel`, `Equalizer & Tone DSP`, `Spatial & Automix Transitions`, `Home Screen Widget`, `Lossless Sources & Integrations`, `About & Changelog`), and removed the fake `Feature Packages` button.
* **Zero-Blur Rendering & Navigation A11y**: Removed `BackdropFilter(sigma=12)` and legacy `OLEDTheme` from `MobileNavigationBar`, removed 5 live `MaskFilter.blur` passes from `now_playing_spectrogram.dart` and `waveform_seekbar.dart`, wired `Tooltip` and `Semantics` labels in `PowerampBottomNavBar`, and raised `24x24` icon hit targets in `ZenWorkspace` to `36x36`.

---

## LifeOS v2.2.6 (Build #102)

### Equalizer Performance & Jitter Fixes
* **Zero-Blur Rendering Pipeline**: Removed all `MaskFilter.blur` Gaussian shaders from `EqCurvePainter` and `KnobDialPainter` (previously 12+ blur passes per drag frame) and switched to crisp layered translucent strokes for silky 60/120 fps rendering.
* **Fine-Grained State Isolation**: Rewrote `PowerampEqualizerModal` and `PowerampToneReverbView` to update individual `ValueNotifier`s inside isolated `RepaintBoundary` widgets instead of calling `setState` across the entire screen on every drag pixel.
* **Throttled Native DSP & Serialized Android IPC**: Added `deferIo` throttling (~45ms trailing native updates, ~350ms debounced `SharedPreferences` persistence) and `flush()` on drag end/dispose in `AudioDspService`, plus serialized `AndroidEqualizer` IPC with delta skipping (`< 0.05 dB`) to stop audio stutter and platform-channel contention while dragging faders or dials.

### Equalizer Redesign & Studio Controls
* **Tactile Capsule Faders & Pinned Preamp**: Replaced cramped 10-column skinny sliders with a pinned `Preamp` capsule fader on the left and wide horizontally scrollable 10-band capsule faders (`44px+` touch columns, relative delta drag to prevent accidental jumps, center `0 dB` ticks, haptic zero-crossing ticks, and double-tap reset to `0.0 dB`).
* **Interactive Curve Sculpting & Viewport Sync**: Upgraded the frequency response card (`78px`, `+12 / 0 / -12 dB` grid, `AppSkin`-derived spectrum gradient, viewport highlight synced to horizontal scroll) with direct touch/drag Gaussian curve sculpting across neighboring bands.
* **Expanded DSP Controls & Custom Presets**: Renamed the header to `LIFEOS EQUALIZER`, tightened the top `EQ` / `Tone` / `Spatial` pill selector, added independent `EQ`, `Tone`, and `Limit` toggles, added `Auto-Preamp` clipping compensation (with live dB offset badge and preamp rail marker), added inline `Hz` precision fine-tune nudges (`-0.5` / `+0.5` / `0`), added `Bass`/`Treble` rotary dials with `+-5%` steppers, and added a preset picker bottom sheet with mini curve previews plus save/overwrite/delete support for custom user presets.
* **Compact Layout & `AppSkin` Compliance**: Eliminated hardcoded dark-only `Colors.white12`/`Colors.white24` borders and verified zero overflows across `EQ`, `Tone`, `Spatial`, and modal sheet modes on `360x620` viewports.

---

## LifeOS v2.2.5 (Build #101)

### Bug Fixes
* **Album Cover Art 404 Fix**: Guarded the `i.ytimg.com/vi/<id>/hqdefault.jpg` fallback in `extractThumbnailFromObj` (`backend/host-daemon/internal/music/innertube.go`) so it only applies to 11-character YouTube video IDs, preventing album/artist/playlist browse IDs (`MPREb_...`, `UC...`, `PL...`, `VL...`) hosted on `yt3.googleusercontent.com` from turning into broken 404 URLs in `Albums & Releases`.
* **Search Pill Double Border**: Explicitly disabled `enabledBorder`, `focusedBorder`, `disabledBorder`, `errorBorder`, and `focusedErrorBorder` on the `PowerampSearchView` `TextField` (`filled: false`) and matched the outer pill border to `skin.bg2` so the global `InputDecorationTheme` no longer renders a rectangular green box inside the pill.
* **Duplicate Top SafeArea Gap**: Set `top: false` on the `SafeArea` wrappers for the Equalizer and Search pages in `MusicDashboardWidget` since `CompactHubTabBar` already handles top status-bar insets.
* **Floating Playback Error SnackBar**: Switched the playback error `SnackBar` in `MusicDashboardWidget` to `SnackBarBehavior.floating` styled with `skin.bg1`/`skin.red`/`skin.accent` positioned above the mini player and bottom navigation bar instead of covering navigation.
* **Playback Auth & Race Hardening**: Removed the concurrent eager `p.play()` call before `_loadSource` finishes in `PlaybackEngine.setUrl`, updated `PlaybackEngine.headersForUrl` to fall back to the live `AuthService.instance.token`, surfaced `401` errors clearly as `Session expired (401)`, and added a 401 token refresh retry inside `PlaybackController._playAt`.

---

## LifeOS v2.2.4 (Build #100)

### Performance
* **Blazing-Fast Background-Isolate Delta Patcher**: Rewrote `DeltaPatcher.applyPatch` (`delta_patcher.dart`) to execute synchronously inside a background `Isolate` with flat `Uint8List` opcode parsing (`gzip.decode`), a 1 MB sliding `RandomAccessFile` read window, a 256 KB buffered writer/SHA-256 hasher, and 1%-throttled progress updates (max ~100 UI ticks instead of 361,255). Eliminated the redundant post-patch target SHA-256 re-hash in `OtaUpdateService` and aligned download/apply progress weighting (`0-75%` / `75-100%`). Benchmark on the real 42.8 MB `v2.2.2 -> v2.2.3` `arm64-v8a` APK dropped from 10+ minutes to ~3.3s bit-exact on the Dart VM (faster on ARM64 AOT).
* **Smaller, Less Fragmented `LDP1` Patches**: Increased `minCopyRun` from `16` to `64` in `backend/host-daemon/internal/delta/ldp.go`, cutting record count by ~4x (361,255 -> 91,289 on `v2.2.2 -> v2.2.3`) and shrinking patch size by ~832 KB (7.99 MB -> 7.16 MB).

### UI & Theme Improvements
* **Minimalist Single-Row Hub Navigation**: Added shared `CompactHubTabBar` (`44px` height, `SafeArea` top inset, hairline bottom divider) and replaced the tall double-row `AppBar + TabBar` headers across `MediaHubDashboard`, `FinanceHubDashboard`, `RpgHubDashboard`, `InfraHubDashboard`, and `KnowledgeHubDashboard` (now skin-reactive), reclaiming ~90-110px of vertical content space. Compacted `MovieLibraryDashboard` and `YoutubeClientDashboard` inner headers (`primary: false, toolbarHeight: 44`).
* **Full LifeOS Theme (`AppSkin`) Alignment in Music**: Replaced hardcoded `#0E1115`/`#15191F`/white surfaces across `MusicAmbientBackdrop`, `MusicMiniPlayer`, `PowerampBottomNavBar`, `MusicDashboardWidget`, `PowerampNowPlayingSheet`, and `FeedHomeSliver` with active `skin.bg0`, `skin.bg1`, `skin.bg2`, `skin.fg`, `skin.textMuted`, and `skin.accent` tokens. Made `PowerampBottomNavBar` opaque with safe-area bottom insets and compact spacing.

### Bug Fixes
* **Ambient Backdrop Square Artifact**: Fixed `MusicAmbientBackdrop` collapsing to a tiny 20x20 square in the center of `AnimatedSwitcher` by adding `Stack(fit: StackFit.expand)` in `layoutBuilder` and wrapping `FittedBox` in `SizedBox.expand`.
* **Library Bottom Row Overlap**: Compacted `Library` hub rows/header and increased bottom scroll clearance with safe-area insets so `Discover Feed` and `Queue` never hide behind the mini player or navigation bar.

---

## LifeOS v2.2.3 (Build #99)

### Bug Fixes
* **In-App Update Crash & Installer Hardening**: Removed unnecessary `FLAG_GRANT_WRITE_URI_PERMISSION` grants from `MainActivity.kt` (keeping read-only `FileProvider` grants, guarding `setReadable` and `grantUriPermission` per package, and returning explicit errors when no installer is available). Added double-tap and concurrent-download guards (`_isInstalling`, `isDownloading`) and `PlatformException` error messaging in `OtaUpdateService`, eliminated the redundant double `/latest` fetch in `SystemUpdatesWidget`, and surfaced download/install errors via `SnackBar` in `SystemUpdatesWidget`, `UpdateReadyBanner`, and `ReleaseNotesSheet`.
* **Session Persistence Across Updates & Token Expiry**: Hardened `PreferencesService` secure storage reads with an 8s timeout, retry, and load/dirty flags so slow or temporarily locked Android Keystore reads after an app update never wipe stored `authToken`/`refreshToken` values on subsequent preference saves. Added automatic, mutex-deduplicated JWT refresh on `401` across all `ApiClient` daemon methods (`ApiHttpException`) and kept the in-memory token synchronized in `AuthService.renewToken()`.

### Performance
* **Eliminated Heavy Full-Screen & Overlay Blur Shaders**: Removed `ImageFilter.blur(sigmaX: 46/52)` from `MusicAmbientBackdrop`, `BackdropFilter(sigmaX: 28, sigmaY: 28)` from `MusicMiniPlayer`, and `ImageFilter.blur(sigmaX: 20, sigmaY: 20)` from `AlbumDetailPage`, replacing artwork diffusion with tiny downscaled bilinear textures (`20x20` / `24x24px`) inside `RepaintBoundary` layers for smooth 60/120 fps mobile rendering.
* **Downscaled Artwork Decoding & Texture Caps**: Updated `MusicCoverArt` with DPR-scaled `cacheWidth`/`cacheHeight` (plus explicit `decodeSize` support), `FilterQuality.medium`, `gaplessPlayback: true`, and disabled shadow masks on small tiles (`size <= 64`). Capped `ArtistDetailPage` hero banner decoding at `cacheWidth: 720`.
* **Reduced Rebuilds & Layout Overhead in Music UI**: Separated `MusicAmbientBackdrop` into an isolated background layer in `MusicDashboardWidget`, memoized artist groups and shuffled mixes, wrapped horizontal carousels and the mini-player progress bar in `RepaintBoundary`, replaced `FeedHomeSliver`'s `shrinkWrap` `GridView` with a lightweight `Column` of `Row`s, skipped `PowerampStaggeredEntrance` animation controllers past index 5, moved `PowerampNowPlayingSheet` drag-to-dismiss onto a `ValueNotifier<double>` with a static child, and guarded `_onPlaybackChanged` against redundant `setState` calls.
* **Faster Delta Patch Application**: Reused the already-computed base APK SHA-256 inside `DeltaPatcher.applyPatch` (`knownBaseSha256`) so the installed split APK is hashed once instead of twice.

---

## LifeOS v2.2.2 (Build #98)

### Security
* **Music API Auth & Short-Lived HMAC Stream Signing**: Removed `/api/v1/music/stream/`, `/api/v1/music/ytstream/`, `/api/v1/music/resolve`, `/api/v1/music/lyrics`, and `/api/v1/music/search` from the anonymous public allowlist in `main.go`. `resolve`, `search`, and `lyrics` now always require a valid JWT session; `stream/` and `ytstream/` accept either a valid JWT session (Bearer header or `HttpOnly` cookie) or a track-scoped HMAC-SHA256 signature (max 6h TTL).
* **Input Validation, Rate Limiting, & IP Privacy**: Added `backend/host-daemon/internal/music/security.go` with strict media ID validation, cache path containment (`safeCacheFilePath`), HTTPS `googlevideo.com`-only redirect allowlisting, loopback-only proxy header trust for client IPs, and per-IP token-bucket rate limiting (`429` + `Retry-After: 2`). Removed `direct_url` from `/api/v1/music/resolve` responses to prevent leaking the server IP, escaped `videoID` in `stream_cache.go`, and guarded cache file deletion in `router.go`.
* **Wildcard CORS Removal**: Removed hardcoded `Access-Control-Allow-Origin: *`, `-Methods`, and `-Headers` overrides across `internal/music/` so `main.go`'s strict origin-allowlist `withCORS` middleware is enforced consistently across every music endpoint.
* **Strictly Scoped Client Bearer Headers**: Added `PlaybackEngine.headersForUrl` (`playback_engine_io.dart`) and updated offline downloads (`music_repository.dart`, `offline_music_download_*.dart`) so `Authorization: Bearer` headers are sent exclusively to the configured daemon's `/api/` routes and never leaked to external hosts such as `googlevideo.com` or `youtube.com`.

### Features & Improvements
* **Split-per-ABI Android APKs**: Switched `release.yml` to `flutter build apk --release --split-per-abi --no-pub` (`app-arm64-v8a-release.apk`, `app-armeabi-v7a-release.apk`, `app-x86_64-release.apk`), exposed `getDeviceAbi` and `getInstalledApkPath` in `MainActivity.kt`, and added per-ABI selection in both `internal/system/updates.go` and `OtaUpdateService`.
* **Self-Hosted Binary Delta Updater (`LDP1`)**: Added streaming Go delta engine and CLI (`backend/host-daemon/internal/delta/ldp.go`, `cmd/lifeos-delta`), daemon caching endpoints (`?asset=delta-manifest`, `?asset=delta&file=...`), pure-Dart streaming applier (`delta_patcher.dart`), and CI `delta-manifest.json` generation in `release.yml`. Devices verify base, patch, and reconstructed target SHA-256 checksums locally and fall back automatically to the full split APK on any mismatch or error.
* **Ambient Library Hub & Mini-Player Polish**: Added `MusicAmbientBackdrop` (soft blurred active artwork crossfade behind Library, EQ, Search, and Dock), redesigned the default Music landing view into a clean vertical `Library` category hub with colored circular icon badges, live counts, and `<- Library` breadcrumb navigation, made `PowerampBottomNavBar` translucent, and replaced the clipping mini-player slider with a clean inset progress bar supporting tap/drag seek.
* **Fluid Motion Upgrades**: Added `MusicMotionRoutes` (`nowPlayingRoute` rise+scale and `slideFromRightRoute`), live 1:1 vertical drag-to-dismiss with scale and dynamic corner rounding in `PowerampNowPlayingSheet`, a real scroll-linked `PageView.builder` cover carousel with scale/opacity depth synced to queue navigation, and right-edge slide transitions for Settings and Artist/Album detail overlays.
* **YouTube Music Home Feed**: Upgraded `FeedHomeSliver` with Mood/Activity chips, a 3x3 Speed Dial artwork grid, swipeable 4-row Quick Picks columns, Listen Again carousel, artwork-tinted Mixed For You cards (hiding empty mixes), Artist Radio spotlight, Forgotten Favorites, merged local/offline/phone track sources, and live per-mood YouTube Music discovery via `searchRich`.

### Bug Fixes
* **Keyboard Popup on Artist Navigation**: Added `MusicNavigation.dismissKeyboard()` before popping `PowerampNowPlayingSheet` (desktop and mobile) and in all artist/album navigation callbacks, and wrapped the dashboard `PageView` in `ExcludeFocus(excluding: _detailStack.isNotEmpty)` so hidden search fields no longer reclaim focus and pop up the keyboard over Artist/Album pages.
* **Duplicate Tab Icons**: Removed redundant emojis from Library tab chips (`Vault`, `Offline`, `Phone`).

### Tests
* Added `security_test.go`, `playback_engine_headers_test.dart`, `ldp_test.go`, `delta_patcher_test.dart` (cross-language Go diff to Dart apply), and split-ABI/delta tests in `updates_test.go` and `ota_update_service_test.dart`. Updated `ytstream_local_test.go` for signed stream URLs.

---

## LifeOS v2.2.1 (Build #97)

### Improvements
* **Hybrid Fast YouTube Streaming (Device-Direct + Server Cache)**: When playing a new song the server does not yet have on disk, native Android and Desktop clients now resolve and stream it directly from YouTube via `DirectYouTubeStreamResolver` (`VISIONOS`, `ANDROID_VR`, `IOS`, `ANDROID` InnerTube `/player` waterfall with byte-range validation and matching `User-Agent` headers), cutting cold-start latency from 5-9s down to ~0.5-1.2s while keeping the custom 10-band EQ active.
* **Instant Server-First Cache Check**: Added `?cache_only=1` to `GET /api/v1/music/resolve` (`ytstream.go`) so clients check `music_tracks.file_path` and `data/music_cache/<id>.mp4` in ~1ms without invoking `newpipe-bridge` or `yt-dlp`. Songs already on the server always stream straight from the server (`VAULT` / `CACHE`).
* **Automatic Background Server Caching**: Once a direct stream begins playing on the device, `PlaybackController` automatically asks the server to cache both the current track and the upcoming queue track in the background (`?warm=1&prefetch=1`), so subsequent plays come directly from the server. If direct extraction or playback fails, it falls back seamlessly to the server proxy.
* **Direct-Stream Standby & Automix Compatibility**: Added optional `headers` support to `PlaybackEngine` and updated standby deck matching (`_readyStandbyUrlFor`) so Automix DJ crossfades, manual skip blends, and gapless transitions work seamlessly across server-cached and device-direct streams.
* **Tests**: Added `TestHandleResolveCacheOnly` (`ytstream_local_test.go`) and `client/test/direct_youtube_resolver_test.dart` (also guarding `isYouTubeVideoId` against 11-character `local_`/`phone_` IDs).

---

## LifeOS v2.2.0 (Build #96)

### Features
* **Full YouTube Music Artist Profiles**: Extended `ArtistDetail` (`innertube_browse.go`, `music_models.dart`) to parse and expose `monthly_audience`, `total_views`, `radio_playlist_id`, `channel_id`, `videos`, `live_performances`, `playlists`, and `featured_on` alongside Top Songs, Albums, Singles & EPs, Related Artists, and biography.
* **Redesigned Artist Detail Page**: Upgraded `ArtistDetailPage` with a crisp hero banner showing monthly audience, subscribers, and total channel views, quick-jump section chips, expandable Top Songs (`Show all` / `Show less`), 16:9 widescreen Videos and Live Performances carousels, Playlists by Artist and Featured On carousels, Related Artists with listener counts, a dedicated About card with total views, and local library matches.
* **YouTube Music Playlist Browse Support**: Extended `parseAlbumBrowseResponse` to parse `musicPlaylistShelfRenderer` and `secondSubtitle` metadata so playlist cards on artist pages open and play cleanly inside `AlbumDetailPage` while keeping individual track thumbnails.

### Bug Fixes
* **Android Background Playback Service**: Added `MediaPlaybackService` (`foregroundServiceType="mediaPlayback"`, `stopWithTask="false"`) registered in `AndroidManifest.xml` and wired into `MediaNotificationManager` so active music playback stays alive when exiting the app instead of being stopped by background memory pressure. Detaches cleanly on pause and stops when canceled.
* **Resume Playback Position After Process Kill & Prevent Stale Intent Replay**: Persisted `music_last_track_position_ms`, `artist_id`, and `album_id` periodically (every 5s), on pause, and on `AppLifecycleState` exit (`app_lifecycle.dart`), seeking back to the saved position on cold-start restore instead of restarting from `0:00`. Cleared consumed `media_action`, `target_tab`, and `open_now_playing` extras in `MainActivity.handleLaunchIntent` so Activity recreation never replays old playback commands.

---

## LifeOS v2.1.1 (Build #95)

### Bug Fixes
* **Instant Local & First-Track Playback (No More 15s Hang or Auto-Skip)**: Fixed `LifeOSMediaKitPlayer.load()` (`client/lib/core/lifeos_media_kit_player.dart`) so local files and fast-opening streams no longer hang waiting for a `buffering=false` transition after `open()` already settled. Loads now complete on duration, position, buffer, or post-open ready state, fail fast on matching `stream.error` events instead of stalling until the 15s timeout, guard `_currentMedia` index bounds, and clean up superseded or disposed load completers.
* **Clean Local File Start Before Eager Play**: Restricted `PlaybackEngine.setUrl()` eager pre-load `play()` to remote HTTP/API streams so local files finish opening and arm DSP/EQ filters cleanly before playback begins.
* **Serve Daemon Library Files Directly From Disk**: Added `lookupLocalLibraryTrack` and `serveLocalLibraryTrack` in `ytstream.go` and reused them in `router.go`. Both `/api/v1/music/resolve` and `/api/v1/music/ytstream/stream` now check `music_tracks.file_path` (matching `id` or `yt_dlp_id`) on disk first and serve local files directly with Range support and zero YouTube / `yt-dlp` lookups, falling back to live resolution only when a file is missing.
* **Eliminated Background Prefetch Contention on First Play**: `PlaybackController` now skips remote warm-up, metadata enrichment, and precaching for `phone_`, `local_`, offline, and daemon-library tracks, labels stream types accurately (`LOCAL`, `OFFLINE`, `VAULT`, `OPUS`), defers background precache requests while a track is actively loading (flushing up to 3 once playback begins), bounds `addToQueue` precaching to the lookahead window, and reserves full disk `&prefetch=1` downloads for active queue lookahead instead of hover/browse calls.
* **Faster Offline & Phone Song Lists**: Moved queue construction out of `SliverChildBuilderDelegate` `itemBuilder` in `OfflineTracksSliver` and `PhoneSongsSliver` to eliminate O(N^2) allocations while scrolling and tapping.
* **Regression Tests**: Added `ytstream_local_test.go` and `client/test/local_playback_regression_test.dart`.

---

## LifeOS v2.1.0 (Build #94)

### Features
* **YouTube Music Artist & Album Browsing**: Enriched InnerTube search (`innertube.go`, `search.go`) with `artist_id`, `album_id`, `result_type`, and `subtitle`, and added dedicated endpoints (`innertube_browse.go`, `router.go`): `GET /api/v1/music/search/rich`, `GET /api/v1/music/artist` (with library fallback), and `GET /api/v1/music/album`.
* **Persistent Artist & Album Pages**: Added `ArtistDetailPage` (hero artwork banner, subscribers, expandable bio, Play/Shuffle/Radio, Top Songs, Albums, Singles & EPs, Related Artists, and matching library tracks) and `AlbumDetailPage` (cover hero, clickable artist link, Play Album/Shuffle, numbered tracklist) inside `MusicDashboardWidget` so the mini player and bottom navigation stay continuously visible.
* **Tappable Navigation Everywhere**: Artist and album links now open their dedicated pages from `TrackTile`, `ArtistsSliver`, `PowerampSearchView` (Top Result card plus Artists and Albums carousels), `MusicMiniPlayer`, `PowerampNowPlayingSheet` (desktop and mobile), and `PowerampTrackContextSheet` (Go to Artist / Go to Album).
* **Spotify-Style Automix DJ Transitions**: Added `PlaybackTransitionMode` (`gapless`, `smooth`, and `automix`). `Automix DJ` blends tracks with a raised-cosine S-curve, smart outro overlap, and a non-destructive stepped DJ bass-swap on desktop `libmpv` decks (`NativeAudioDspEngine.composeFilterChain`) keyed per deck via `LifeOSJustAudioMediaKit`, keeping the user's custom 10-band EQ, preamp, tone, and reverb active on both decks without modifying saved settings.
* **Quick DJ Blend on Manual Skip**: Wired `djTransitions` so skipping forward performs a 1.4s blend when the next track is already buffered on the standby deck, falling back to an instant switch otherwise.
* **Automix Controls in Equalizer Tab**: Replaced the single crossfade switch with a 3-mode selector (`Gapless`, `Smooth`, `Automix DJ`), blend duration slider, and `Quick DJ Blend on Skip` toggle right alongside the EQ.
* **Poweramp-Style Motion**: Added `PowerampStaggeredEntrance`, `PowerampPressScale`, directional `AnimatedSwitcher` track-change transitions, and a live `AUTOMIX` progress indicator in `MusicMiniPlayer`.
* **Sub-Second InnerTube Radio**: `recommendations.go` now queries YouTube Music `/next` (`RDAMVM<id>`) first before falling back to `yt-dlp`, cutting radio queue latency from seconds to ~500ms.
* **Background Stream Prefetching & Early Preload**: Added bounded background disk prefetching (`StartBackgroundStreamPrefetch`, max 2 concurrent transfers, atomic `.tee-*.part` to `.mp4` commit) via `/api/v1/music/resolve?warm=1&prefetch=1`. Moved standby deck preloading much earlier (8s or 25% of duration) and re-preloaded automatically after queue edits.

### Bug Fixes
* **Accurate Cache Status in Resolve API**: Fixed the hardcoded `"is_cached": true` in `ytstream.go` to report real disk usability (`disk_cached` and `stream_resolved`).
* **Live YouTube Music Artist Parsing & Noise Filtering**: Handled `WEB_REMIX` artist pages that serve `Videos` and `Live performances` carousels and `musicDescriptionShelfRenderer` bios instead of a dedicated `Songs` shelf, filtered out full-album compilations and podcast episodes from rich search songs, and corrected unescaped base64 album filter `params`.

---

## LifeOS v2.0.4 (Build #93)

### Features
* **Instant Repeats From Disk**: The first play of a track still streams live, so the song starts at once. While those bytes go to the player, `proxyLiveAudio` writes the same bytes to `data/music_cache/.tee-<id>.part` and renames them to `<id>.mp4` when the stream ends whole, so YouTube is asked for the track only once. Every later play is served from that file with Range support, so it starts at once and works without YouTube. No second `yt-dlp` run and no extra bandwidth (`stream_cache_fill.go`).
* **Safe Copy**: A copy is taken only when the answer starts at byte 0 and ends at end of stream. A stopped, broken or short copy is deleted, never served.
* **Cache Size Cap**: The cache folder keeps a disk budget. `MUSIC_CACHE_MAX_MB` sets it (default 2000 MB, `0` turns filling off) and the oldest tracks are removed first. `MUSIC_CACHE_FILL=0` disables copying but keeps serving what is already on disk. One copy runs at a time per track, and the copy stops at 80 MB.

### Bug Fixes
* **Old Tracks With Wrong Artist, Album or Cover**: Records saved before the match check kept their wrong values. A new library scan (`metadata_repair.go`) sends every stored track through the same title/artist match and writes a new value only for a confirmed answer. A row without a match keeps its names and year, and only loses video tags like `(Official Video)`. A cover from Deezer or iTunes that no answer confirms is replaced with the picture of that exact YouTube video, so a cover of another song cannot stay. The daemon runs the scan once per rule version in the background after start, and `POST /api/v1/music/maintenance/repair-metadata` runs it on demand (`dry=1` only reports, `limit=N` caps the track count).
* **Wrong Artist, Album or Cover on a Track**: `EnrichMetadata` used the first Deezer/iTunes hit without checking it, so a search for one song could rename a track after a different song and attach a foreign cover. It now asks each service for 5 answers, compares title and artist word by word (`metadataMatches`) and keeps an answer only above a match score. A weak match is dropped and the YouTube title and artist stay. The year stays empty when unknown instead of showing the current year.
* **Artist Name Shown Twice or as a Channel Name**: A title like `Daft Punk - Get Lucky (Official Video)` now shows as title `Get Lucky` with artist `Daft Punk`. Search results also drop video tags, feature markers and channel suffixes (`- Topic`, `VEVO`).
* **First Play of a New Song Failed**: A cold YouTube stream resolve needs 5-20 seconds and the daemon sends no audio headers until it is done, so the player gave up on the first try (6s idle watchdog / 15s load timeout) and played on the second try, when the resolve was cached. `PlaybackController` now prepares the stream with `/api/v1/music/resolve?warm=1` before the player opens the URL, and the watchdog waits 12s idle / 25s total.
* **Fast Stream Preparation**: `/api/v1/music/resolve` accepts `warm=1` and skips the Deezer/iTunes lookup, so the pre-play request returns as soon as the stream URL is ready.
* **Host Saturation After One or Two Tracks**: Each track change could start 4-5 `yt-dlp` runs at once (stream resolve, 3 lookahead precaches, radio recommendations) with no limit. `ExecYtDlp` now allows 2 runs at a time and waits for a free slot with the caller's timeout. The host stays responsive, so music search keeps answering while music plays.
* **Search Results Overwritten by Older Answers**: Fast typing sent one search per pause and an older answer could replace the newest one. The dashboard now keeps a sequence number and applies only the answer of the latest query.
* **Search Without a Valid Session**: `/api/v1/music/search` is in the public auth allowlist, so a stale login token no longer returns 401 with no results. Search failures show a message and a Retry button.

---

## LifeOS v2.0.3 (Build #92)

### Bug Fixes
* **Stale or Broken Stream Cache File Served as a Track**: `serveYTStreamByID` trusted any file in `data/music_cache`. A half-written file, an expired download or a saved HTML/JSON error page was served as audio, so the client waited on a track that never came (the 30s remote load timeout) instead of resolving a live stream. The on-disk copy is now used only when it is larger than 50 KB, at most 7 days old and starts like audio. Otherwise it is deleted and the request resolves a live stream.
* **64-Byte Audio Sniff**: The validity check reads 64 bytes, not 16, because an MP4 can carry a `free`/`wide` box before `ftyp`. A 16-byte read deleted valid files.
* **Regression Coverage**: Added `TestCachedStreamFileUsable` with cases for a whole WebM file, a short file, an HTML page, a JSON error page, an old file and an MP4 with a leading box.

---

## LifeOS v2.0.2 (Build #91)

### Bug Fixes
* **Startup Crash on Remembered Session Restore (#24)**: Fixed a fatal `Null check operator used on a null value` crash inside `ApiClient.instance` during startup when restoring a remembered session on Android, Windows, or Web. `AppInitializer.initialize()` now constructs `ApiClient` and attaches `SyncOutbox` before calling `AuthService.instance.initSession()`.
* **Defensive Session Guards**: Added `ApiClient.hasInstance` guards in `AuthService` (`initSession`, `login`, `validateSession`, `tryOAuthToken`, `restoreSession`) and handled native startup when only a `refresh_token` is present without an access token.
* **Version JSON UTF-8 Encoding Fix**: Wrote `version.json` and derived version manifests as UTF-8 without BOM in PowerShell scripts (`scripts/validate_version.ps1`, `release_and_deploy.ps1`), stripped BOM defensively in Go manifest loading so `/api/v1/ping` reports `api_version: 1`, and removed the hardcoded `"2.0.0"` assertion from `TestRepositoryManifestAndImmutableLedger`.
* **CI Regression Coverage**: Included `startup_initialization_test.dart` in the release pipeline unit test suite.
