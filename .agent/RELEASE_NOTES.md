## LifeOS v1.6.8 (Build #88)

### 1. Αξιοπιστία Αναπαραγωγής & Crossfade / Gapless Transitions (Client)
* **Επιβεβαιωμένο Standby Preload (#9)**: Το `_preloadedUrl` στο `PlaybackEngine` καταχωρίζεται πλέον μόνο αφού ολοκληρωθεί επιτυχώς η φόρτωση της πηγής και ο standby player επιβεβαιώσει κατάσταση `ready` ή `buffering` (`isStandbyReadyFor`). Σε αποτυχία προφόρτωσης εκτελείται καθαρό fallback σε κανονικό `playAt()` αντί για σιωπή στο τέλος του κομματιού.
* **Καθαρή Ακύρωση Crossfade & Προστασία από State Races (#7, #10)**: Το `_cancelCrossfade()` σταματά άμεσα τον standby player, επαναφέρει την ένταση στον ενεργό player και ακυρώνει εκκρεμή tick callbacks μέσω monotonic token (`_crossfadeGen`). Τα `onSwapped` callbacks προστατεύονται με `_playToken` ώστε καθυστερημένα callbacks να μην αλλοιώνουν το `currentIndex` και το `_isCrossfadingTrack` να μη μένει κολλημένο σε `true`.
* **Διατήρηση Repeat-One Μετά από Player Swaps (#10)**: Η ρύθμιση `LoopMode.one` αποθηκεύεται στο `PlaybackEngine` και επανεφαρμόζεται αυτόματα σε κάθε εναλλαγή player, crossfade ή `setUrl`.
* **Ορατά Σφάλματα Αναπαραγωγής, Timeout & Auto-Skip (#8)**: Εφαρμόστηκε ανώτατο όριο φόρτωσης 15 δευτερολέπτων στο `setUrl`, fail-fast watchdog, ένα αυτόματο client retry για απομακρυσμένα streams, και αυτόματη μετάβαση στο επόμενο κομμάτι (έως 2 διαδοχικές φορές) όταν μια πηγή αποτύχει. Το `isPlaying` δεν αναφέρει πλέον ψευδώς `true` μετά από αποτυχημένη φόρτωση, ενώ τα σφάλματα εμφανίζονται στο Mini Player, στο Music Dashboard (SnackBar με Retry) και στο Now Playing Sheet.
* **Διόρθωση Cold-Start Vault Playback URL (#6)**: Το vault-seed fallback στο `togglePlayPause()` χρησιμοποιεί πλέον `/api/v1/music/stream/?id=...` αντί του path-style URL που επέστρεφε HTTP 400.

### 2. Backend Streaming, MIME Detection, 403 Re-Resolve & Bridge Hardening
* **Αυτόματη Ανανέωση σε Expired / 403 Upstream Streams (#12)**: Σε upstream `401/403/410/429`, το `HandleYTStream` διαγράφει αμέσως το παλιό entry από το `StreamCache`, εκτελεί 1 αυτόματο re-resolve και retry, και αν αποτύχει εκ νέου επιστρέφει `502` με header `X-Stream-Error: upstream-<code>`. Το cache TTL μειώθηκε σε μέγιστο 4 ωρών (ή νωρίτερα βάσει του signed `expire` parameter).
* **Ακριβές Audio MIME Sniffing για Opus/WebM (#11)**: Το `proxyLiveAudio` ανιχνεύει πλέον magic bytes στο πρώτο chunk, διατηρεί έγκυρα upstream `audio/*` headers και χρησιμοποιεί `Itag`/`StreamType` (`audio/webm; codecs="opus"` για Opus itag 251/250/249, `audio/mp4` για AAC itag 140/139/141). Αντικαταστάθηκε η κατάληξη `stream.m4a` με ουδέτερο `stream` στα client endpoints.
* **Διαχείριση Διεργασίας & Backoff για NewPipe Bridge (#10)**: Η διεργασία JVM γίνεται πλέον reap σε goroutine (`cmd.Wait()`), τερματίζεται αν δεν απαντήσει εντός 5s, και εφαρμόζεται exponential backoff (2s-30s) με negative cache ώστε διαδοχικά αιτήματα να μην κολλάνε ανά 5s.
* **Backwards Compatibility στο `/api/v1/music/stream/` (#6)**: Το `HandleGetStream` υποστηρίζει πλέον τόσο `?id=<id>` όσο και legacy `/api/v1/music/stream/<id>[.ext]`.

### 3. Διόρθωση Μετρητή Τραγουδιών στις Playlists (#2)
* **Άμεση Ανανέωση Μετρητών**: Τα `addTrackToPlaylist` και `removeTrackFromPlaylist` ανανεώνουν πλέον τη λίστα playlists στον client, ενώ το backend υπολογίζει ζωντανά το `track_count` από το `playlist_tracks`, ευθυγραμμίζει το όριο `LIMIT 100` στα στατιστικά smart playlists και καθαρίζει τις εγγραφές κατά τη διαγραφή τραγουδιού.

---

### English Summary
* **Confirmed Standby Preloading (#9)**: `PlaybackEngine` now publishes `_preloadedUrl` only after `_loadSource` succeeds and the standby player reports `ready`/`buffering` (`isStandbyReadyFor`), falling back to `playAt` instead of playing silence when preload fails.
* **Crossfade Cancellation & Race Guards (#7, #10)**: `_cancelCrossfade` silences the standby player, restores active volume, and guards ticks and `onSwapped` callbacks with monotonic tokens so rapid skips never cause overlapping audio, stale `currentIndex`, or stuck auto-advance.
* **Repeat-One Persistence (#10)**: Stored repeat-one state inside both IO and Web engines and reapplied it automatically across every player swap and `setUrl`.
* **Visible Playback Errors, Timeouts & Auto-Skip (#8)**: Enforced 15s load timeouts, fail-fast watchdog, single remote stream retry, max 2 consecutive auto-skips, accurate play/pause state on failed loads, and error indicators in Mini Player, Dashboard SnackBar (with Retry), and Now Playing Sheet.
* **Vault-Seed Stream URL Fix (#6)**: Fixed cold-start vault fallback URL to use `?id=...` and added path-style fallback support in Go `HandleGetStream`.
* **Upstream 403 Cache Eviction & Re-Resolve (#12)**: Evicts stale cache entries on upstream `401/403/410/429`, automatically re-resolves and retries once, caps cache TTL to 4h (respecting signed `expire`), and returns `502` with `X-Stream-Error` on persistent failure.
* **Accurate Opus/WebM MIME Detection (#11)**: Added magic-byte sniffing and `Itag`/`StreamType` MIME resolution in `proxyLiveAudio`, preserved concrete upstream `audio/*` types, and neutralized `.m4a` URL suffixes.
* **Bridge Reaping & Exponential Backoff (#10)**: Reaped `newpipe-bridge` child processes via `cmd.Wait()`, killed unresponsive spawns, and added exponential backoff (2s-30s) with negative caching.
* **Playlist Track Counter Sync (#2)**: Refreshed playlists after add/remove mutations on client, computed live `track_count` in Go handlers, aligned smart playlist `LIMIT 100` stats, and cleaned up `playlist_tracks` on track deletion.
