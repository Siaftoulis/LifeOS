import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import '../../api_client.dart';
import 'delta_patcher.dart';
import 'semver.dart';

class LifeOSRelease {
  final String tagName;
  final String version;
  final String title;
  final String body;
  final DateTime publishedAt;
  final String? apkUrl;
  final Map<String, String> abiApkUrls;
  final String? deltaManifestUrl;
  final Map<String, String> deltaPatchUrls;
  final String? zipUrl;
  final String? sha256Apk;
  final String? sha256Zip;
  final String channel;
  final String? commitSha;
  final int apiVersion;
  final int clientDriftSchema;
  final int backendAuthSchema;
  final String? minCompatibleFrom;
  final bool reversibleMigrations;
  final bool breaking;
  final int buildNumber;

  const LifeOSRelease({
    required this.tagName,
    String? version,
    required this.title,
    required this.body,
    required this.publishedAt,
    this.apkUrl,
    this.abiApkUrls = const {},
    this.deltaManifestUrl,
    this.deltaPatchUrls = const {},
    this.zipUrl,
    this.sha256Apk,
    this.sha256Zip,
    this.channel = 'stable',
    this.commitSha,
    this.apiVersion = 0,
    this.clientDriftSchema = 0,
    this.backendAuthSchema = 0,
    this.minCompatibleFrom,
    this.reversibleMigrations = false,
    this.breaking = false,
    required this.buildNumber,
  }) : version = version ?? tagName;

  SemVer? get semVer => SemVer.tryParse(tagName) ?? SemVer.tryParse(version);

  factory LifeOSRelease.fromJson(Map<String, dynamic> json) {
    String? apk = json['apk_url'] as String?;
    String? zip = json['zip_url'] as String?;
    String? deltaManifest = json['delta_manifest_url'] as String?;
    final abiApks = <String, String>{};
    final deltaPatches = <String, String>{};

    final rawAbiMap = json['abi_apk_urls'];
    if (rawAbiMap is Map) {
      rawAbiMap.forEach((k, v) {
        final key = k.toString().toLowerCase();
        final val = v.toString();
        if (val.isNotEmpty) abiApks[key] = val;
      });
    }
    final rawDeltaMap = json['delta_patch_urls'];
    if (rawDeltaMap is Map) {
      rawDeltaMap.forEach((k, v) {
        final key = k.toString();
        final val = v.toString();
        if (val.isNotEmpty) deltaPatches[key] = val;
      });
    }

    final assets = (json['assets'] as List?) ?? [];
    for (final asset in assets) {
      if (asset is Map<String, dynamic>) {
        final rawName = asset['name'] as String? ?? '';
        final name = rawName.toLowerCase();
        final url = asset['browser_download_url'] as String?;
        if (url == null || url.isEmpty) continue;
        if (name.endsWith('.apk')) {
          if (name.contains('arm64-v8a')) {
            abiApks['arm64-v8a'] = url;
          } else if (name.contains('armeabi-v7a') || name.contains('arm32')) {
            abiApks['armeabi-v7a'] = url;
          } else if (name.contains('x86_64')) {
            abiApks['x86_64'] = url;
          }
          if (apk == null || name == 'app-release.apk' || name.contains('universal')) {
            apk = url;
          } else if (!name.contains('v7a') && !name.contains('arm32') && apk.contains('v7a')) {
            apk = url;
          }
        } else if (name.endsWith('.zip')) {
          zip = url;
        } else if (name == 'delta-manifest.json') {
          deltaManifest = url;
        } else if (name.endsWith('.ldp')) {
          deltaPatches[rawName] = url;
        }
      }
    }

    if ((apk == null || (!apk.toLowerCase().contains('universal') && !apk.toLowerCase().endsWith('/app-release.apk'))) &&
        abiApks.containsKey('arm64-v8a')) {
      apk = abiApks['arm64-v8a'];
    }

    final tag = json['tag_name'] as String? ?? '';
    final ver = (json['version'] as String?)?.trim().isNotEmpty == true
        ? (json['version'] as String).trim()
        : (SemVer.tryParse(tag)?.coreString ?? tag.replaceFirst(RegExp(r'^v'), ''));
    final body = json['body'] as String? ?? '';
    final title = json['title'] as String? ?? json['name'] as String? ?? tag;

    int buildNum = (json['build_number'] as num?)?.toInt() ?? 0;
    if (buildNum == 0 && tag.contains('+')) {
      buildNum = int.tryParse(tag.split('+').last) ?? 0;
    }
    if (buildNum == 0) {
      final buildMatch = RegExp(r'(?:Build\s*#|build_number[\s:]+)(\d+)', caseSensitive: false).firstMatch(body);
      if (buildMatch != null) {
        buildNum = int.tryParse(buildMatch.group(1)!) ?? 0;
      }
    }
    if (buildNum == 0) {
      final titleMatch = RegExp(r'Build\s*#(\d+)', caseSensitive: false).firstMatch(title);
      if (titleMatch != null) {
        buildNum = int.tryParse(titleMatch.group(1)!) ?? 0;
      }
    }
    if (buildNum == 0 && RegExp(r'^v?\d+$').hasMatch(tag.trim())) {
      buildNum = int.tryParse(tag.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    }

    return LifeOSRelease(
      tagName: tag,
      version: ver,
      title: title,
      body: body,
      publishedAt: DateTime.tryParse(json['published_at'] as String? ?? '') ?? DateTime.now(),
      apkUrl: apk,
      abiApkUrls: abiApks,
      deltaManifestUrl: deltaManifest,
      deltaPatchUrls: deltaPatches,
      zipUrl: zip,
      sha256Apk: json['sha256_apk'] as String?,
      sha256Zip: json['sha256_zip'] as String?,
      channel: () {
        final explicit = (json['channel'] as String?)?.trim() ?? '';
        if (explicit.isNotEmpty) return explicit;
        final rawTag = (json['tag_name'] as String?) ?? '';
        if (json['prerelease'] == true) {
          final low = rawTag.toLowerCase();
          if (low.contains('beta')) return 'beta';
          if (low.contains('rc')) return 'rc';
          return 'alpha';
        }
        if (SemVer.tryParse(rawTag)?.isBatchPatch == true) return 'patch';
        return 'stable';
      }(),
      commitSha: json['commit_sha'] as String?,
      apiVersion: (json['api_version'] as num?)?.toInt() ?? 0,
      clientDriftSchema: (json['client_drift_schema'] as num?)?.toInt() ?? 0,
      backendAuthSchema: (json['backend_auth_schema'] as num?)?.toInt() ?? 0,
      minCompatibleFrom: json['min_compatible_from'] as String?,
      reversibleMigrations: json['reversible_migrations'] as bool? ?? false,
      breaking: json['breaking'] as bool? ?? false,
      buildNumber: buildNum,
    );
  }
}

class CompatibilityResult {
  final bool allowed;
  final String direction; // "upgrade" | "downgrade" | "reinstall"
  final String currentVersion;
  final String targetVersion;
  final bool requiresBackup;
  final bool requiresExplicitConfirm;
  final bool databaseRollbackRequired;
  final bool platformReinstallRequired;
  final List<String> blockers;
  final List<String> warnings;
  final String recoveryInstructions;

