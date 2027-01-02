import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../api_client.dart';
import '../telemetry/telemetry_reporter.dart';
import 'base_daemon_repository.dart';
import 'models/youtube_models.dart';

/// Full YouTube + ReVanced daemon repository (`/api/v1/youtube/*`).
class YoutubeRepository extends DaemonRepository {
  static final YoutubeRepository instance = YoutubeRepository._();

  YoutubeRepository._();

  final ValueNotifier<List<YoutubeVideo>> videos = ValueNotifier(const []);

  @override
  Future<void> load() async {
    try {
      final res = await ApiClient.instance.getDaemon('/api/v1/youtube/videos');
      if (res is List) {
        videos.value = res
            .whereType<Map>()
            .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}
  }

  /// Shared Google Account status: `GET /api/v1/youtube/account-status`.
  Future<YoutubeAccountStatus> accountStatus() async {
    try {
      final res = await ApiClient.instance.getDaemon('/api/v1/youtube/account-status');
      if (res is Map) {
        return YoutubeAccountStatus.fromJson(Map<String, dynamic>.from(res));
      }
    } catch (_) {}
    return const YoutubeAccountStatus();
  }

  /// Personalized YouTube feed: `GET /api/v1/youtube/feed?tab=...&continuation=...`.
  Future<YoutubeFeedResult> fetchFeed(String tab, {String? continuation}) async {
    try {
      final params = <String>[
        'tab=${Uri.encodeComponent(tab)}',
        if (continuation != null && continuation.isNotEmpty)
          'continuation=${Uri.encodeComponent(continuation)}',
      ].join('&');
      final res = await ApiClient.instance.getDaemonSlow('/api/v1/youtube/feed?$params');
      if (res is Map) {
        final rawItems = res['items'];
        final items = rawItems is List
            ? rawItems
                .whereType<Map>()
                .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const <YoutubeVideo>[];
        final rawShorts = res['shorts'];
        final shorts = rawShorts is List
            ? rawShorts
                .whereType<Map>()
                .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const <YoutubeVideo>[];
        final rawChips = res['chips'];
        final chips = rawChips is List
            ? rawChips
                .whereType<Map>()
                .map((m) => YoutubeFeedChip.fromJson(Map<String, dynamic>.from(m)))
                .where((c) => c.label.isNotEmpty)
                .toList()
            : const <YoutubeFeedChip>[];
        return YoutubeFeedResult(
          items: items,
          shorts: shorts,
          authenticated: res['authenticated'] == true,
          authRequired: res['auth_required'] == true,
          fallback: res['fallback'] == true,
          error: res['error']?.toString(),
          continuation: res['continuation']?.toString() ?? '',
          chips: chips,
        );
      }
    } on ApiHttpException catch (e) {
      if (e.statusCode == 401) {
        return YoutubeFeedResult(
          authRequired: true,
          error: e.message,
        );
      }
      return YoutubeFeedResult(error: e.message);
    } catch (e) {
      return YoutubeFeedResult(error: e.toString());
    }
    return const YoutubeFeedResult(error: 'Failed to load YouTube feed');
  }

  /// Subscribed channels: `GET /api/v1/youtube/subscriptions`.
  Future<List<YoutubeChannel>> fetchSubscriptions() async {
    try {
      final res = await ApiClient.instance.getDaemonSlow('/api/v1/youtube/subscriptions');
      if (res is Map && res['channels'] is List) {
        return (res['channels'] as List)
            .whereType<Map>()
            .map((m) => YoutubeChannel.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Search YouTube with optional filter: `POST /api/v1/youtube/search`.
  Future<List<YoutubeVideo>> search(String query, {String filter = 'all'}) async {
    try {
      final res = await ApiClient.instance.postDaemonSlow('/api/v1/youtube/search', {
        'query': query,
        if (filter.isNotEmpty && filter != 'all') 'filter': filter,
      });
      if (res is List) {
        return res
            .whereType<Map>()
            .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Autocomplete search suggestions: `GET /api/v1/youtube/suggest?q=...`.
  Future<List<String>> fetchSuggestions(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    try {
      final res = await ApiClient.instance
          .getDaemon('/api/v1/youtube/suggest?q=${Uri.encodeComponent(trimmed)}');
      if (res is Map && res['suggestions'] is List) {
        return (res['suggestions'] as List)
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Full watch metadata (description, chapters, channel, related, comments token).
  Future<YoutubeWatchDetails?> fetchWatchDetails(String id) async {
    try {
      final res = await ApiClient.instance
          .getDaemonSlow('/api/v1/youtube/watch?id=${Uri.encodeComponent(id)}');
      if (res is Map) {
        return YoutubeWatchDetails.fromJson(Map<String, dynamic>.from(res));
      }
    } catch (_) {}
    return null;
  }

  /// Comments list + pagination token.
  Future<YoutubeCommentsPage> fetchComments({
    String? videoId,
    String? continuation,
  }) async {
    try {
      final params = <String>[
        if (videoId != null && videoId.isNotEmpty) 'id=${Uri.encodeComponent(videoId)}',
        if (continuation != null && continuation.isNotEmpty)
          'continuation=${Uri.encodeComponent(continuation)}',
      ].join('&');
      final res = await ApiClient.instance.getDaemonSlow('/api/v1/youtube/comments?$params');
      if (res is Map) {
        final raw = res['comments'];
        final list = raw is List
            ? raw
                .whereType<Map>()
                .map((m) => YoutubeComment.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const <YoutubeComment>[];
        return YoutubeCommentsPage(
          comments: list,
          continuation: res['continuation']?.toString() ?? '',
        );
      }
    } catch (_) {}
    return const YoutubeCommentsPage();
  }

  /// Channel header + videos/shorts/live/playlists tab.
  Future<YoutubeChannelPageData?> fetchChannel(
    String channelId, {
    String tab = 'videos',
    String? continuation,
  }) async {
    try {
      final params = <String>[
        'id=${Uri.encodeComponent(channelId)}',
        'tab=${Uri.encodeComponent(tab)}',
        if (continuation != null && continuation.isNotEmpty)
          'continuation=${Uri.encodeComponent(continuation)}',
      ].join('&');
      final res = await ApiClient.instance.getDaemonSlow('/api/v1/youtube/channel?$params');
      if (res is Map) {
        return YoutubeChannelPageData.fromJson(Map<String, dynamic>.from(res));
      }
    } catch (_) {}
    return null;
  }

  /// SponsorBlock skip segments for a video (graceful empty list on miss/offline).
  Future<List<SponsorBlockSegment>> fetchSponsorBlock(String videoId) async {
    try {
      final res = await ApiClient.instance
          .getDaemon('/api/v1/youtube/sponsorblock?id=${Uri.encodeComponent(videoId)}');
      if (res is Map && res['segments'] is List) {
        return (res['segments'] as List)
            .whereType<Map>()
            .map((m) => SponsorBlockSegment.fromJson(Map<String, dynamic>.from(m)))
            .where((s) => s.end > s.start)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Return YouTube Dislike stats for a video.
  Future<ReturnYouTubeDislikeData?> fetchRyd(String videoId) async {
    try {
      final res = await ApiClient.instance
          .getDaemon('/api/v1/youtube/ryd?id=${Uri.encodeComponent(videoId)}');
      if (res is Map) {
        final data = ReturnYouTubeDislikeData.fromJson(Map<String, dynamic>.from(res));
        if (!data.unavailable) return data;
      }
    } catch (_) {}
    return null;
  }

  /// DeArrow crowd-sourced clean title/thumbnail for a video.
  Future<DeArrowData?> fetchDeArrow(String videoId) async {
    try {
      final res = await ApiClient.instance
          .getDaemon('/api/v1/youtube/dearrow?id=${Uri.encodeComponent(videoId)}');
      if (res is Map) {
        final data = DeArrowData.fromJson(Map<String, dynamic>.from(res));
        if (!data.unavailable &&
            (data.title.isNotEmpty || data.thumbnail.isNotEmpty)) {
          return data;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Parsed timedtext subtitle cues via daemon SSRF-allowlisted proxy.
  Future<List<YoutubeCaptionCue>> fetchCaptions(String captionUrl) async {
    if (captionUrl.trim().isEmpty) return const [];
    try {
      final res = await ApiClient.instance
          .getDaemonSlow('/api/v1/youtube/captions?url=${Uri.encodeComponent(captionUrl)}');
      if (res is Map && res['cues'] is List) {
        return (res['cues'] as List)
            .whereType<Map>()
            .map((m) => YoutubeCaptionCue.fromJson(Map<String, dynamic>.from(m)))
            .where((c) => c.text.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Authenticated YouTube engagement (`like`, `dislike`, `unlike`, `subscribe`,
  /// `unsubscribe`, `watch_later_add`, `watch_later_remove`).
  Future<bool> performAction(String action, String id) async {
    try {
      final res = await ApiClient.instance.postDaemon('/api/v1/youtube/action', {
        'action': action,
        'id': id,
      });
      if (res is Map) return res['synced'] == true;
    } catch (_) {}
    return false;
  }

  /// Resolved streams for a video: `GET /api/v1/youtube/streams`.
  Future<YoutubeStreamMeta> streams(String id, {bool refresh = false}) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final suffix = refresh ? '&refresh=1' : '';
        final res = await ApiClient.instance
            .getDaemonSlow(
              '/api/v1/youtube/streams?id=${Uri.encodeComponent(id)}$suffix',
            )
            .timeout(const Duration(seconds: 14));
        if (res is Map) {
          return YoutubeStreamMeta.fromJson(Map<String, dynamic>.from(res));
        }
        return YoutubeStreamMeta(
          id: id,
          live: false,
          error: 'Server returned an unexpected stream response.',
        );
      } on ApiHttpException catch (e) {
        return YoutubeStreamMeta(
          id: id,
          live: false,
          error: 'HTTP ${e.statusCode}: ${e.message}',
        );
      } catch (e) {
        final msg = e.toString();
        final transient = msg.contains('Connection closed') ||
            msg.contains('Connection reset') ||
            msg.contains('SocketException');
        if (attempt == 0 && transient) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        return YoutubeStreamMeta(
          id: id,
          live: false,
          error: msg,
        );
      }
    }
    return YoutubeStreamMeta(id: id, live: false, error: 'Stream lookup failed.');
  }

  /// Download a video (or audio-only) to the daemon library: `POST /api/v1/youtube/download`.
  Future<void> download(String id, {bool audioOnly = false}) async {
    try {
      await ApiClient.instance.postDaemon('/api/v1/youtube/download', {
        'id': id,
        if (audioOnly) 'audio_only': true,
      });
      TelemetryReporter.instance.track('youtube', 'download_started', {
        'video_id': id,
        'audio_only': audioOnly,
      });
    } catch (_) {}
  }

  /// Start a watch session: `POST /api/v1/youtube/session/start`.
  Future<YoutubeSession> sessionStart() async {
    try {
      final res = await ApiClient.instance.postDaemon('/api/v1/youtube/session/start', {});
      if (res is Map) return YoutubeSession.fromJson(Map<String, dynamic>.from(res));
    } catch (_) {}
    return const YoutubeSession(active: false);
  }

  /// Current session state: `GET /api/v1/youtube/session`.
  Future<YoutubeSession> sessionStatus() async {
    try {
      final res = await ApiClient.instance.getDaemon('/api/v1/youtube/session');
      if (res is Map) return YoutubeSession.fromJson(Map<String, dynamic>.from(res));
    } catch (_) {}
    return const YoutubeSession(active: false);
  }

  /// Stop the watch session and get the charge: `POST /api/v1/youtube/session/stop`.
  Future<SessionEnded> sessionStop() async {
    try {
      final res = await ApiClient.instance.postDaemon('/api/v1/youtube/session/stop', {});
      if (res is Map) return SessionEnded.fromJson(Map<String, dynamic>.from(res));
    } catch (_) {}
    return const SessionEnded(status: 'error');
  }
}
