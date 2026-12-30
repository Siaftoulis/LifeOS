import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/api_client.dart';

void main() {
  group('ApiClient auth error classification & formatting', () {
    test('extractErrorMessage turns plain-text LifeOS 401 into clear re-login prompt', () {
      final msg = ApiClient.extractErrorMessage(
        'POST /api/v1/music/ytm/connect failed (401)',
        'Invalid token\n',
        statusCode: 401,
        headers: const {'x-lifeos-auth-error': 'invalid_session'},
      );
      expect(msg, contains('LifeOS session expired'));
      expect(msg, contains('Invalid token'));
      expect(msg, contains('sign out and sign back in'));
    });

    test('extractErrorMessage handles plain-text Session revoked even without custom header', () {
      final msg = ApiClient.extractErrorMessage(
        'GET /api/v1/music/ytm/status failed (401)',
        'Session revoked\n',
        statusCode: 401,
      );
      expect(msg, contains('LifeOS session expired'));
      expect(msg, contains('Session revoked'));
    });

    test('extractErrorMessage preserves JSON error payload verbatim', () {
      final msg = ApiClient.extractErrorMessage(
        'POST /api/v1/music/ytm/connect failed (422)',
        '{"error":"cookies were not accepted as a signed-in YouTube Music session","code":"ytm_auth_invalid"}',
        statusCode: 422,
        headers: const {'x-auth-scope': 'upstream'},
      );
      expect(msg, 'cookies were not accepted as a signed-in YouTube Music session');
    });

    test('extractErrorMessage falls back cleanly for HTML bodies', () {
      final msg = ApiClient.extractErrorMessage(
        'POST /api/v1/test failed (502)',
        '<html><body>Bad Gateway</body></html>',
        statusCode: 502,
      );
      expect(msg, 'POST /api/v1/test failed (502)');
    });

    test('isUpstreamAuthError detects upstream scope and ytm_auth_invalid without blocking LifeOS 401', () {
      expect(
        ApiClient.isUpstreamAuthError(
          const {'x-auth-scope': 'upstream'},
          '{"error":"auth expired"}',
        ),
        isTrue,
      );
      expect(
        ApiClient.isUpstreamAuthError(
          const {},
          '{"error":"bad cookies","code":"ytm_auth_invalid"}',
        ),
        isTrue,
      );
      expect(
        ApiClient.isUpstreamAuthError(
          const {},
          '{"error":"innertube account/account_menu returned HTTP 401 (auth expired)"}',
        ),
        isTrue,
      );
      expect(
        ApiClient.isUpstreamAuthError(
          const {'x-lifeos-auth-error': 'invalid_session'},
          'Invalid token\n',
        ),
        isFalse,
      );
    });
  });
}
