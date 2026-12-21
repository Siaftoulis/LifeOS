# LifeOS Versioning, Release Immutability, Upgrade & Rollback Policy

This document defines the authoritative versioning policy, historical audit findings, release immutability guarantees, upgrade/downgrade compatibility rules, and database rollback procedures for LifeOS.

## 1. Single Source of Truth

The single authoritative version definition is **`version.json`** at the repository root.

```json
{
  "product": "LifeOS",
  "version": "2.0.0",
  "build_number": 89,
  "channel": "stable",
  "api_version": 1,
  "min_compatible_version": "2.0.0",
  "components": {
    "client_drift_schema": 4,
    "backend_auth_schema": 2,
    "backend_system_schema": 1,
    "newpipe_bridge_version": "1.0.0"
  }
}
```

### Derived Files (Automatically Synced — Never Edit Manually)
Run `.\scripts\validate_version.ps1 -Sync` to propagate root `version.json` to:
- `.agent/version.json`
- `client/pubspec.yaml` (`version: X.Y.Z+BUILD`)
- `client/assets/version.json`
- `backend/host-daemon/web/version.json`

Run `.\scripts\validate_version.ps1` (without `-Sync`) in CI or locally to verify zero drift across every file and confirm no hardcoded product version literals exist in `backend/host-daemon/main.go`.

### Build-Time Injection (Go Daemon)
`deploy_server.ps1` injects version metadata directly into the `lifeos-linux` binary via `-ldflags`:
- `lifeos/host-daemon/internal/version.BuildVersion`
- `lifeos/host-daemon/internal/version.BuildNumberStr`
- `lifeos/host-daemon/internal/version.BuildCommitSHA`
- `lifeos/host-daemon/internal/version.BuildDate`
- `lifeos/host-daemon/internal/version.BuildChannel`

Priority order at runtime: **build-time `-ldflags`** → **`version.json` on disk** → **`0.0.0-unknown`**.

---

## 2. Semantic Versioning 2.0.0 Rules

Format: `MAJOR.MINOR.PATCH[-prerelease][+build]`

- **MAJOR:** Breaking API changes, removed modules/endpoints, incompatible auth/session contracts, breaking database schema incompatibilities, or architecture changes that break older clients.
- **MINOR:** Backward-compatible new modules, features, endpoints, or integrations.
- **PATCH:** Backward-compatible bug fixes, security fixes, performance improvements, minor UI tweaks, and internal refactors.
- **BUILD (`build_number`):** Monotonic integer incremented on every build/compilation/export. Never resets.

### Unlimited Numeric Components
There is **no upper limit** on MAJOR, MINOR, or PATCH:
- `1.0.9 < 1.0.10`
- `1.0.999 < 1.0.1000 < 1.0.10000`
- `1.9.0 < 1.10.0`
- `1.99.99 < 2.0.0`
- `2.100.10000` is valid.

Both the Go parser (`backend/host-daemon/internal/version/semver.go`) and Dart parser (`client/lib/core/update/semver.dart`) use arbitrary-precision integers (`math/big.Int` / `BigInt`) and strictly reject leading zeros (`01.0.0`, `1.02.0`, `1.0.003`), negative numbers, and malformed identifiers.

---

## 3. Historical Reconstruction Summary (188 Commits, `2026-05-30` to `2026-12-21`)

- **Repository status:** Complete history (non-shallow, `188` commits, `0` GitHub PRs, `61` GitHub Releases).
- **Earliest snapshot:** `b88ae23` (`2026-05-30`, pre-`pubspec.yaml` monorepo snapshot).
- **First tagged release:** `v1.0.0` (`7604878`, `2026-05-30`).
- **Tagging anomalies found:**
  - Mixed integer build tags (`v25`–`v30`, `v32`, `v34`–`v37`) interleaved with SemVer tags.
  - `pubspec.yaml` build number reset multiple times (`+25` → `+2` → `+3` → `+4` → `+1` → `+34`).
  - `v1.5.19` was skipped between `v1.5.18` (`Build #56`) and `v1.5.20` (`Build #58`).
  - `v1.2.0-zen-editor` (`2026-08-02`) appeared after `v1.3.0` (`2026-07-12`).
  - Prior to centralization, four files had drifted (`1.6.8+88`, `1.5.8+46`, `1.5.0+36`, hardcoded `"1.5.0"` in `/api/v1/ping`), and `github_update_fetcher.dart` referenced a wrong repository (`PanagiotisSiaf/LifeOS`).
