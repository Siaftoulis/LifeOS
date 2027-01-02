import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/update/ota_update_service.dart';
import 'package:lifeos_client/core/update/semver.dart';

void main() {
  group('SemVer 2.0.0 Parser & Comparator', () {
    test('compares standard and large numeric components correctly', () {
      expect(SemVer.parse('1.0.9') < SemVer.parse('1.0.10'), isTrue);
      expect(SemVer.parse('1.0.999') < SemVer.parse('1.0.1000'), isTrue);
      expect(SemVer.parse('1.0.9999') < SemVer.parse('1.0.10000'), isTrue);
      expect(SemVer.parse('1.9.0') < SemVer.parse('1.10.0'), isTrue);
      expect(SemVer.parse('1.99.99') < SemVer.parse('2.0.0'), isTrue);
      expect(SemVer.parse('2.100.10000') > SemVer.parse('2.99.99999'), isTrue);
      expect(SemVer.parse('1.15.2500') == SemVer.parse('v1.15.2500+build.123'), isTrue);
      expect(
        SemVer.parse('1.0.999999999999999999999999') <
            SemVer.parse('1.0.1000000000000000000000000'),
        isTrue,
      );
      expect(SemVer.parse('2.0.0-alpha.2') < SemVer.parse('2.0.0-alpha.10'), isTrue);
      expect(SemVer.parse('2.0.0-rc.1') < SemVer.parse('2.0.0'), isTrue);
      expect(SemVer.parse('2.3.2') < SemVer.parse('2.3.2-a'), isTrue);
      expect(SemVer.parse('2.3.2-a') < SemVer.parse('2.3.2-b'), isTrue);
      expect(SemVer.parse('2.3.2-b') < SemVer.parse('2.3.2-c'), isTrue);
      expect(SemVer.parse('2.3.2-z') < SemVer.parse('2.3.3'), isTrue);
      expect(SemVer.parse('2.3.3-alpha.1') < SemVer.parse('2.3.3'), isTrue);
      expect(SemVer.parse('2.3.3-rc.1') < SemVer.parse('2.3.3-a'), isTrue);
    });

    test('rejects invalid version formats including leading zeros', () {
      const invalid = [
        '',
        'v',
        '1',
        '1.0',
        '1.0.0.0',
        '01.0.0',
        '1.02.0',
        '1.0.003',
        '-1.0.0',
        '1.0.x',
        '1.0.0-',
        '1.0.0+',
        '1.0.0-01',
      ];
      for (final s in invalid) {
        expect(() => SemVer.parse(s), throwsFormatException, reason: 'Expected failure for "$s"');
      }
    });
  });

  group('Upgrade & Downgrade Compatibility', () {
    final ota = OtaUpdateService.instance;
    final now = DateTime(2026, 12, 21);

    test('isNewer handles large patch and minor numbers', () {
      final r1000 = LifeOSRelease(
        tagName: 'v1.0.1000',
        title: 'v1.0.1000',
        body: '',
        publishedAt: now,
        buildNumber: 1000,
      );
      expect(ota.isNewer(r1000, currentTag: 'v1.0.999', currentBuild: 999), isTrue);

      final r110 = LifeOSRelease(
        tagName: 'v1.10.0',
        title: 'v1.10.0',
        body: '',
        publishedAt: now,
        buildNumber: 20,
      );
      expect(ota.isNewer(r110, currentTag: 'v1.9.0', currentBuild: 19), isTrue);
    });

    test('isNewer orders single-letter batch updates a < b < c after base release', () {
      final rA = LifeOSRelease(tagName: 'v2.3.2-a', title: 'v2.3.2-a', body: '', publishedAt: now, buildNumber: 127);
      final rB = LifeOSRelease(tagName: 'v2.3.2-b', title: 'v2.3.2-b', body: '', publishedAt: now, buildNumber: 128);
      final rC = LifeOSRelease(tagName: 'v2.3.2-c', title: 'v2.3.2-c', body: '', publishedAt: now, buildNumber: 129);
      final rNext = LifeOSRelease(tagName: 'v2.3.3', title: 'v2.3.3', body: '', publishedAt: now, buildNumber: 130);
      expect(ota.isNewer(rA, currentTag: 'v2.3.2', currentBuild: 126), isTrue);
      expect(ota.isNewer(rB, currentTag: 'v2.3.2-a', currentBuild: 127), isTrue);
      expect(ota.isNewer(rC, currentTag: 'v2.3.2-b', currentBuild: 128), isTrue);
      expect(ota.isNewer(rNext, currentTag: 'v2.3.2-c', currentBuild: 129), isTrue);
      expect(ota.isNewer(rA, currentTag: 'v2.3.2-b', currentBuild: 128), isFalse);
    });

    test('blocks irreversible schema downgrade and cross-major without confirm', () {
      final oldMajor = LifeOSRelease(
        tagName: 'v1.6.8',
        title: 'v1.6.8',
        body: '',
        publishedAt: now,
        zipUrl: 'https://example.com/lifeos.zip',
        sha256Zip: 'a' * 64,
        clientDriftSchema: 3,
        reversibleMigrations: false,
        buildNumber: 88,
      );
      final report = ota.evaluateCompatibilityLocal(
        oldMajor,
        currentTag: 'v2.0.0',
        currentDriftSchema: 4,
        platform: 'windows',
        confirmBackup: false,
      );
      expect(report.allowed, isFalse);
      expect(report.direction, 'downgrade');
      expect(report.databaseRollbackRequired, isTrue);
      expect(report.blockers.length, greaterThanOrEqualTo(2));
    });

    test('flags Android versionCode constraint on downgrade', () {
      final target = LifeOSRelease(
        tagName: 'v2.5.50',
        title: 'v2.5.50',
        body: '',
        publishedAt: now,
        apkUrl: 'https://example.com/lifeos.apk',
        sha256Apk: 'b' * 64,
        clientDriftSchema: 4,
        reversibleMigrations: true,
        buildNumber: 150,
      );
      final report = ota.evaluateCompatibilityLocal(
        target,
        currentTag: 'v2.5.100',
        currentDriftSchema: 4,
        platform: 'android',
        confirmBackup: true,
      );
      expect(report.allowed, isTrue);
      expect(report.platformReinstallRequired, isTrue);
      expect(report.recoveryInstructions, contains('adb install -r -d'));
    });

    test('verifies SHA-256 artifact integrity', () async {
      final tempDir = await Directory.systemTemp.createTemp('lifeos_sha_test_');
      try {
        final file = File('${tempDir.path}/sample.bin');
        await file.writeAsString('immutable-lifeos-release');
        final expected = sha256.convert('immutable-lifeos-release'.codeUnits).toString();
        expect(await ota.verifyFileSha256(file, expected), isTrue);
        expect(await ota.verifyFileSha256(file, '0' * 64), isFalse);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
