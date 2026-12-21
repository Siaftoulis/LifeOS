## LifeOS v2.0.2 (Build #91)

### Bug Fixes
* **Startup Crash on Remembered Session Restore (#24)**: Fixed a fatal `Null check operator used on a null value` crash inside `ApiClient.instance` during startup when restoring a remembered session on Android, Windows, or Web. `AppInitializer.initialize()` now constructs `ApiClient` and attaches `SyncOutbox` before calling `AuthService.instance.initSession()`.
* **Defensive Session Guards**: Added `ApiClient.hasInstance` guards in `AuthService` (`initSession`, `login`, `validateSession`, `tryOAuthToken`, `restoreSession`) and handled native startup when only a `refresh_token` is present without an access token.
* **Version JSON UTF-8 Encoding Fix**: Wrote `version.json` and derived version manifests as UTF-8 without BOM in PowerShell scripts (`scripts/validate_version.ps1`, `release_and_deploy.ps1`), stripped BOM defensively in Go manifest loading so `/api/v1/ping` reports `api_version: 1`, and removed the hardcoded `"2.0.0"` assertion from `TestRepositoryManifestAndImmutableLedger`.
* **CI Regression Coverage**: Included `startup_initialization_test.dart` in the release pipeline unit test suite.
