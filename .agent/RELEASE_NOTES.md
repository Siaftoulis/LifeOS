## LifeOS v2.0.3 (Build #92)

### Bug Fixes
* **Stale or Broken Stream Cache File Served as a Track**: `serveYTStreamByID` trusted any file in `data/music_cache`. A half-written file, an expired download or a saved HTML/JSON error page was served as audio, so the client waited on a track that never came (the 30s remote load timeout) instead of resolving a live stream. The on-disk copy is now used only when it is larger than 50 KB, at most 7 days old and starts like audio. Otherwise it is deleted and the request resolves a live stream.
* **64-Byte Audio Sniff**: The validity check reads 64 bytes, not 16, because an MP4 can carry a `free`/`wide` box before `ftyp`. A 16-byte read deleted valid files.
* **Regression Coverage**: Added `TestCachedStreamFileUsable` with cases for a whole WebM file, a short file, an HTML page, a JSON error page, an old file and an MP4 with a leading box.

---

## LifeOS v2.0.2 (Build #91)

### Bug Fixes
* **Startup Crash on Remembered Session Restore (#24)**: Fixed a fatal `Null check operator used on a null value` crash inside `ApiClient.instance` during startup when restoring a remembered session on Android, Windows, or Web. `AppInitializer.initialize()` now constructs `ApiClient` and attaches `SyncOutbox` before calling `AuthService.instance.initSession()`.
* **Defensive Session Guards**: Added `ApiClient.hasInstance` guards in `AuthService` (`initSession`, `login`, `validateSession`, `tryOAuthToken`, `restoreSession`) and handled native startup when only a `refresh_token` is present without an access token.
* **Version JSON UTF-8 Encoding Fix**: Wrote `version.json` and derived version manifests as UTF-8 without BOM in PowerShell scripts (`scripts/validate_version.ps1`, `release_and_deploy.ps1`), stripped BOM defensively in Go manifest loading so `/api/v1/ping` reports `api_version: 1`, and removed the hardcoded `"2.0.0"` assertion from `TestRepositoryManifestAndImmutableLedger`.
* **CI Regression Coverage**: Included `startup_initialization_test.dart` in the release pipeline unit test suite.
