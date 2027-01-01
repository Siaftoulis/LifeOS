import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/repositories/music_repository.dart';
import 'package:lifeos_client/presentation/widgets/common/google_login_webview.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/music_library/components/ytm_sync_sheet.dart';
import 'package:lifeos_client/theme/app_skin_manager.dart';

void main() {
  group('GoogleLoginCookieHelper', () {
    test('parseCookieHeader preserves values containing equals signs', () {
      const header =
          'SID=abc=def==; __Secure-3PAPISID=xyz/123=456; path=/; HttpOnly; SAPISID=s1=s2';
      final parsed = GoogleLoginCookieHelper.parseCookieHeader(
        header,
        domain: 'www.youtube.com',
      );
      final map = GoogleLoginCookieHelper.mergeCookies(parsed);

      expect(map['SID'], 'abc=def==');
      expect(map['__Secure-3PAPISID'], 'xyz/123=456');
      expect(map['SAPISID'], 's1=s2');
      expect(map.containsKey('path'), isFalse);
      expect(map.containsKey('HttpOnly'), isFalse);
    });

    test('mergeCookies prefers music.youtube.com over youtube.com and google.com', () {
      final merged = GoogleLoginCookieHelper.mergeCookies(const [
        GoogleCookieEntry(name: 'SAPISID', value: 'from-google', domain: '.google.com'),
        GoogleCookieEntry(name: 'SAPISID', value: 'from-yt', domain: '.youtube.com'),
        GoogleCookieEntry(name: 'SAPISID', value: 'from-ytm', domain: 'music.youtube.com'),
        GoogleCookieEntry(name: 'SID', value: 'sid-google', domain: '.google.com'),
      ]);

      expect(merged['SAPISID'], 'from-ytm');
      expect(merged['SID'], 'sid-google');
    });

    test('hasAuthCookies requires SAPISID/3PAPISID and a session cookie', () {
      expect(GoogleLoginCookieHelper.hasAuthCookies(const {}), isFalse);
      expect(
        GoogleLoginCookieHelper.hasAuthCookies(const {'SAPISID': 'only-api-sid'}),
        isFalse,
      );
      expect(
        GoogleLoginCookieHelper.hasAuthCookies(const {'SID': 'only-sid'}),
        isFalse,
      );
      expect(
        GoogleLoginCookieHelper.hasAuthCookies(const {
          '__Secure-3PAPISID': 'papisid-val',
          '__Secure-3PSID': 'psid-val',
        }),
        isTrue,
      );
      expect(
        GoogleLoginCookieHelper.hasAuthCookies(const {
          'SAPISID': 'sapisid-val',
          'LOGIN_INFO': 'login-info-val',
        }),
        isTrue,
      );
    });

    test('buildCookieHeader outputs sorted canonical Cookie header', () {
      final header = GoogleLoginCookieHelper.buildCookieHeader(const {
        'SID': 's=1==',
        'APISID': 'a1',
        'SAPISID': 'sp2',
      });
      expect(header, 'APISID=a1; SAPISID=sp2; SID=s=1==');
    });

    test('isYouTubeHost accepts youtube hosts and rejects lookalikes', () {
      expect(GoogleLoginCookieHelper.isYouTubeHost('https://www.youtube.com/'), isTrue);
      expect(GoogleLoginCookieHelper.isYouTubeHost('https://music.youtube.com/library'), isTrue);
      expect(GoogleLoginCookieHelper.isYouTubeHost('https://m.youtube.com/'), isTrue);
      expect(GoogleLoginCookieHelper.isYouTubeHost('https://accounts.google.com/ServiceLogin'), isFalse);
      expect(GoogleLoginCookieHelper.isYouTubeHost('https://youtube.com.evil.example/'), isFalse);
    });

    test('extractAuthUserFromUrl reads query param and /u/N/ path segment', () {
      expect(GoogleLoginCookieHelper.extractAuthUserFromUrl('https://music.youtube.com/?authuser=2'), '2');
      expect(GoogleLoginCookieHelper.extractAuthUserFromUrl('https://myaccount.google.com/u/1/settings'), '1');
      expect(GoogleLoginCookieHelper.extractAuthUserFromUrl('https://www.youtube.com/'), '0');
    });

    test('sanitizeAndroidUserAgent strips ; wv and Version/X.Y tokens', () {
      const raw =
          'Mozilla/5.0 (Linux; Android 14; Pixel 8 Build/AP1A; wv) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Version/4.0 Chrome/130.0.6723.58 Mobile Safari/537.36';
      final cleaned = GoogleLoginCookieHelper.sanitizeAndroidUserAgent(raw);
      expect(cleaned.contains('; wv'), isFalse);
      expect(cleaned.contains('Version/4.0'), isFalse);
      expect(cleaned.contains('Chrome/130.0.6723.58'), isTrue);
      expect(GoogleLoginCookieHelper.sanitizeAndroidUserAgent(null).contains('Chrome/'), isTrue);
    });
  });

  testWidgets('YtmSyncSheet renders Google Account view cleanly', (tester) async {
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(
            extensions: [AppSkinExtension(AppSkinManager.currentSkin)],
          ),
          home: const YtmSyncSheet(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Google Account'), findsOneWidget);
      expect(find.text('Connect Google / YouTube Music'), findsOneWidget);
    } finally {
      MusicRepository.instance.dispose();
    }
  });
}