- **Why `HEAD` (`003c9f6`) is `2.0.0` (Build #89):**
  - Published tag `v1.6.8` (Build #88, `5aea954`) is immutable and remains untouched.
  - Commits `98e736d` and `003c9f6` introduce breaking changes:
    1. Deleted standalone `server/` sync relay (`:8080`) and `/api/sync/push` + `CustomSyncManager`.
    2. Protected `/api/v1/gallery/*`, non-stream `/api/v1/music/*`, `prayers/favorites`, and `prayers/rule/*` with JWT auth (`401` unauthenticated).
    3. Removed localhost auto-ADMIN bypass and client offline login bypass (`offline_session_token`).
    4. Shortened JWT access TTL from `30d` to `1h` with `token_version` revocation + rotating refresh tokens and switched web OAuth from `localStorage` to `HttpOnly` cookies (older `v1.6.8` clients cannot auto-refresh).
    5. Restricted CORS from `*` to explicit origins and removed `email`/`role`/`status` from `/api/v1/auth/profiles`.
    6. Enforced 12-character password policy and removed hardcoded seed passwords.
  - Note: Under pure retroactive SemVer, `ad74a23` (`v32`/`v1.4.0`, global JWT auth gate) would also have been a MAJOR bump (`2.0.0` → current `3.0.0`). Because `v1.0.0`–`v1.6.8` are immutable published releases, we do **not** rewrite old tags; the authoritative next release version is **`2.0.0`**.

See `releases/history.json` for the complete verified immutable release ledger (real Git SHAs, dates, schema versions, and verified `v1.6.8` SHA-256 digests).

---

## 4. Release Immutability

Every published release is **immutable**:
- Never force-move, delete, or overwrite an existing `v*` tag to point at different code.
- If a release has a bug or broken asset, publish a new PATCH release.
- `releases/history.json` records `version`, `tag`, `commit_sha`, `release_date`, `channel`, `build_number`, `api_version`, schema versions, compatibility flags, and artifact SHA-256 digests. Missing historical checksums are intentionally omitted rather than fabricated.
- `release_and_deploy.ps1` rejects releasing any version whose Git tag already exists.
- CI (`audit-assets-integrity`) verifies tag == `version.json` == `.agent/version.json` == `client/assets/version.json` == `client/pubspec.yaml`.

---

## 5. Publishing a Release

1. Update `.agent/RELEASE_NOTES.md` (no emojis, accurate changes matching the target version).
2. Run:
   ```powershell
   .\scripts\validate_version.ps1 -Sync
   .\release_and_deploy.ps1 -Bump patch -Message "describe change"
   # Or -Bump minor / -Bump major / -Version 2.0.0
   ```
3. The script validates immutability, syncs all derived version files, builds & deploys Web + Linux daemon with `-ldflags`, commits, creates an annotated tag `vX.Y.Z`, and pushes to GitHub (triggering `.github/workflows/release.yml` to build Android APK, Windows ZIP, and `SHA256SUMS.txt`).
4. After CI completes, record the published artifact SHA-256 checksums and commit SHA in `releases/history.json`.

---

## 6. Version Reporting & Update API

| Endpoint | Auth | Purpose |
|---|---|---|
| `GET /api/v1/ping` | Public | Health + live `version`, `build_number`, `channel`, `api_version`, `commit_sha` |
| `GET /api/v1/system/version` | Public | Full central manifest + `release_state.json` (`installed`, `previous`, `rollback_snapshot`) |
| `GET /api/v1/system/updates/latest?refresh=true` | Public | Latest immutable release metadata + cached flags + SHA-256 |
| `GET /api/v1/system/updates/releases` | Public | List of immutable releases for upgrade/downgrade selection |
| `GET /api/v1/system/updates/compatibility?target=X&current=Y&platform=P` | Public | Safety evaluation (API, schema, breaking, OS constraints) |
| `GET /api/v1/system/updates/download?asset=apk\|zip&version=vX.Y.Z` | Public | Download & SHA-256 verify a specific immutable release |
| `GET /api/v1/system/updates/snapshots` | ADMIN JWT | List backend SQLite rollback snapshots |
| `POST /api/v1/system/updates/snapshot` | ADMIN JWT | Create online WAL-safe SQLite (`VACUUM INTO`) snapshot |
| `POST /api/v1/system/updates/rollback` | ADMIN JWT | Verify SHA-256, create safety snapshot, and restore snapshot atomically |

---

## 7. Upgrade, Downgrade & Rollback Procedures

### Upgrade
1. Client checks `GET /api/v1/system/updates/latest` or `releases`.
2. Compatibility check runs (`GET /api/v1/system/updates/compatibility`).
3. Download validates artifact size and SHA-256 digest (when recorded in `releases/history.json`).
4. On Windows, `update_runner.bat` backs up the existing installation to `<updatesDir>/rollback/<currentTag>/` before copying new binaries and restores it automatically if copying fails.

### Downgrade
1. Explicit target release is selected (never automatic).
2. Compatibility check **blocks** downgrade if:
   - Target artifact is unavailable.
   - API version mismatches.
   - Database schema downgrade is irreversible (no reversible migration).
   - Cross-major downgrade lacks explicit confirmation + backup.
3. **Platform-specific behavior:**
   - **Windows desktop:** Supports downloading an older immutable ZIP, backing up the current app folder, installing, or restoring `<updatesDir>/rollback/<prev>/` via the **Rollback** button in Settings → System & OTA Updates.
   - **Android:** Android `PackageInstaller` rejects in-place downgrades when `versionCode` is lower. To downgrade on Android, sync/back up local Drift data first, verify the APK SHA-256, then run `adb install -r -d lifeos-vX.Y.Z.apk` (or uninstall and install the older APK). The client surfaces these exact instructions instead of failing silently.
   - **Backend Linux daemon:** Create a snapshot (`POST /api/v1/system/updates/snapshot`) before upgrading/downgrading. Roll back using `POST /api/v1/system/updates/rollback` with `{"snapshot_id": "..."}` and restart `lifeos-host-daemon`.

---

## 8. Database Migration Safety

- Client Drift schema version is tracked manually in `client/lib/database/database.dart` (`schemaVersion => 4`) and mirrored in root `version.json`.
- Backend SQLite snapshots use `VACUUM INTO` (WAL-mode safe, consistent online copy) stored under `./data/release_snapshots/<snapshot_id>/dbs/` with a SHA-256 `manifest.json`.
- Before any rollback overwrites live databases, `SnapshotManager.RollbackToSnapshot`:
  1. Verifies SHA-256 checksums of every DB and config file in the target snapshot.
  2. Refuses immediately without touching live data if any checksum fails.
  3. Creates a **pre-rollback safety snapshot** of the current live databases so even an unwanted rollback can be undone.
  4. Removes stale `-wal`/`-shm` sidecars and performs atomic `os.Rename`.
- Never delete or overwrite user databases automatically.

---

## 9. Troubleshooting Failed Updates

- **Version drift error in CI:** Run `.\scripts\validate_version.ps1 -Sync` and commit the updated derived files.
- **Duplicate tag error:** Published releases are immutable. Bump to a new version instead of reusing a tag.
- **Checksum mismatch on download:** Delete the cached file under `./data/updates/` (server) or `<updatesDir>` (client) and retry downloading from the official GitHub release.
- **Rollback refused due to checksum mismatch:** Do not bypass integrity checks. Choose another verified snapshot from `GET /api/v1/system/updates/snapshots`.
- **Android won't install older APK:** Expected OS behavior when `versionCode` decreases; use `adb install -r -d` or back up, uninstall, and reinstall.
- **Daemon won't start after downgrade:** Restore the matching pre-upgrade snapshot via `manifest.json` under `/var/lib/lifeos-host-daemon/data/release_snapshots/` and restart `systemctl restart lifeos-host-daemon`.
