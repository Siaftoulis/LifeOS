# AGENTS.md

LifeOS — self-hosted, offline-first Flutter + Go monorepo (Windows client primary, Android, Web portal, Tailscale mesh). Read `.agent/AGENTS.md` too — it holds binding architecture rules (one daemon `/api/v1/<domain>`, local-first Drift, feedback-loop questions after building features).

## Layout & ownership

- `client/` — Flutter app (Android + Windows + Web). Entry: `lib/main.dart`. All Dart lives here.
- `backend/host-daemon/` — THE backend: single Go daemon, all `/api/v1/*` routes (≈34 modules), SQLite per domain, serves the Flutter web build at `/`. Listeners: tailnet `:50051`, funnel localhost `:50052`. Error-prone entry: `main.go` (auth-gate allowlist at ~line 202).
- `data/` — stale DB copies from an older layout; the daemon's live data is `backend/host-daemon/data/`.
- `vault/` — Obsidian docs (specs per module in `vault/02 - Technical Specs/<Module>/` — read these before extending a module).
- `appflowy_repo/`, `aves_repo/`, `native_yrs/` — vendored upstream repos. **Do not edit.** They are the sole source of pre-existing `flutter analyze` errors.
- `backend/newpipe-bridge/` — Java Gradle bridge (YouTube streams), at `127.0.0.1:18785`.

## Commands

- Flutter is pinned to **3.44.9** (scoop). Do not upgrade to 3.47+ — `appflowy_editor 1.5.2` breaks there.
- Drift codegen (after schema/DAO edits — generated files ARE committed, must be committed too):
  `dart run build_runner build --delete-conflicting-outputs` (in `client/`)
- Schema version is manual: `client/lib/database/database.dart` `schemaVersion` + `onUpgrade`.
- Analyze: `flutter analyze` shows ~1.8k pre-existing issues; filter — errors outside `appflowy_repo/` are the real signal.
- Go: `go build .` / `go test ./...` in `backend/host-daemon`; cross-compile with `GOOS=linux GOARCH=amd64 CGO_ENABLED=0`.

## Deploy to server (pds-laptop-old) & Professional Automated Release

- **1-Command Automated Pipeline**: Run `.\release_and_deploy.ps1 -Bump patch|minor|none -Message "..."`
  - Automatically bumps version in `client/pubspec.yaml` and `.agent/version.json`.
  - Builds Web (`--no-wasm-dry-run` wrapped so it never aborts) & Linux daemon binaries (`lifeos-linux`).
  - Deploys Web & Linux daemon to `pds-laptop-old` over Tailscale SSH, restarts `lifeos-host-daemon`, and verifies live URL `https://pds-laptop-old.husky-forel.ts.net/`.
  - Commits to Git, tags `vX.Y.Z`, and pushes to GitHub `main` + tag.
  - Automatically triggers GitHub Actions CI/CD to compile Android APK & Windows ZIP!
  - Automatically refreshes the host daemon's update cache.
- `deploy_server.ps1` can still be run directly for server-only deploys without bumping/tagging.
- **Gotcha:** `tailscale ssh` requires interactive human approval if the Tailscale SSH session expires — it prints `To authenticate, visit: https://login.tailscale.com/a/...` and hangs. Open the URL to approve.

## Release (GitHub Actions)

- Workflow `.github/workflows/release.yml` triggers on any `v*` tag: builds Android APK + Windows ZIP, publishes release with body from `.agent/version.json` `build_number`.
- Handled automatically by `release_and_deploy.ps1`.
- **Gotcha:** workflow MUST keep `flutter-version: '3.44.9'` pinned in `subosito/flutter-action` (both jobs) — unpinned stable is 3.47 which breaks the build.
- **Gotcha:** never re-add `flutter create`/`flutter pub add` steps to the workflow — re-resolving deps on the runner breaks the build. `android/`, `windows/`, `pubspec.lock` are committed; runners only `flutter pub get`.
- **Gotcha:** `client/android/gradle/wrapper/gradle-wrapper.jar` is git-ignored by `client/android/.gitignore` but must stay tracked (was force-added) or runner builds fail.
- **Rule (Iron Law — Release Notes):** On EVERY release, `.agent/RELEASE_NOTES.md` MUST be updated with fresh, accurate, and strictly relevant release notes reflecting the EXACT changes made, without emojis. Stale notes or placeholders are strictly forbidden. The CI pipeline reads this file directly for the official GitHub Release notes.
- After a failed release: fix, push, delete+recreate the tag (`git push origin --delete vX.Y.Z`), re-push. `gh run list` may lag a few seconds after tag push.

## Music module specifics

- Backend: `backend/host-daemon/internal/music/` (tracks/search/download/ytstream/lyrics in `media.db`, `data/media/music/<artist>/<title> [id].mp3`, stream cache `data/music_cache/<id>.mp4` with HTTP 206 + CORS).
- Client: `client/lib/presentation/widgets/media_hub/music_library/`; repository `MusicRepository` in `client/lib/core/domain_repositories.dart` (multi-repo file — keep adding features there or its siblings).
- DSP: `client/lib/core/audio_dsp_service.dart` — Windows applies `af` filter string via libmpv FFI on all live mpv handles (`audio_dsp_native.dart`, Windows-only; hacks media_kit internal temp-file handle registry — fail silently, keep it defensive). Android uses `AndroidEqualizer` from just_audio.
- Offline device downloads: Drift table `OfflineMusicTracks` + files in `getApplicationDocumentsDirectory()/music_offline/`; platform split via conditional export pattern (`offline_music_download.dart` → `_io.dart` / `_web.dart`).
- **Gotcha:** importing `database/database.dart` into any file using domain `MusicTrack` requires `hide MusicTrack` (Drift generates a same-named class).
- **Web Music Support (2026-09):** Music playback is supported in the web portal via HTTP audio streaming (`proxy=true` on `/api/v1/music/ytstream/` or `/api/v1/music/stream/`) and `just_audio_web`. Native DSP and hardware EQ remain native-only (Windows/Linux/Android).

## Other gotchas

- `vault/` files get touched by background watchers/sync agents constantly — inspect `git status` and stage only intended files when committing.
- Sync: there is exactly ONE sync engine — the outbox queue driven by `client/lib/api_client.dart` (`initQueue` + `post` + `_flushQueue`), stored in the Drift `sync_queue` table through `client/lib/database/sync_outbox.dart`. It buffers failed writes and retries every 15s. Limits: 500 rows and 2 MB, oldest dropped with a log line — but dropping is paused while the login token is refused, so no command is lost until the next login. A fast repeat of the same call (same endpoint and body, inside 5s) is stored once, not twice. Permanent 4xx answers (all but 401/408/429) are not queued and are dropped from the queue with a log line, so one bad write cannot block the rest. On 401 the replay asks `AuthService.renewToken()` for a fresh saved token and retries the row once; the daemon has no refresh endpoint and its JWTs live 30 days, so `renewToken()` can only re-read a token saved after a new login — it cannot mint one. If the token is still refused, the rows stay queued with size limits paused, one clean log line says sync waits for the next login, and replay resumes by itself after login. Do not add a second one.

API auth: every `/api/*` path needs JWT except the public allowlist in `main.go` (currently includes ALL `/api/v1/music/*` — unauthenticated by design, keep in mind, don't silently break the web portal's no-auth music embeds).
- Client connects to the daemon over `daemonUrl` (local discovery list in `client/lib/api_client.dart`); on web it's same-origin.