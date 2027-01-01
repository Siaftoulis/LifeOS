import 'package:flutter/material.dart';

import 'google_login_webview_io.dart'
    if (dart.library.html) 'google_login_webview_web.dart' as impl;

/// Result returned after a successful in-app Google Sign-In session capture.
class GoogleLoginResult {
  const GoogleLoginResult({
    required this.cookies,
    this.authUser = '0',
  });

  /// Full HTTP `Cookie` header string (includes `HttpOnly` auth cookies).
  final String cookies;

  /// Selected Google account index (`0`, `1`, ...).
  final String authUser;
}

/// Raw cookie entry collected from a platform WebView cookie jar.
class GoogleCookieEntry {
  const GoogleCookieEntry({
    required this.name,
    required this.value,
    this.domain = '',
  });

  final String name;
  final String value;
  final String domain;
}

/// Pure, platform-independent helpers for parsing, validating, and building
/// YouTube / YouTube Music authentication cookies captured from a WebView.
class GoogleLoginCookieHelper {
  const GoogleLoginCookieHelper._();

  /// URL opened for interactive Google Sign-In targeting YouTube & YouTube Music.
  static const String signInUrl =
      'https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F';

  /// Cookie origins queried after authentication (in highest-to-lowest priority).
  static const List<String> cookieOrigins = [
    'https://music.youtube.com',
    'https://www.youtube.com',
    'https://accounts.google.com',
  ];

  static const Set<String> _ignoredAttrNames = {
    'path',
    'domain',
    'expires',
    'max-age',
    'samesite',
    'secure',
    'httponly',
    'priority',
    'partitioned',
  };

  /// Parses an HTTP `Cookie` header without corrupting values that contain `=`.
  static List<GoogleCookieEntry> parseCookieHeader(
    String? header, {
    String domain = '',
  }) {
    if (header == null || header.trim().isEmpty) return const [];
    final entries = <GoogleCookieEntry>[];
    for (final rawPart in header.split(';')) {
      final part = rawPart.trim();
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      final value = part.substring(eq + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      if (_ignoredAttrNames.contains(name.toLowerCase())) continue;
      entries.add(GoogleCookieEntry(name: name, value: value, domain: domain));
    }
    return entries;
  }

  static int _domainPriority(String domain) {
    final d = domain.toLowerCase();
    if (d.contains('music.youtube.com')) return 3;
    if (d.contains('youtube.com')) return 2;
    if (d.contains('google.com')) return 1;
    return 0;
  }

  /// Merges cookie lists while giving YouTube-scoped cookies precedence over
  /// general `google.com` cookies when names collide.
  static Map<String, String> mergeCookies(List<GoogleCookieEntry> entries) {
    final values = <String, String>{};
    final priorities = <String, int>{};

    for (final entry in entries) {
      final name = entry.name.trim();
      final value = entry.value.trim();
      if (name.isEmpty || value.isEmpty) continue;
      if (_ignoredAttrNames.contains(name.toLowerCase())) continue;

      final p = _domainPriority(entry.domain);
      final existingP = priorities[name];
      if (existingP == null || p >= existingP) {
        values[name] = value;
        priorities[name] = p;
      }
    }
    return values;
  }

  /// Checks whether the cookie map contains enough Google auth cookies for
  /// SAPISIDHASH signing on `backend/host-daemon/internal/music/ytm_auth.go`.
  static bool hasAuthCookies(Map<String, String> cookies) {
    final hasApiSid = (cookies['__Secure-3PAPISID']?.isNotEmpty ?? false) ||
        (cookies['SAPISID']?.isNotEmpty ?? false);
    final hasSession = (cookies['SID']?.isNotEmpty ?? false) ||
        (cookies['__Secure-3PSID']?.isNotEmpty ?? false) ||
        (cookies['__Secure-1PSID']?.isNotEmpty ?? false) ||
        (cookies['LOGIN_INFO']?.isNotEmpty ?? false);
    return hasApiSid && hasSession;
  }

  /// Formats a cookie map into a canonical `Cookie` request header.
  static String buildCookieHeader(Map<String, String> cookies) {
    final keys = cookies.keys.toList()..sort();
    return keys
        .where((k) => k.isNotEmpty && (cookies[k]?.isNotEmpty ?? false))
        .map((k) => '$k=${cookies[k]}')
        .join('; ');
  }

  /// Returns `true` only for YouTube / YouTube Music hosts.
  static bool isYouTubeHost(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase();
    return host == 'youtube.com' || host.endsWith('.youtube.com');
  }

  /// Extracts the Google `authuser` index from a URL (`?authuser=1` or `/u/1/`).
  static String extractAuthUserFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return '0';
    final queryVal = uri.queryParameters['authuser'];
    if (queryVal != null && RegExp(r'^\d+$').hasMatch(queryVal)) {
      return queryVal;
    }
    final match = RegExp(r'/u/(\d+)(?:/|$)').firstMatch(uri.path);
    if (match != null) {
      return match.group(1) ?? '0';
    }
    return '0';
  }

  /// Removes Android WebView tokens (`; wv`, `Version/X.Y`) so Google Sign-In
  /// accepts the embedded browser instead of returning `403 disallowed_useragent`.
  static String sanitizeAndroidUserAgent(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return 'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
    }
    return raw
        .replaceAll(RegExp(r';\s*wv\b'), '')
        .replaceAll(RegExp(r'\bVersion/\d+(?:\.\d+)*\s*'), '')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }
}

/// Entry point for the embedded Google Sign-In WebView flow.
///
/// Uses `webview_flutter` + `webview_flutter_android` on Android and
/// `webview_flutter_windows` (Microsoft Edge WebView2) on Windows.
class GoogleLoginWebView {
  const GoogleLoginWebView._();

  /// Whether native in-app WebView login is available on the current platform.
  static bool get isSupportedPlatform => impl.isGoogleLoginWebViewSupported;

  /// Short label describing the active embedded browser engine.
  static String get engineLabel => impl.googleLoginWebViewEngineLabel;

  /// Opens the interactive Google Sign-In screen and returns captured cookies,
  /// or `null` if the user cancels.
  static Future<GoogleLoginResult?> show(BuildContext context) {
    return impl.showGoogleLoginWebView(context);
  }
}
