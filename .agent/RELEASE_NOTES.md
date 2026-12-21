## LifeOS v2.0.0 (Build #89)

### Breaking Changes
* **Auth and Session Hardening (#13, #15, #18, #22)**: Access JWTs now expire after 1 hour with `token_version` revocation and 30-day rotating hashed refresh tokens (`/api/v1/auth/refresh`, `/api/v1/auth/logout`). Web OAuth moved from `localStorage` to `HttpOnly; SameSite=Lax` cookies. Older clients (`v1.6.8` and earlier) do not auto-refresh expired 1-hour tokens and must be updated.
* **Narrowed Public Allowlist and Restricted CORS (#19, #20, #23)**: `/api/v1/gallery/*`, non-stream `/api/v1/music/*` routes, `/api/v1/prayers/favorites`, and `/api/v1/prayers/rule/*` now require JWT authentication. Wildcard CORS was replaced with an explicit origin allowlist (`https://pds-laptop-old.husky-forel.ts.net`, `localhost`, `127.0.0.1`), and `/api/v1/auth/profiles` no longer exposes `email`, `role`, or `status`.
* **Localhost and Offline Login Bypasses Removed (#13, #18)**: Removed automatic ADMIN elevation on loopback requests and removed the client offline login fallback (`offline_session_token`).
* **Removed Standalone Sync Relay**: Deleted the legacy `server/` Go sync relay (`:8080`), dead `/api/sync/push` endpoint, `CustomSyncManager`, `sync_interceptor.dart`, and unused `telemetry_service.dart`.

### 1. Security Hardening (Backend & Client)
* **Password Policy and Initial Admin Seed (#14, #15)**: Enforced minimum 12-character passwords (max 72 bytes, blocklist check, username exclusion) with bcrypt cost 12 across user creation, updates, and password changes. Removed hardcoded seed passwords (`1897` / `1234`) and boot-time resets; fresh databases generate a random password saved to `data/initial_admin_password` (`0600`) with `must_change_password = 1`.
* **Brute-Force Protection and Audit Log (#16)**: Removed trusted-peer bypasses on login and registration. Added persistent SQLite exponential backoff (`login_throttle`), bounded rate limiting, dummy bcrypt verification on unknown users, and admin-only `GET /api/v1/auth/audit`.
* **HMAC Secret Hardening (#21)**: Removed the hardcoded HMAC fallback and switched to `HMAC_SECRET` env or a persisted 32-byte random secret in `data/hmac_secret` (`0600`).
* **Per-User Gallery Isolation (#19)**: Scoped all gallery upload, listing, metadata, delete, thumbnail, and stream operations by authenticated `user_id` with path traversal sanitization on `device_id` and private cache headers.
* **TLS 1.3 Readiness (#17)**: Enforced `tls.VersionTLS13` minimum when `TLS_CERT_FILE` and `TLS_KEY_FILE` are configured (LAN certificate provisioning remains separate).
* **Security Headers**: Added `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, and HSTS on HTTPS responses.

### 2. Centralized Version Management, Upgrade, Downgrade & Rollback
* **Single Source of Truth**: Introduced root `version.json`, immutable release ledger `releases/history.json`, and `scripts/validate_version.ps1` (`-Sync` and CI drift checks) synchronizing `.agent/version.json`, `client/pubspec.yaml`, `client/assets/version.json`, and `backend/host-daemon/web/version.json`.
* **Arbitrary-Precision SemVer 2.0.0**: Implemented Go (`math/big.Int`) and Dart (`BigInt`) parsers/comparators supporting unlimited numeric components (`1.0.999 < 1.0.1000`, `2.100.10000`) while rejecting leading zeros and invalid formats.
* **Build-Time Daemon Metadata**: Replaced hardcoded `"1.5.0"` in `/api/v1/ping` with `-ldflags`-injected version, build number, commit SHA, channel, and API version. Added `/api/v1/system/version`, `/api/v1/system/updates/releases`, and `/api/v1/system/updates/compatibility`.
* **Release Immutability & SHA-256 Verification**: Enforced immutable Git tags in `release_and_deploy.ps1` and verified SHA-256 checksums for cached/downloaded artifacts in both daemon and client.
* **Safe Downgrade & Rollback**: Added compatibility checks blocking unsafe API mismatches, irreversible database schema downgrades, and unconfirmed cross-major downgrades. Added WAL-safe online SQLite (`VACUUM INTO`) snapshot/rollback endpoints (admin-only JWT) with pre-rollback safety snapshots, Windows automatic binary backup/rollback during updates, and explicit Android `versionCode` downgrade guidance (`adb install -r -d` or backup/reinstall).

### 3. Unified Sync Outbox & YouTube Music Streaming
* **Single Sync Engine**: Consolidated client offline syncing on `SyncOutbox` backed by the Drift `sync_queue` table with deduplication, 2xx status validation, PK collision avoidance, 500-row / 2 MB bounds (pausing drops while awaiting login), and WebSocket sync pointed at `/api/markdown/collab?doc_id=vault_sync`.
* **Uncached YouTube Music Streaming**: Removed the 403-trapped raw InnerTube tier in favor of `newpipe-bridge` with direct `yt-dlp` escalation on HTTP 403 and singleflight deduplication. Validated `proxy` query parameters, filtered upstream headers, and sanitized client error responses.
* **Client Dependencies & UI**: Added `superwallkit_flutter: 2.10.0`, updated `lock_screen_overlay.dart` and `zen_presence_overlay.dart`, fixed `GitHubUpdateFetcher` repository reference, and added release selection and rollback UI to `SystemUpdatesWidget`.
