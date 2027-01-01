import 'package:flutter/material.dart';

import 'google_login_webview.dart';

bool get isGoogleLoginWebViewSupported => false;

String get googleLoginWebViewEngineLabel => 'Web Browser';

Future<GoogleLoginResult?> showGoogleLoginWebView(BuildContext context) async {
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text(
        'In-app Google WebView login is available on Android and Windows. '
        'On Web, paste your Cookie header or headers_auth.json below.',
      ),
    ),
  );
  return null;
}
