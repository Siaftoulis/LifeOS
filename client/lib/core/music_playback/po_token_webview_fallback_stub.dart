/// Typed contract for the optional Phase 3 Android hidden WebView fallback.
///
/// Kept free of `dart:io` and `MethodChannel` so Windows, Web, and desktop
/// unit tests compile with zero platform-plugin dependencies.
class PoTokenWebViewResult {
  const PoTokenWebViewResult({
    required this.poToken,
    required this.visitorData,
    required this.expiresAt,
    this.clientType = 'WEB_REMIX',
    this.contentBinding = '',
  });

  final String poToken;
  final String visitorData;
  final DateTime expiresAt;
  final String clientType;
  final String contentBinding;
}

/// Requests a BotGuard PO Token from the platform's hidden WebView fallback.
///
/// On non-Android targets (and in Phase 2 before the Kotlin bridge lands),
/// this stub always returns `null`.
Future<PoTokenWebViewResult?> mintPoTokenViaWebView({
  required String contentBinding,
  required String clientType,
  required Duration timeout,
  required bool isForegroundActivity,
  String? visitorData,
}) async =>
    null;
