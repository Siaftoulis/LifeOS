## LifeOS v2.0.4 (Build #93)

### Features
* **Instant Repeats From Disk**: The first play of a track still streams live, so the song starts at once. While those bytes go to the player, `proxyLiveAudio` writes the same bytes to `data/music_cache/.tee-<id>.part` and renames them to `<id>.mp4` when the stream ends whole, so YouTube is asked for the track only once. Every later play is served from that file with Range support, so it starts at once and works without YouTube. No second `yt-dlp` run and no extra bandwidth (`stream_cache_fill.go`).
* **Safe Copy**: A copy is taken only when the answer starts at byte 0 and ends at end of stream. A stopped, broken or short copy is deleted, never served.
* **Cache Size Cap**: The cache folder keeps a disk budget. `MUSIC_CACHE_MAX_MB` sets it (default 2000 MB, `0` turns filling off) and the oldest tracks are removed first. `MUSIC_CACHE_FILL=0` disables copying but keeps serving what is already on disk. One copy runs at a time per track, and the copy stops at 80 MB.

### Bug Fixes
* **Old Tracks With Wrong Artist, Album or Cover**: Records saved before the match check kept their wrong values. A new library scan (`metadata_repair.go`) sends every stored track through the same title/artist match and writes a new value only for a confirmed answer. A row without a match keeps its names and year, and only loses video tags like `(Official Video)`. A cover from Deezer or iTunes that no answer confirms is replaced with the picture of that exact YouTube video, so a cover of another song cannot stay. The daemon runs the scan once per rule version in the background after start, and `POST /api/v1/music/maintenance/repair-metadata` runs it on demand (`dry=1` only reports, `limit=N` caps the track count).
* **Wrong Artist, Album or Cover on a Track**: `EnrichMetadata` used the first Deezer/iTunes hit without checking it, so a search for one song could rename a track after a different song and attach a foreign cover. It now asks each service for 5 answers, compares title and artist word by word (`metadataMatches`) and keeps an answer only above a match score. A weak match is dropped and the YouTube title and artist stay. The year stays empty when unknown instead of showing the current year.
* **Artist Name Shown Twice or as a Channel Name**: A title like `Daft Punk - Get Lucky (Official Video)` now shows as title `Get Lucky` with artist `Daft Punk`. Search results also drop video tags, feature markers and channel suffixes (`- Topic`, `VEVO`).
* **First Play of a New Song Failed**: A cold YouTube stream resolve needs 5-20 seconds and the daemon sends no audio headers until it is done, so the player gave up on the first try (6s idle watchdog / 15s load timeout) and played on the second try, when the resolve was cached. `PlaybackController` now prepares the stream with `/api/v1/music/resolve?warm=1` before the player opens the URL, and the watchdog waits 12s idle / 25s total.
* **Fast Stream Preparation**: `/api/v1/music/resolve` accepts `warm=1` and skips the Deezer/iTunes lookup, so the pre-play request returns as soon as the stream URL is ready.
* **Host Saturation After One or Two Tracks**: Each track change could start 4-5 `yt-dlp` runs at once (stream resolve, 3 lookahead precaches, radio recommendations) with no limit. `ExecYtDlp` now allows 2 runs at a time and waits for a free slot with the caller's timeout. The host stays responsive, so music search keeps answering while music plays.
* **Search Results Overwritten by Older Answers**: Fast typing sent one search per pause and an older answer could replace the newest one. The dashboard now keeps a sequence number and applies only the answer of the latest query.
* **Search Without a Valid Session**: `/api/v1/music/search` is in the public auth allowlist, so a stale login token no longer returns 401 with no results. Search failures show a message and a Retry button.

---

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