  const CompatibilityResult({
    required this.allowed,
    required this.direction,
    required this.currentVersion,
    required this.targetVersion,
    this.requiresBackup = false,
    this.requiresExplicitConfirm = false,
    this.databaseRollbackRequired = false,
    this.platformReinstallRequired = false,
    this.blockers = const [],
    this.warnings = const [],
    this.recoveryInstructions = '',
  });

  factory CompatibilityResult.fromJson(Map<String, dynamic> json) {
    return CompatibilityResult(
      allowed: json['allowed'] as bool? ?? false,
      direction: json['direction'] as String? ?? 'upgrade',
      currentVersion: json['current_version'] as String? ?? '',
      targetVersion: json['target_version'] as String? ?? '',
      requiresBackup: json['requires_backup'] as bool? ?? false,
      requiresExplicitConfirm: json['requires_explicit_confirmation'] as bool? ?? false,
      databaseRollbackRequired: json['database_rollback_required'] as bool? ?? false,
      platformReinstallRequired: json['platform_reinstall_required'] as bool? ?? false,
      blockers: ((json['blockers'] as List?) ?? []).map((e) => e.toString()).toList(),
      warnings: ((json['warnings'] as List?) ?? []).map((e) => e.toString()).toList(),
      recoveryInstructions: json['recovery_instructions'] as String? ?? '',
    );
  }
}

class InstallResult {
  final bool success;
  final String message;
  final bool requiresManualAction;

  const InstallResult({
    required this.success,
    required this.message,
    this.requiresManualAction = false,
  });
}

class OtaUpdateService {
  static final OtaUpdateService instance = OtaUpdateService._internal();
  OtaUpdateService._internal();

  static const MethodChannel _channel = MethodChannel('com.lifeos.app/ota_installer');
  static const String _githubRepo = 'Siaftoulis/LifeOS';

  final ValueNotifier<bool> isChecking = ValueNotifier(false);
  final ValueNotifier<bool> isDownloading = ValueNotifier(false);
  final ValueNotifier<double> downloadProgress = ValueNotifier(0.0);
  final ValueNotifier<LifeOSRelease?> latestAvailableRelease = ValueNotifier(null);
  final ValueNotifier<LifeOSRelease?> updateReadyRelease = ValueNotifier(null);
  final ValueNotifier<LifeOSRelease?> requestedTargetRelease = ValueNotifier(null);
  final ValueNotifier<String?> downloadedFilePath = ValueNotifier(null);
  final ValueNotifier<String> statusMessage = ValueNotifier('');

  int _currentBuildNumber = 0;
  String _currentVersionTag = 'v0.0.0-unknown';
  String? _previousInstalledVersion;
  String? _availableRollbackVersion;
  int _clientDriftSchema = 4;

  int get currentBuildNumber => _currentBuildNumber;
  String get currentVersionTag => _currentVersionTag;
  String? get previousInstalledVersion => _previousInstalledVersion;
  String? get availableRollbackVersion => _availableRollbackVersion;

  Future<void> initialize() async {
    updateReadyRelease.value = null;
    await _resolveCurrentVersion();
    await _loadLocalReleaseState();
    await cleanupOldUpdates();
    // Manual updates only: updates are strictly checked when user presses 'Check Now'.
  }

