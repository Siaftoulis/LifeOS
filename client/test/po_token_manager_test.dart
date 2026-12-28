import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/po_token_manager.dart';
import 'package:lifeos_client/core/music_playback/po_token_webview_fallback.dart';

void main() {
  group('PoTokenManager', () {
    test('caches valid tokens, refreshes after expiry or forceRefresh, and invalidates per video', () async {
      var now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      var serverCalls = 0;

      final mgr = PoTokenManager(
        clock: () => now,
        enablePersistence: false,
        serverFetcher: ({String? videoId, required bool forceRefresh}) async {
          serverCalls++;
          return PoTokenResult(
            poToken: 'tok_${videoId ?? "session"}_$serverCalls',
            visitorData: 'CgsVisitor123456789012345',
            expiresAt: now.add(const Duration(hours: 2)),
            bindingType: videoId != null ? 'video_id' : 'visitor_data',
            contentBinding: videoId ?? '',
          );
        },
        webViewFallback: ({
          required String contentBinding,
          required String clientType,
          required Duration timeout,
          required bool isForegroundActivity,
          String? visitorData,
        }) async =>
            null,
      );

      final t1 = await mgr.getToken(videoId: 'vidAAAAAAAA');
      expect(t1?.poToken, 'tok_vidAAAAAAAA_1');
      expect(serverCalls, 1);

      // Cache hit within TTL.
      final t2 = await mgr.getToken(videoId: 'vidAAAAAAAA');
      expect(t2?.poToken, 'tok_vidAAAAAAAA_1');
      expect(serverCalls, 1);

      // Different video fetches independently.
      final tOther = await mgr.getToken(videoId: 'vidBBBBBBBB');
      expect(tOther?.poToken, 'tok_vidBBBBBBBB_2');
      expect(serverCalls, 2);

      // Invalidate vidA only; vidB remains cached.
      mgr.invalidate(videoId: 'vidAAAAAAAA', reason: '403');
      final tOtherCached = await mgr.getToken(videoId: 'vidBBBBBBBB');
      expect(tOtherCached?.poToken, 'tok_vidBBBBBBBB_2');
      expect(serverCalls, 2);

      final t1Refreshed = await mgr.getToken(videoId: 'vidAAAAAAAA');
      expect(t1Refreshed?.poToken, 'tok_vidAAAAAAAA_3');
      expect(serverCalls, 3);

      // forceRefresh bypasses valid cache.
      final tForced = await mgr.getToken(videoId: 'vidAAAAAAAA', forceRefresh: true);
      expect(tForced?.poToken, 'tok_vidAAAAAAAA_4');
      expect(serverCalls, 4);

      // Advancing clock past (expiresAt - 10m safety margin) triggers refresh.
      now = now.add(const Duration(hours: 1, minutes: 55));
      final tExpired = await mgr.getToken(videoId: 'vidAAAAAAAA');
      expect(tExpired?.poToken, 'tok_vidAAAAAAAA_5');
      expect(serverCalls, 5);
    });

    test('singleflight coalesces concurrent calls for the same videoId', () async {
      final now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      var serverCalls = 0;

      final mgr = PoTokenManager(
        clock: () => now,
        enablePersistence: false,
        serverFetcher: ({String? videoId, required bool forceRefresh}) async {
          serverCalls++;
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return PoTokenResult(
            poToken: 'shared_tok',
            visitorData: 'CgsVisitorShared1234567890',
            expiresAt: now.add(const Duration(hours: 3)),
          );
        },
      );

      final results = await Future.wait(
        List.generate(6, (_) => mgr.getToken(videoId: 'vidCCCCCCCC')),
      );
      expect(serverCalls, 1);
      expect(results.every((r) => r?.poToken == 'shared_tok'), isTrue);
    });

    test('falls back to WebView with shorter headless timeout and skips in Data Saver', () async {
      final now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      final seenTimeouts = <Duration>[];

      final mgr = PoTokenManager(
        clock: () => now,
        enablePersistence: false,
        foregroundWebViewTimeout: const Duration(seconds: 8),
        headlessWebViewTimeout: const Duration(seconds: 4),
        serverFetcher: ({String? videoId, required bool forceRefresh}) async => null,
        webViewFallback: ({
          required String contentBinding,
          required String clientType,
          required Duration timeout,
          required bool isForegroundActivity,
          String? visitorData,
        }) async {
          seenTimeouts.add(timeout);
          return PoTokenWebViewResult(
            poToken: 'wv_tok_${isForegroundActivity ? "fg" : "bg"}',
            visitorData: 'CgsWvVisitor12345678901234',
            expiresAt: now.add(const Duration(hours: 3)),
            contentBinding: contentBinding,
          );
        },
      );

      // Data Saver skips WebView fallback completely.
      final ds = await mgr.getToken(videoId: 'vidDDDDDDDD', dataSaver: true);
      expect(ds, isNull);
      expect(seenTimeouts, isEmpty);

      // Foreground uses 8s timeout.
      final fg = await mgr.getToken(
        videoId: 'vidEEEEEEEE',
        isForegroundActivity: true,
      );
      expect(fg?.poToken, 'wv_tok_fg');
      expect(fg?.source, 'webview');
      expect(seenTimeouts.last, const Duration(seconds: 8));

      // Headless (no Activity) uses 4s timeout.
      final bg = await mgr.getToken(
        videoId: 'vidFFFFFFFF',
        isForegroundActivity: false,
      );
      expect(bg?.poToken, 'wv_tok_bg');
      expect(seenTimeouts.last, const Duration(seconds: 4));
    });

    test('applies exponential cooldown backoff after WebView failures', () async {
      var now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      var wvCalls = 0;

      final mgr = PoTokenManager(
        clock: () => now,
        enablePersistence: false,
        serverFetcher: ({String? videoId, required bool forceRefresh}) async => null,
        webViewFallback: ({
          required String contentBinding,
          required String clientType,
          required Duration timeout,
          required bool isForegroundActivity,
          String? visitorData,
        }) async {
          wvCalls++;
          return null;
        },
      );

      expect(await mgr.getToken(videoId: 'vid11111111'), isNull);
      expect(wvCalls, 1);
      expect(mgr.isWebViewInCooldown, isTrue);

      // During 60s cooldown, WebView is NOT called again.
      now = now.add(const Duration(seconds: 30));
      expect(await mgr.getToken(videoId: 'vid22222222'), isNull);
      expect(wvCalls, 1);

      // After 60s cooldown, second failure backs off to 120s.
      now = now.add(const Duration(seconds: 31));
      expect(await mgr.getToken(videoId: 'vid33333333'), isNull);
      expect(wvCalls, 2);

      now = now.add(const Duration(seconds: 90));
      expect(mgr.isWebViewInCooldown, isTrue);
      expect(await mgr.getToken(videoId: 'vid44444444'), isNull);
      expect(wvCalls, 2);
    });

    test('preRefreshIfExpiring refreshes only when foreground and under 15m left', () async {
      var now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      var serverCalls = 0;

      final mgr = PoTokenManager(
        clock: () => now,
        enablePersistence: false,
        serverFetcher: ({String? videoId, required bool forceRefresh}) async {
          serverCalls++;
          return PoTokenResult(
            poToken: 'tok_$serverCalls',
            visitorData: 'CgsVisitor123456789012345',
            expiresAt: now.add(const Duration(minutes: 40)),
          );
        },
      );

      await mgr.getToken(videoId: 'vidPPPPPPPP');
      expect(serverCalls, 1);

      // 30m remaining -> no refresh.
      now = now.add(const Duration(minutes: 10));
      await mgr.preRefreshIfExpiring(
        videoId: 'vidPPPPPPPP',
        isForegroundActivity: true,
      );
      expect(serverCalls, 1);

      // 12m remaining but headless -> no refresh.
      now = now.add(const Duration(minutes: 18));
      await mgr.preRefreshIfExpiring(
        videoId: 'vidPPPPPPPP',
        isForegroundActivity: false,
      );
      expect(serverCalls, 1);

      // 12m remaining and foreground -> refreshes proactively!
      await mgr.preRefreshIfExpiring(
        videoId: 'vidPPPPPPPP',
        isForegroundActivity: true,
      );
      expect(serverCalls, 2);
    });

    test('tracks setForegroundActivity for default timeout and skips preRefresh when onlyIfCached on empty cache', () async {
      final now = DateTime.utc(2026, 12, 28, 12, 0, 0);
      final seenTimeouts = <Duration>[];
      var serverCalls = 0;

      final mgr = PoTokenManager(
        clock: () => now,
        enablePersistence: false,
        foregroundWebViewTimeout: const Duration(seconds: 8),
        headlessWebViewTimeout: const Duration(seconds: 4),
        serverFetcher: ({String? videoId, required bool forceRefresh}) async {
          serverCalls++;
          return null;
        },
        webViewFallback: ({
          required String contentBinding,
          required String clientType,
          required Duration timeout,
          required bool isForegroundActivity,
          String? visitorData,
        }) async {
          seenTimeouts.add(timeout);
          return PoTokenWebViewResult(
            poToken: 'wv_tok',
            visitorData: 'CgsVisitor123456789012345',
            expiresAt: now.add(const Duration(hours: 2)),
            contentBinding: contentBinding,
          );
        },
      );

      // Empty cache + onlyIfCached -> zero server or WebView calls.
      expect(await mgr.preRefreshIfExpiring(onlyIfCached: true), isNull);
      expect(serverCalls, 0);
      expect(seenTimeouts, isEmpty);

      // Background state propagates headless 4s timeout when caller omits isForegroundActivity.
      mgr.setForegroundActivity(false);
      expect(await mgr.preRefreshIfExpiring(videoId: 'vidGGGGGGGG'), isNull);
      final res = await mgr.getToken(videoId: 'vidGGGGGGGG');
      expect(res?.poToken, 'wv_tok');
      expect(seenTimeouts, [const Duration(seconds: 4)]);
    });
  });
}
