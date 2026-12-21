import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/api_client.dart';
import 'package:lifeos_client/auth_service.dart';
import 'package:lifeos_client/database/preferences_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Startup & URL Resolution Safe Tests', () {
    test('PreferencesService defaults do not throw StateError on VM', () {
      expect(PreferencesService.cachedBaseUrl.value, isNotEmpty);
      expect(PreferencesService.cachedDaemonUrl.value, isNotEmpty);
      expect(PreferencesService.cachedBaseUrl.value, contains('50051'));
    });

    test('AuthService.restoreSession does not throw when ApiClient is not initialized yet', () {
      expect(ApiClient.hasInstance, isFalse);
      expect(
        () => AuthService.instance.restoreSession(
          'test-jwt-token',
          '{"id":"u-1","username":"tester","role":"USER","display_name":"Tester"}',
        ),
        returnsNormally,
      );
      expect(AuthService.instance.currentUser.value?.username, 'tester');
    });

    test('ApiClient discovery behaves properly on native VM without throwing', () async {
      final daemonUrl = await ApiClient.discoverDaemonUrl();
      expect(daemonUrl, isNotEmpty);
      final baseUrl = await ApiClient.discoverBaseUrl();
      expect(baseUrl, isNotEmpty);
    });
  });
}
