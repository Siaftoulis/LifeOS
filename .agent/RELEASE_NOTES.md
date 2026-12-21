## LifeOS v2.0.1 (Build #90)

### Bug Fixes
* **Startup Crash on Remembered Session Restore (#24)**: Fixed a fatal `Null check operator used on a null value` crash inside `ApiClient.instance` during startup when restoring a remembered session on Android, Windows, or Web. `AppInitializer.initialize()` now constructs `ApiClient` and attaches `SyncOutbox` before calling `AuthService.instance.initSession()`.
* **Defensive Session Guards**: Added `ApiClient.hasInstance` guards in `AuthService` (`initSession`, `login`, `validateSession`, `tryOAuthToken`, `restoreSession`) and handled native startup when only a `refresh_token` is present without an access token.
* **CI Regression Coverage**: Added `startup_initialization_test.dart` covering session restore before `ApiClient` initialization to the release pipeline test suite.
