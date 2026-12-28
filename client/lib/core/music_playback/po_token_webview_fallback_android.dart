import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'po_token_webview_fallback_stub.dart';

export 'po_token_webview_fallback_stub.dart' show PoTokenWebViewResult;

const MethodChannel _poTokenChannel =
    MethodChannel('com.lifeos.app/youtube_attestation');

/// Android implementation of the ephemeral hidden WebView BotGuard fallback.
///
/// On Windows, Linux, and macOS (all of which also satisfy `dart.library.io`),
/// returns `null` immediately without invoking any platform channel.
Future<PoTokenWebViewResult?> mintPoTokenViaWebView({
  required String contentBinding,
  required String clientType,
  required Duration timeout,
  required bool isForegroundActivity,
  String? visitorData,
}) async {
  if (kIsWeb || !Platform.isAndroid) {
    return null;
  }

  try {
    final raw = await _poTokenChannel.invokeMethod<dynamic>(
      'mintPoToken',
      <String, dynamic>{
        'contentBinding': contentBinding,
        'clientType': clientType,
        'timeoutMs': timeout.inMilliseconds,
        'isForegroundActivity': isForegroundActivity,
        if (visitorData != null && visitorData.isNotEmpty)
          'visitorData': visitorData,
      },
    ).timeout(timeout + const Duration(seconds: 1));

    if (raw is! Map) return null;
    final poToken = (raw['poToken'] ?? '').toString().trim();
    if (poToken.isEmpty) return null;
    final visitor = (raw['visitorData'] ?? '').toString().trim();
    final rawExp = (raw['expiresAt'] ?? '').toString().trim();
    final expiresAt = DateTime.tryParse(rawExp)?.toUtc() ??
        DateTime.now().toUtc().add(const Duration(hours: 4));
    final resolvedClient =
        (raw['clientType'] ?? clientType).toString().trim();
    final resolvedBinding =
        (raw['contentBinding'] ?? contentBinding).toString().trim();

    return PoTokenWebViewResult(
      poToken: poToken,
      visitorData: visitor,
      expiresAt: expiresAt,
      clientType: resolvedClient.isEmpty ? clientType : resolvedClient,
      contentBinding: resolvedBinding,
    );
  } on MissingPluginException {
    return null;
  } catch (e) {
    debugPrint('PoTokenWebViewFallback note: $e');
    return null;
  }
}
