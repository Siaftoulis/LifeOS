import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../api_client.dart';
import '../telemetry/telemetry_reporter.dart';
import 'base_daemon_repository.dart';
import 'models/youtube_models.dart';

/// Downloaded videos (`GET /api/v1/youtube/videos`).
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

  /// Personalized YouTube feed: `GET /api/v1/youtube/feed?tab=...`.
  Future<YoutubeFeedResult> fetchFeed(String tab) async {
    try {
      final res = await ApiClient.instance
          .getDaemonSlow('/api/v1/youtube/feed?tab=${Uri.encodeComponent(tab)}');
      if (res is Map) {
        final rawItems = res['items'];
        final items = rawItems is List
            ? rawItems
                .whereType<Map>()
                .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
                .toList()
            : const <YoutubeVideo>[];
        return YoutubeFeedResult(
          items: items,
          authenticated: res['authenticated'] == true,
          authRequired: res['auth_required'] == true,
          error: res['error']?.toString(),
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

  /// NewPipe search (with InnerTube WEB fallback): `POST /api/v1/youtube/search`.
  Future<List<YoutubeVideo>> search(String query) async {
    try {
      final res = await ApiClient.instance
          .postDaemonSlow('/api/v1/youtube/search', {'query': query});
      if (res is List) {
        return res
            .whereType<Map>()
            .map((m) => YoutubeVideo.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Resolved streams for a video: `GET /api/v1/youtube/streams`.
  Future<YoutubeStreamMeta> streams(String id) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final res = await ApiClient.instance
            .getDaemonSlow('/api/v1/youtube/streams?id=${Uri.encodeComponent(id)}');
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

  /// Download a video to the daemon library: `POST /api/v1/youtube/download`.
  Future<void> download(String id) async {
    try {
      await ApiClient.instance.postDaemon('/api/v1/youtube/download', {'id': id});
      TelemetryReporter.instance.track('youtube', 'download_started', {'video_id': id});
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
