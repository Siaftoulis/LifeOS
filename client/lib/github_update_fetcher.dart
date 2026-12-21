import 'core/update/ota_update_service.dart';

/// Legacy wrapper preserved for backwards compatibility.
/// Delegates to [OtaUpdateService], which uses the correct repository
/// (`Siaftoulis/LifeOS`) and strict SemVer 2.0.0 parsing.
class GitHubUpdateFetcher {
  static Future<String?> fetchLatestVersionTag() async {
    final latest = await OtaUpdateService.instance.fetchLatestRelease();
    return latest?.tagName;
  }
}
