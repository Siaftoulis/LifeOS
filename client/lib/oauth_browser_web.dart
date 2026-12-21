import 'dart:convert';
import 'package:web/web.dart' as web;

// Web sessions now rely on HttpOnly, SameSite=Lax cookies issued by the daemon
// (lifeos_access / lifeos_refresh). Tokens are never stored in localStorage.

String? oauthReadToken() {
  // Clean up any legacy localStorage token left by older versions.
  try {
    web.window.localStorage.removeItem('lifeos_token');
  } catch (_) {}
  return null;
}

void oauthClearToken() {
  try {
    web.window.localStorage.removeItem('lifeos_token');
  } catch (_) {}
}

void oauthStart(String provider, String baseUrl) {
  web.window.location.assign('$baseUrl/api/v1/auth/oauth/$provider/start');
}

List<String> oauthProvidersFromJson(String body) {
  final decoded = jsonDecode(body) as List;
  return decoded.cast<String>();
}