  Future<void> _resolveCurrentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final v = info.version.trim();
      final b = int.tryParse(info.buildNumber) ?? 0;
      if (v.isNotEmpty) {
        _currentVersionTag = v.startsWith('v') ? v : 'v$v';
      }
      if (b > 0) {
        _currentBuildNumber = b;
      }
    } catch (_) {
      try {
        final jsonStr = await rootBundle.loadString('assets/version.json');
        final data = jsonDecode(jsonStr) as Map<String, dynamic>;
        _currentBuildNumber = (data['build_number'] as num?)?.toInt() ?? 0;
        final v = (data['version'] as String?)?.trim() ?? '0.0.0-unknown';
        _currentVersionTag = v.startsWith('v') ? v : 'v$v';
        final comps = data['components'];
        if (comps is Map<String, dynamic>) {
          _clientDriftSchema = (comps['client_drift_schema'] as num?)?.toInt() ?? _clientDriftSchema;
        }
      } catch (_) {
        _currentBuildNumber = 0;
        _currentVersionTag = 'v0.0.0-unknown';
      }
    }
  }

  Future<void> _loadLocalReleaseState() async {
    if (kIsWeb) return;
    try {
      final dir = await _getUpdatesDirectory();
      final stateFile = File('${dir.path}/installed_state.json');
      if (await stateFile.exists()) {
        final data = jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
        _previousInstalledVersion = data['previous_version'] as String?;
        _availableRollbackVersion = data['rollback_version'] as String?;
      }
      if (Platform.isWindows) {
        final rbDir = Directory('${dir.path}/rollback');
        if (await rbDir.exists()) {
          final entries = await rbDir.list().where((e) => e is Directory).toList();
          if (entries.isNotEmpty) {
            entries.sort((a, b) => b.path.compareTo(a.path));
            _availableRollbackVersion = entries.first.uri.pathSegments.where((s) => s.isNotEmpty).last;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _recordLocalReleaseState({required String targetTag, String? rollbackVersion}) async {
    if (kIsWeb) return;
    try {
      final dir = await _getUpdatesDirectory();
      final stateFile = File('${dir.path}/installed_state.json');
      final payload = {
        'installed_version': targetTag,
        'installed_build': _currentBuildNumber,
        'previous_version': _currentVersionTag,
        'rollback_version': rollbackVersion ?? _availableRollbackVersion,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      await stateFile.writeAsString(jsonEncode(payload));
      _previousInstalledVersion = _currentVersionTag;
      if (rollbackVersion != null) {
        _availableRollbackVersion = rollbackVersion;
      }
    } catch (_) {}
  }

  /// Checks for updates without throwing intrusive UI alerts.
  Future<void> checkSilentUpdate({bool forceRefresh = false}) async {
    if (kIsWeb || isChecking.value || isDownloading.value) return;

    isChecking.value = true;
    try {
      await _resolveCurrentVersion();
      final latest = await fetchLatestRelease(forceRefresh: forceRefresh);
      latestAvailableRelease.value = latest;
      if (latest != null) {
        if (isNewer(latest)) {
          debugPrint('[OTA] Newer version found: ${latest.tagName} (Current: $_currentVersionTag, Build: $_currentBuildNumber)');
          final cached = await getCachedUpdateFile(latest);
          if (cached != null) {
            downloadedFilePath.value = cached.path;
            updateReadyRelease.value = latest;
            requestedTargetRelease.value = latest;
            downloadProgress.value = 1.0;
            statusMessage.value = 'Ready to install ${latest.tagName}';
          } else {
            await downloadReleaseInBackground(latest);
          }
        } else {
          debugPrint('[OTA] App is up to date: Current $_currentVersionTag (#$_currentBuildNumber) >= Remote ${latest.tagName} (#${latest.buildNumber})');
          updateReadyRelease.value = null;
          downloadedFilePath.value = null;
          await cleanupOldUpdates();
        }
      }
    } catch (e) {
      debugPrint('[OTA] Background check error: $e');
    } finally {
      isChecking.value = false;
    }
  }

  /// Compares two release versions using strict arbitrary-precision SemVer 2.0.0.
  /// Returns true when [release] is strictly newer than the installed version.
  bool isNewer(LifeOSRelease release, {String? currentTag, int? currentBuild}) {
    final curTag = currentTag ?? _currentVersionTag;
    final curBuild = currentBuild ?? _currentBuildNumber;

    final curSv = SemVer.tryParse(curTag);
    final remSv = SemVer.tryParse(release.tagName) ?? SemVer.tryParse(release.version);

    if (curSv != null && remSv != null) {
      final cmp = remSv.compareTo(curSv);
      if (cmp > 0) return true;
      if (cmp < 0) return false;
      if (release.buildNumber > 0 && curBuild > 0) {
        return release.buildNumber > curBuild;
      }
      return false;
    }

    // Legacy non-SemVer integer tags (e.g. v37) fallback safely without false positives.
    return false;
  }

  /// Evaluates upgrade/downgrade safety locally (also queries daemon when available).
  CompatibilityResult evaluateCompatibilityLocal(
    LifeOSRelease target, {
    String? currentTag,
    int? currentDriftSchema,
    bool confirmBackup = false,
    String? platform,
  }) {
    final curTag = currentTag ?? _currentVersionTag;
    final curSv = SemVer.tryParse(curTag);
    final tgtSv = SemVer.tryParse(target.tagName) ?? SemVer.tryParse(target.version);
    final plat = (platform ?? (kIsWeb ? 'web' : Platform.operatingSystem)).toLowerCase();

    if (curSv == null || tgtSv == null) {
      return CompatibilityResult(
        allowed: false,
        direction: 'unknown',
        currentVersion: curTag,
        targetVersion: target.tagName,
        blockers: ['Cannot compare non-SemVer version tags ($curTag -> ${target.tagName})'],
      );
    }

    final cmp = tgtSv.compareTo(curSv);
    final direction = cmp > 0 ? 'upgrade' : (cmp < 0 ? 'downgrade' : 'reinstall');
    final blockers = <String>[];
    final warnings = <String>[];
    var requiresBackup = false;
    var requiresConfirm = false;
    var dbRollbackRequired = false;
    var platformReinstallRequired = false;
    var recovery = '';

    final hasAsset = plat == 'android'
        ? (target.apkUrl?.isNotEmpty ?? false)
        : (plat == 'windows' ? (target.zipUrl?.isNotEmpty ?? false) : true);
    if (!hasAsset) {
      blockers.add('No $plat artifact available for release ${target.tagName}.');
    }

    final hasChecksum = plat == 'android'
        ? (target.sha256Apk?.isNotEmpty ?? false)
        : (target.sha256Zip?.isNotEmpty ?? false);
    if (!hasChecksum) {
      warnings.add('Release ${target.tagName} has no published SHA-256 checksum; verify source before installing.');
    }

    if (direction == 'upgrade') {
      if (target.breaking) {
        requiresBackup = true;
        requiresConfirm = true;
        warnings.add('Release ${target.tagName} includes breaking changes.');
      }
      return CompatibilityResult(
        allowed: blockers.isEmpty,
        direction: direction,
        currentVersion: curSv.toString(),
        targetVersion: tgtSv.toString(),
        requiresBackup: requiresBackup,
        requiresExplicitConfirm: requiresConfirm,
        blockers: blockers,
        warnings: warnings,
      );
    }

    if (direction == 'reinstall') {
      return CompatibilityResult(
        allowed: blockers.isEmpty,
        direction: direction,
        currentVersion: curSv.toString(),
        targetVersion: tgtSv.toString(),
        requiresBackup: true,
        warnings: ['Reinstalling the same version ${tgtSv.toString()}.'],
        blockers: blockers,
      );
    }

    // Downgrade safety gates.
    requiresBackup = true;
    requiresConfirm = true;

    if (curSv.major > tgtSv.major) {
      warnings.add('Cross-major downgrade (${curSv.toString()} -> ${tgtSv.toString()}) crosses breaking compatibility boundaries.');
      if (!confirmBackup) {
        blockers.add('Cross-major downgrade requires explicit backup confirmation.');
      }
    }

    final curSchema = currentDriftSchema ?? _clientDriftSchema;
    if (target.clientDriftSchema > 0 && curSchema > target.clientDriftSchema) {
      dbRollbackRequired = true;
      if (!target.reversibleMigrations) {
        blockers.add('Irreversible Drift database schema downgrade: installed v$curSchema > target v${target.clientDriftSchema}.');
        recovery = 'Restore a database backup matching schema v${target.clientDriftSchema} before installing the older client.';
      } else {
        warnings.add('Drift database schema rollback required (v$curSchema -> v${target.clientDriftSchema}).');
      }
    }

    if (plat == 'android') {
      platformReinstallRequired = true;
      warnings.add('Android blocks in-place downgrades when versionCode is lower. Use adb install -r -d or back up data, uninstall, and install the older APK.');
      if (recovery.isEmpty) {
        recovery = 'Back up local data, verify APK SHA-256, then install with "adb install -r -d lifeos-${target.tagName}.apk" or uninstall and reinstall.';
      }
    }

    return CompatibilityResult(
      allowed: blockers.isEmpty,
      direction: direction,
      currentVersion: curSv.toString(),
      targetVersion: tgtSv.toString(),
      requiresBackup: requiresBackup,
      requiresExplicitConfirm: requiresConfirm,
      databaseRollbackRequired: dbRollbackRequired,
      platformReinstallRequired: platformReinstallRequired,
      blockers: blockers,
      warnings: warnings,
      recoveryInstructions: recovery,
    );
  }

  /// Fetches compatibility report from daemon (falling back to local SemVer evaluator).
  Future<CompatibilityResult> checkCompatibility(LifeOSRelease target, {bool confirmBackup = false}) async {
    try {
      final daemonUrl = ApiClient.instance.daemonUrl;
      if (daemonUrl.isNotEmpty) {
        final plat = kIsWeb ? 'web' : Platform.operatingSystem;
        final uri = Uri.parse(
          '$daemonUrl/api/v1/system/updates/compatibility'
          '?current=${Uri.encodeQueryComponent(_currentVersionTag)}'
          '&target=${Uri.encodeQueryComponent(target.tagName)}'
          '&platform=${Uri.encodeQueryComponent(plat)}'
          '&confirm_backup=$confirmBackup',
        );
        final res = await http.get(uri).timeout(const Duration(seconds: 4));
        if (res.statusCode == 200) {
          return CompatibilityResult.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
        }
      }
    } catch (_) {}
    return evaluateCompatibilityLocal(target, confirmBackup: confirmBackup);
  }

  /// Verifies a downloaded artifact file against a hex SHA-256 digest.
  Future<bool> verifyFileSha256(File file, String expectedSha256) async {
    final exp = expectedSha256.trim().toLowerCase();
    if (exp.length != 64) return false;
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase() == exp;
  }

  /// Fetches latest release, checking Go host-daemon first, with GitHub fallback.
  Future<LifeOSRelease?> fetchLatestRelease({bool forceRefresh = false}) async {
    try {
      String? daemonUrl;
      try {
        daemonUrl = ApiClient.instance.daemonUrl;
      } catch (_) {}

      if (daemonUrl != null && daemonUrl.isNotEmpty) {
        final refreshParam = forceRefresh ? '?refresh=true' : '';
        final uri = Uri.parse('$daemonUrl/api/v1/system/updates/latest$refreshParam');
        final res = await http.get(uri).timeout(const Duration(seconds: 4));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data is Map<String, dynamic> && data['tag_name'] != null) {
            return LifeOSRelease.fromJson(data);
          }
        }
      }
    } catch (e) {
      debugPrint('[OTA] Daemon release check skipped/failed: $e');
    }

    try {
      final res = await http.get(
        Uri.parse('https://api.github.com/repos/$_githubRepo/releases?per_page=20'),
        headers: {'Accept': 'application/vnd.github.v3+json'},
      ).timeout(const Duration(seconds: 10));

      if (res.statusCode == 200) {
        final list = (jsonDecode(res.body) as List?) ?? [];
        final releases = _parseAndSortGitHubReleases(list);
        if (releases.isNotEmpty) return releases.first;
      }
    } catch (e) {
      debugPrint('[OTA] GitHub fallback check failed: $e');
    }
    return null;
  }

  List<LifeOSRelease> _parseAndSortGitHubReleases(List<dynamic> rawList) {
    final releases = rawList
        .whereType<Map<String, dynamic>>()
        .where((m) => m['draft'] != true && (m['tag_name']?.toString().trim().isNotEmpty ?? false))
        .map(LifeOSRelease.fromJson)
        .toList();
    releases.sort((a, b) {
      final sa = SemVer.tryParse(a.tagName) ?? SemVer.tryParse(a.version);
      final sb = SemVer.tryParse(b.tagName) ?? SemVer.tryParse(b.version);
      if (sa != null && sb != null) {
        final cmp = sb.compareTo(sa);
        if (cmp != 0) return cmp;
      }
      if (a.buildNumber != b.buildNumber) {
        return b.buildNumber.compareTo(a.buildNumber);
      }
      return b.publishedAt.compareTo(a.publishedAt);
    });
    return releases;
  }

  /// Lists immutable published releases (including alpha/prerelease and batch
  /// updates sorted newest-first for upgrade, downgrade, or rollback selection).
  Future<List<LifeOSRelease>> fetchAvailableReleases() async {
    try {
      final daemonUrl = ApiClient.instance.daemonUrl;
      if (daemonUrl.isNotEmpty) {
        final res = await http
            .get(Uri.parse('$daemonUrl/api/v1/system/updates/releases'))
            .timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body) as Map<String, dynamic>;
          final list = (data['releases'] as List?) ?? [];
          final releases = _parseAndSortGitHubReleases(list);
          return releases;
        }
      }
    } catch (_) {}

    try {
      final res = await http.get(
        Uri.parse('https://api.github.com/repos/$_githubRepo/releases?per_page=30'),
        headers: {'Accept': 'application/vnd.github.v3+json'},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final list = (jsonDecode(res.body) as List?) ?? [];
        return _parseAndSortGitHubReleases(list);
      }
    } catch (_) {}
    return [];
  }

  Future<Directory> _getUpdatesDirectory() async {
    Directory updatesDir;
    if (Platform.isAndroid) {
      final extCacheList = await getExternalCacheDirectories();
      if (extCacheList != null && extCacheList.isNotEmpty) {
        updatesDir = Directory('${extCacheList.first.path}/updates');
      } else {
        final extStorage = await getExternalStorageDirectory();
        if (extStorage != null) {
          updatesDir = Directory('${extStorage.path}/updates');
        } else {
          final tempDir = await getTemporaryDirectory();
          updatesDir = Directory('${tempDir.path}/updates');
        }
      }
    } else {
      final tempDir = await getTemporaryDirectory();
      updatesDir = Directory('${tempDir.path}/updates');
    }

    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    return updatesDir;
  }

  String? _deviceAbi;

  /// Normalizes raw Android ABI identifiers to supported Flutter split-per-abi names.
  static String? normalizeAbi(String? raw) {
    if (raw == null) return null;
    switch (raw.trim().toLowerCase()) {
      case 'arm64-v8a':
      case 'arm64':
      case 'aarch64':
        return 'arm64-v8a';
      case 'armeabi-v7a':
      case 'armeabi':
      case 'arm32':
      case 'armv7':
        return 'armeabi-v7a';
      case 'x86_64':
      case 'amd64':
      case 'x64':
        return 'x86_64';
      default:
        return null;
    }
  }

  /// Picks the split APK URL matching [abi], falling back to the release's default [apkUrl].
  String? selectApkUrlForAbi(LifeOSRelease release, String? abi) {
    final norm = normalizeAbi(abi);
    if (norm != null) {
      final exact = release.abiApkUrls[norm];
      if (exact != null && exact.isNotEmpty) return exact;
    }
    return release.apkUrl;
  }

  Future<String?> getDeviceAbi() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    if (_deviceAbi != null) return _deviceAbi;
    try {
      final raw = await _channel.invokeMethod<String>('getDeviceAbi');
      _deviceAbi = normalizeAbi(raw) ?? 'arm64-v8a';
    } catch (_) {
      _deviceAbi = 'arm64-v8a';
    }
    return _deviceAbi;
  }

  Future<String?> getInstalledApkPath() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final path = await _channel.invokeMethod<String>('getInstalledApkPath');
      if (path != null && path.isNotEmpty) return path;
    } catch (_) {}
    return null;
  }

  Future<DeltaManifest?> fetchDeltaManifest(LifeOSRelease release) async {
    final candidateUrls = <String>[];
    String? daemonUrl;
    try {
      daemonUrl = ApiClient.instance.daemonUrl;
    } catch (_) {}

    if (daemonUrl != null && daemonUrl.isNotEmpty) {
      candidateUrls.add(
        '$daemonUrl/api/v1/system/updates/download?asset=delta-manifest&version=${Uri.encodeQueryComponent(release.tagName)}',
      );
    }
    if (release.deltaManifestUrl != null && release.deltaManifestUrl!.isNotEmpty) {
      candidateUrls.add(release.deltaManifestUrl!);
    }

    for (final url in candidateUrls) {
      try {
        final res = await http.get(
          Uri.parse(url),
          headers: {'User-Agent': 'LifeOS-Client'},
        ).timeout(const Duration(seconds: 6));
        if (res.statusCode == 200) {
          final data = jsonDecode(res.body);
          if (data is Map<String, dynamic> && data['format'] == 'LDP1') {
            return DeltaManifest.fromJson(data);
          }
        }
      } catch (e) {
        debugPrint('[OTA] Delta manifest fetch failed ($url): $e');
      }
    }
    return null;
  }

  Future<String?> _tryDownloadAndApplyDelta({
    required LifeOSRelease release,
    required DeltaManifest manifest,
    required String abi,
    required File saveFile,
  }) async {
    final baseApkPath = await getInstalledApkPath();
    if (baseApkPath == null) return null;
    final baseApk = File(baseApkPath);
    if (!await baseApk.exists()) return null;

    statusMessage.value = 'Checking delta patch for ${release.tagName}...';
    final baseDigest = await sha256.bind(baseApk.openRead()).first;
    final baseSha = baseDigest.toString().toLowerCase();

    final patch = manifest.findMatchingPatch(abi: abi, baseSha256: baseSha);
    if (patch == null) {
      debugPrint('[OTA] No matching delta patch for $abi base=${baseSha.substring(0, 12)}');
      return null;
    }

    final patchUrls = <String>[];
    String? daemonUrl;
    try {
      daemonUrl = ApiClient.instance.daemonUrl;
    } catch (_) {}
    if (daemonUrl != null && daemonUrl.isNotEmpty) {
      patchUrls.add(
        '$daemonUrl/api/v1/system/updates/download?asset=delta'
        '&version=${Uri.encodeQueryComponent(release.tagName)}'
        '&file=${Uri.encodeQueryComponent(patch.file)}',
      );
    }
    final ghPatchUrl = release.deltaPatchUrls[patch.file] ?? patch.url;
    if (ghPatchUrl.isNotEmpty && !patchUrls.contains(ghPatchUrl)) {
      patchUrls.add(ghPatchUrl);
    }
    if (patchUrls.isEmpty) return null;

    final updatesDir = await _getUpdatesDirectory();
    final patchFile = File('${updatesDir.path}/${patch.file}');
    final patchPart = File('${patchFile.path}.part');
    if (await patchPart.exists()) {
      await patchPart.delete().catchError((_) => patchPart);
    }

    final client = http.Client();
    try {
      statusMessage.value = 'Downloading delta update ${release.tagName}...';
      downloadProgress.value = 0.0;

      http.StreamedResponse? response;
      for (final url in patchUrls) {
        try {
          final req = http.Request('GET', Uri.parse(url));
          req.headers['User-Agent'] = 'LifeOS-Client';
          final cand = await client.send(req).timeout(const Duration(seconds: 15));
          if (cand.statusCode == 200) {
            response = cand;
            break;
          }
        } catch (e) {
          debugPrint('[OTA] Delta download attempt failed ($url): $e');
        }
      }
      if (response == null) return null;

      final totalBytes = response.contentLength ?? patch.size;
      int received = 0;
      final sink = patchPart.openWrite();
      try {
        await response.stream.listen((chunk) {
          sink.add(chunk);
          received += chunk.length;
          if (totalBytes > 0) {
            downloadProgress.value = (received / totalBytes).clamp(0.0, 0.75);
          }
        }).asFuture();
      } finally {
        await sink.flush();
        await sink.close();
      }

      if (patch.patchSha256.length == 64 && !await verifyFileSha256(patchPart, patch.patchSha256)) {
        debugPrint('[OTA] Delta patch SHA-256 mismatch; falling back to full APK');
        return null;
      }

      if (await patchFile.exists()) {
        await patchFile.delete().catchError((_) => patchFile);
      }
      await patchPart.rename(patchFile.path);

      statusMessage.value = 'Installing delta update ${release.tagName}...';
      await DeltaPatcher.applyPatch(
        baseFile: baseApk,
        patchFile: patchFile,
        outFile: saveFile,
        knownBaseSha256: baseSha,
        expectedTargetSha256: patch.targetSha256.length == 64 ? patch.targetSha256 : null,
        onProgress: (p) {
          downloadProgress.value = 0.75 + (p.clamp(0.0, 1.0) * 0.25);
        },
      );

      debugPrint('[OTA] Applied delta patch ${patch.file} (${patch.size} bytes) successfully');
      return saveFile.path;
    } catch (e) {
      debugPrint('[OTA] Delta patch failed, falling back to full APK: $e');
      return null;
    } finally {
      client.close();
      if (await patchPart.exists()) {
        await patchPart.delete().catchError((_) => patchPart);
      }
      if (await patchFile.exists()) {
        await patchFile.delete().catchError((_) => patchFile);
      }
    }
  }

  Future<File?> getCachedUpdateFile(LifeOSRelease release) async {
    try {
      final dir = await _getUpdatesDirectory();
      final ext = Platform.isAndroid ? 'apk' : 'zip';
      final file = File('${dir.path}/lifeos-${release.tagName}.$ext');
      const minExpectedSize = 10000000;
      if (await file.exists() && await file.length() > minExpectedSize) {
        final expectedSha = Platform.isAndroid ? release.sha256Apk : release.sha256Zip;
        if (expectedSha != null && expectedSha.isNotEmpty) {
          if (!await verifyFileSha256(file, expectedSha)) {
            await file.delete().catchError((_) => file);
            return null;
          }
        }
        return file;
      }
    } catch (_) {}
    return null;
  }

  Future<bool> downloadReleaseInBackground(LifeOSRelease release) async {
    if (kIsWeb || isDownloading.value) return false;
    requestedTargetRelease.value = release;

    final deviceAbi = Platform.isAndroid ? await getDeviceAbi() : null;
    final candidateUrls = <String>[];
    String? daemonUrl;
    try {
      daemonUrl = ApiClient.instance.daemonUrl;
    } catch (_) {}

    final assetType = Platform.isAndroid ? 'apk' : 'zip';
    if (daemonUrl != null && daemonUrl.isNotEmpty) {
      final abiQuery = (Platform.isAndroid && deviceAbi != null) ? '&abi=$deviceAbi' : '';
      candidateUrls.add(
        '$daemonUrl/api/v1/system/updates/download?asset=$assetType$abiQuery&version=${Uri.encodeQueryComponent(release.tagName)}',
      );
    }
    final directUrl = Platform.isAndroid ? selectApkUrlForAbi(release, deviceAbi) : release.zipUrl;
    if (directUrl != null && directUrl.isNotEmpty && !candidateUrls.contains(directUrl)) {
      candidateUrls.add(directUrl);
    }

    if (candidateUrls.isEmpty) {
      debugPrint('[OTA] No suitable download URL for platform');
      return false;
    }

    isDownloading.value = true;
    downloadProgress.value = 0.0;
    statusMessage.value = 'Downloading ${release.tagName}...';

    final client = http.Client();
    try {
      final updatesDir = await _getUpdatesDirectory();
      final ext = Platform.isAndroid ? 'apk' : 'zip';
      final saveFile = File('${updatesDir.path}/lifeos-${release.tagName}.$ext');
      final partFile = File('${updatesDir.path}/lifeos-${release.tagName}.$ext.part');

      const minExpectedSize = 10000000;
      String? expectedSha = Platform.isAndroid ? release.sha256Apk : release.sha256Zip;

      if (await saveFile.exists() && await saveFile.length() > minExpectedSize) {
        final ok = expectedSha == null || expectedSha.isEmpty || await verifyFileSha256(saveFile, expectedSha);
        if (ok) {
          downloadedFilePath.value = saveFile.path;
          updateReadyRelease.value = release;
          downloadProgress.value = 1.0;
          statusMessage.value = 'Ready to install ${release.tagName}';
          return true;
        }
        await saveFile.delete().catchError((_) => saveFile);
      }

      // Fast path on Android: try self-hosted LDP1 binary delta patch first.
      if (Platform.isAndroid && deviceAbi != null) {
        final manifest = await fetchDeltaManifest(release);
        if (manifest != null) {
          final abiSha = manifest.targetAbiSha256[deviceAbi];
          if (abiSha != null && abiSha.length == 64) {
            expectedSha = abiSha;
          }
          final deltaPath = await _tryDownloadAndApplyDelta(
            release: release,
            manifest: manifest,
            abi: deviceAbi,
            saveFile: saveFile,
          );
          if (deltaPath != null) {
            downloadedFilePath.value = deltaPath;
            updateReadyRelease.value = release;
            downloadProgress.value = 1.0;
            statusMessage.value = 'Ready to install ${release.tagName} (delta)';
            await cleanupOldUpdates(preserveTag: release.tagName);
            return true;
          }
        }
      }

      if (await partFile.exists()) {
        await partFile.delete().catchError((_) => partFile);
      }

      statusMessage.value = 'Downloading ${release.tagName}...';
      downloadProgress.value = 0.0;

      http.StreamedResponse? response;
      for (final downloadUrl in candidateUrls) {
        try {
          final request = http.Request('GET', Uri.parse(downloadUrl));
          request.headers['User-Agent'] = 'LifeOS-Client';
          final candidateRes = await client.send(request).timeout(const Duration(seconds: 15));
          if (candidateRes.statusCode == 200) {
            response = candidateRes;
            break;
          }
        } catch (e) {
          debugPrint('[OTA] Download attempt failed ($downloadUrl): $e');
        }
      }

      if (response != null && response.statusCode == 200) {
        final totalBytes = response.contentLength ?? 0;
        int receivedBytes = 0;
        final sink = partFile.openWrite();

        try {
          await response.stream.listen((chunk) {
            sink.add(chunk);
            receivedBytes += chunk.length;
            if (totalBytes > 0) {
              downloadProgress.value = receivedBytes / totalBytes;
            }
          }).asFuture();
        } finally {
          await sink.flush();
          await sink.close();
        }

        final partLength = await partFile.length();
        if (await partFile.exists() && partLength > minExpectedSize) {
          if (expectedSha != null && expectedSha.isNotEmpty) {
            final valid = await verifyFileSha256(partFile, expectedSha);
            if (!valid) {
              await partFile.delete().catchError((_) => partFile);
              statusMessage.value = 'Checksum verification failed for ${release.tagName}';
              return false;
            }
          }
          if (await saveFile.exists()) {
            await saveFile.delete().catchError((_) => saveFile);
          }
          await partFile.rename(saveFile.path);

          downloadedFilePath.value = saveFile.path;
          updateReadyRelease.value = release;
          downloadProgress.value = 1.0;
          statusMessage.value = 'Ready to install ${release.tagName}';
          await cleanupOldUpdates(preserveTag: release.tagName);
          return true;
        } else {
          if (await partFile.exists()) {
            await partFile.delete().catchError((_) => partFile);
          }
        }
      }
    } catch (e) {
      debugPrint('[OTA] Download error: $e');
      statusMessage.value = 'Download failed';
    } finally {
      client.close();
      isDownloading.value = false;
    }
    return false;
  }

  bool _isInstalling = false;

  /// Installs the prepared update or explicit target release (upgrade or downgrade).
  Future<bool> installUpdate({String? customFilePath}) async {
    if (_isInstalling) return false;
    final targetPath = customFilePath ?? downloadedFilePath.value;
    if (targetPath == null || targetPath.isEmpty) {
      statusMessage.value = 'No downloaded update file ready to install.';
      return false;
    }

    final targetRelease = requestedTargetRelease.value ?? updateReadyRelease.value;
    if (Platform.isAndroid) {
      if (targetRelease != null) {
        final compat = evaluateCompatibilityLocal(targetRelease);
        if (compat.direction == 'downgrade') {
          statusMessage.value = compat.recoveryInstructions;
          return false;
        }
      }
      _isInstalling = true;
      try {
        final result = await _channel.invokeMethod<bool>('installApk', {'filePath': targetPath});
        if (result == true) {
          statusMessage.value = 'Opening Android installer...';
          return true;
        }
        statusMessage.value = 'Could not launch Android installer.';
        return false;
      } on PlatformException catch (e) {
        debugPrint('[OTA] Android native install PlatformException: ${e.code} ${e.message}');
        statusMessage.value = e.message?.trim().isNotEmpty == true
            ? e.message!.trim()
            : 'Installer error (${e.code})';
        return false;
      } catch (e) {
        debugPrint('[OTA] Android native install invocation error: $e');
        statusMessage.value = 'Installer error: $e';
        return false;
      } finally {
        _isInstalling = false;
      }
    } else if (Platform.isWindows) {
      _isInstalling = true;
      try {
        return await _installWindowsUpdate(targetPath, targetTag: targetRelease?.tagName ?? 'unknown');
      } finally {
        _isInstalling = false;
      }
    }
    return false;
  }

  /// Windows in-place updater with automatic binary backup and rollback on copy failure.
  Future<bool> _installWindowsUpdate(String zipPath, {required String targetTag}) async {
    try {
      statusMessage.value = 'Extracting update...';
      final zipFile = File(zipPath);
      if (!await zipFile.exists()) return false;

      final updatesDir = await _getUpdatesDirectory();
      final stagingDir = Directory('${updatesDir.path}/staging');
      if (await stagingDir.exists()) {
        await stagingDir.delete(recursive: true).catchError((_) => stagingDir);
      }
      await stagingDir.create(recursive: true);

      final bytes = await zipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);

      for (final file in archive) {
        final outPath = '${stagingDir.path}/${file.name}';
        if (file.isFile) {
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          await outFile.writeAsBytes(file.content as List<int>);
        } else {
          await Directory(outPath).create(recursive: true);
        }
      }

      final exePath = Platform.resolvedExecutable;
      final appDir = File(exePath).parent.path;
      final rollbackDir = Directory('${updatesDir.path}/rollback/$_currentVersionTag');
      await rollbackDir.create(recursive: true);
      await _recordLocalReleaseState(targetTag: targetTag, rollbackVersion: _currentVersionTag);

      final runnerBat = File('${updatesDir.path}/update_runner.bat');
      final scriptContent = '''
@echo off
setlocal
echo Waiting for LifeOS to close...
timeout /t 2 /nobreak >nul

echo Backing up current version to "${rollbackDir.path}"...
xcopy "$appDir\\*" "${rollbackDir.path}\\" /E /Y /C /H /R /K >nul
if errorlevel 1 (
  echo Backup failed! Aborting update without modifying installed app.
  start "" "$exePath"
  exit /b 1
)

echo Applying release $targetTag to "$appDir"...
xcopy "${stagingDir.path}\\*" "$appDir\\" /E /Y /C /H /R /K >nul
if errorlevel 1 (
  echo Update copy failed! Rolling back to "${rollbackDir.path}"...
  xcopy "${rollbackDir.path}\\*" "$appDir\\" /E /Y /C /H /R /K >nul
)

echo Cleaning up staging...
rmdir /s /q "${stagingDir.path}" >nul

echo Restarting LifeOS...
start "" "$exePath"

(goto) 2>nul & del "%~f0"
''';

      await runnerBat.writeAsString(scriptContent);

      await Process.start(
        'cmd.exe',
        ['/c', runnerBat.path],
        mode: ProcessStartMode.detached,
      );

      exit(0);
    } catch (e) {
      debugPrint('[OTA] Windows in-place update error: $e');
      statusMessage.value = 'Update extraction failed';
      return false;
    }
  }

  /// Restores the previously backed-up Windows binary directory.
  Future<InstallResult> rollbackWindowsToPrevious() async {
    if (kIsWeb || !Platform.isWindows) {
      return const InstallResult(
        success: false,
        message: 'In-place binary rollback is only supported on Windows desktop. On Android, use adb install -r -d or reinstall the target APK after backing up data.',
        requiresManualAction: true,
      );
    }
    try {
      final updatesDir = await _getUpdatesDirectory();
      final rbVersion = _availableRollbackVersion;
      if (rbVersion == null || rbVersion.isEmpty) {
        return const InstallResult(
          success: false,
          message: 'No previous Windows binary backup available to roll back to.',
        );
      }
      final rbDir = Directory('${updatesDir.path}/rollback/$rbVersion');
      if (!await rbDir.exists()) {
        return InstallResult(
          success: false,
          message: 'Rollback backup directory missing: ${rbDir.path}',
        );
      }
      final exePath = Platform.resolvedExecutable;
      final appDir = File(exePath).parent.path;
      final bat = File('${updatesDir.path}/rollback_runner.bat');
      await bat.writeAsString('''
@echo off
setlocal
timeout /t 2 /nobreak >nul
xcopy "${rbDir.path}\\*" "$appDir\\" /E /Y /C /H /R /K >nul
start "" "$exePath"
(goto) 2>nul & del "%~f0"
''');
      await Process.start('cmd.exe', ['/c', bat.path], mode: ProcessStartMode.detached);
      exit(0);
    } catch (e) {
      return InstallResult(success: false, message: 'Rollback failed: $e');
    }
  }

  /// Cleans obsolete and orphan update artifacts from local device cache (preserves rollback/).
  Future<void> cleanupOldUpdates({String? preserveTag}) async {
    try {
      final dir = await _getUpdatesDirectory();
      if (!await dir.exists()) return;

      final files = await dir.list().toList();
      for (final entity in files) {
        if (entity is File) {
          final name = entity.uri.pathSegments.last;
          if (name == 'installed_state.json') continue;
          if (name.endsWith('.part')) {
            await entity.delete().catchError((_) => entity);
          } else if (preserveTag != null && !name.contains(preserveTag)) {
            await entity.delete().catchError((_) => entity);
          } else if (preserveTag == null && updateReadyRelease.value == null) {
            await entity.delete().catchError((_) => entity);
          }
        }
      }
    } catch (e) {
      debugPrint('[OTA] Storage cleanup error: $e');
    }
  }

  void dismissUpdateNotification() {
    updateReadyRelease.value = null;
  }
}
