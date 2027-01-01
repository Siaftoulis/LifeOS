package music

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Injectable hooks for unit tests.
var (
	resolveAudioStreamFn         = ResolveAudioStream
	resolveAudioStreamReliableFn = ResolveAudioStreamReliable
	isGoogleVideoURLFn           = defaultIsGoogleVideoURL
	enrichMetadataWithHintFn     = EnrichMetadataWithHint
	googleVideoChunkSize   int64 = 2 * 1024 * 1024
	upstreamHTTPClient           = &http.Client{
		Transport: &http.Transport{
			Proxy: http.ProxyFromEnvironment,
			DialContext: (&net.Dialer{
				Timeout:   5 * time.Second,
				KeepAlive: 30 * time.Second,
			}).DialContext,
			TLSHandshakeTimeout:   5 * time.Second,
			MaxIdleConns:          128,
			MaxIdleConnsPerHost:   16,
			MaxConnsPerHost:       64,
			IdleConnTimeout:       60 * time.Second,
			ResponseHeaderTimeout: 10 * time.Second,
		},
	}
)

func lookupLocalLibraryTrack(ctx context.Context, id string) (string, os.FileInfo, bool) {
	if DB == nil || id == "" {
		return "", nil, false
	}
	var filePath string
	err := DB.QueryRowContext(
		ctx,
		"SELECT file_path FROM music_tracks WHERE (id = ? OR yt_dlp_id = ?) AND file_path != '' LIMIT 1",
		id, id,
	).Scan(&filePath)
	if err != nil || filePath == "" {
		return "", nil, false
	}
	stat, statErr := os.Stat(filePath)
	if statErr != nil || stat.IsDir() || stat.Size() <= 0 {
		return "", nil, false
	}
	return filePath, stat, true
}

func sniffLocalAudioStreamType(filePath string) string {
	switch strings.ToLower(filepath.Ext(filePath)) {
	case ".flac":
		return "FLAC"
	case ".mp3":
		return "MP3"
	case ".m4a", ".mp4", ".aac":
		return "M4A"
	case ".opus":
		return "OPUS"
	case ".ogg":
		return "OGG"
	case ".webm":
		return "WEBM"
	case ".wav":
		return "WAV"
	default:
		return "LOCAL"
	}
}

func serveLocalLibraryTrack(w http.ResponseWriter, r *http.Request, id string) bool {
	filePath, stat, ok := lookupLocalLibraryTrack(r.Context(), id)
	if !ok {
		return false
	}
	file, err := os.Open(filePath)
	if err != nil {
		log.Printf("music local library open %s failed: %v", id, err)
		return false
	}
	defer file.Close()

	buf := make([]byte, 512)
	n, _ := file.Read(buf)
	_, _ = file.Seek(0, 0)
	if contentType := sniffMagicAudioContentType(buf[:n]); contentType != "" {
		w.Header().Set("Content-Type", contentType)
	}
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Cache-Control", "private, max-age=3600")
	http.ServeContent(w, r, filepath.Base(filePath), stat.ModTime(), file)
	return true
}

// HandleResolveStreamURL returns a JSON response containing the stream endpoint URL and starts caching.
func HandleResolveStreamURL(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if id == "" {
		http.Error(w, `{"error":"Missing video id"}`, http.StatusBadRequest)
		return
	}
	if !isValidMediaID(id) {
		http.Error(w, `{"error":"Invalid video id"}`, http.StatusBadRequest)
		return
	}

	cacheOnly := r.URL.Query().Get("cache_only") == "1"
	metadataOnly := r.URL.Query().Get("metadata_only") == "1"
	ip := clientIP(r)

	// Lightweight sub-ms cache checks and metadata lookups use the generous
	// fastMetaRateLimiter so rapid cover swiping / skipping never triggers HTTP 429.
	if cacheOnly || metadataOnly {
		if !fastMetaRateLimiter.allow(ip) {
			w.Header().Set("Retry-After", "1")
			http.Error(w, `{"error":"Too many requests"}`, http.StatusTooManyRequests)
			return
		}
	}

	// Serve tracks already stored in the daemon's local library immediately
	// without invoking YouTube stream resolution or background prefetch.
	if localPath, _, ok := lookupLocalLibraryTrack(r.Context(), id); ok {
		if !cacheOnly && !metadataOnly && !fastMetaRateLimiter.allow(ip) {
			w.Header().Set("Retry-After", "1")
			http.Error(w, `{"error":"Too many requests"}`, http.StatusTooManyRequests)
			return
		}
		var enrichedCover, enrichedAlbum, enrichedGenre string
		var enrichedYear int
		if DB != nil {
			_ = DB.QueryRowContext(r.Context(),
				"SELECT album, genre, year, COALESCE(NULLIF(thumbnail, ''), thumbnail_url, '') FROM music_tracks WHERE id = ? OR yt_dlp_id = ? LIMIT 1",
				id, id,
			).Scan(&enrichedAlbum, &enrichedGenre, &enrichedYear, &enrichedCover)
		}
		resp := map[string]any{
			"url":             SignStreamURL(fmt.Sprintf("/api/v1/music/stream/?id=%s", id), id, 4*time.Hour),
			"stream_type":     sniffLocalAudioStreamType(localPath),
			"is_cached":       true,
			"disk_cached":     true,
			"local_library":   true,
			"stream_resolved": true,
		}
		if enrichedCover != "" {
			resp["cover_art_url"] = enrichedCover
		}
		if enrichedAlbum != "" {
			resp["album"] = enrichedAlbum
		}
		if enrichedGenre != "" {
			resp["genre"] = enrichedGenre
		}
		if enrichedYear > 0 {
			resp["year"] = enrichedYear
		}
		json.NewEncoder(w).Encode(resp)
		return
	}

	// Fast disk-cache check for hybrid clients: returns in ~1ms without invoking
	// newpipe-bridge or yt-dlp so new songs can stream directly from the device.
	cacheFilePath, pathErr := safeCacheFilePath(getCacheDir(), id)
	if pathErr != nil {
		http.Error(w, `{"error":"Invalid video id"}`, http.StatusBadRequest)
		return
	}
	_, diskCached := cachedStreamFileUsable(cacheFilePath)
	if cacheOnly {
		if diskCached {
			json.NewEncoder(w).Encode(map[string]any{
				"url":             SignStreamURL(fmt.Sprintf("/api/v1/music/ytstream/stream?id=%s&proxy=true", id), id, 4*time.Hour),
				"is_cached":       true,
				"disk_cached":     true,
				"local_library":   false,
				"stream_resolved": true,
			})
			return
		}
		json.NewEncoder(w).Encode(map[string]any{
			"url":             "",
			"is_cached":       false,
			"disk_cached":     false,
			"local_library":   false,
			"stream_resolved": false,
		})
		return
	}

	title := strings.TrimSpace(r.URL.Query().Get("title"))
	artist := strings.TrimSpace(r.URL.Query().Get("artist"))
	albumHint := strings.TrimSpace(r.URL.Query().Get("album"))

	// Metadata-only fast path: enriches tags without resolving an audio stream
	// on the server (used when the device is already streaming directly via InnerTube).
	if metadataOnly {
		enrichedCover, enrichedAlbum, enrichedGenre, enrichedYear := enrichTrackFields(r.Context(), id, title, artist, albumHint, false)
		resp := map[string]any{
			"id":              id,
			"is_cached":       diskCached,
			"disk_cached":     diskCached,
			"stream_resolved": false,
		}
		if enrichedCover != "" {
			resp["cover_art_url"] = enrichedCover
		}
		if enrichedAlbum != "" {
			resp["album"] = enrichedAlbum
		}
		if enrichedGenre != "" {
			resp["genre"] = enrichedGenre
		}
		if enrichedYear > 0 {
			resp["year"] = enrichedYear
		}
		json.NewEncoder(w).Encode(resp)
		return
	}

	if !resolveRateLimiter.allow(ip) {
		w.Header().Set("Retry-After", "2")
		http.Error(w, `{"error":"Too many requests"}`, http.StatusTooManyRequests)
		return
	}

	stream, err := resolveAudioStreamFn(r.Context(), id)
	if err != nil {
		log.Printf("music ytstream resolve %s error: %v", id, err)
		http.Error(w, `{"error":"Failed to resolve audio stream"}`, http.StatusBadGateway)
		return
	}

	// ?warm=1 only prepares the stream URL (used before playback starts), so
	// the player does not wait for the Deezer/iTunes lookup.
	skipEnrich := r.URL.Query().Get("warm") == "1"
	enrichedCover, enrichedAlbum, enrichedGenre, enrichedYear := enrichTrackFields(r.Context(), id, title, artist, albumHint, skipEnrich)

	if !diskCached && r.URL.Query().Get("prefetch") == "1" {
		StartBackgroundStreamPrefetch(id, stream)
	}

	resp := map[string]any{
		"url":             SignStreamURL(fmt.Sprintf("/api/v1/music/ytstream/stream?id=%s&proxy=true", id), id, 4*time.Hour),
		"stream_type":     stream.StreamType,
		"bitrate":         stream.Bitrate,
		"itag":            stream.Itag,
		"is_cached":       diskCached,
		"disk_cached":     diskCached,
		"stream_resolved": true,
	}
	if enrichedCover != "" {
		resp["cover_art_url"] = enrichedCover
	}
	if enrichedAlbum != "" {
		resp["album"] = enrichedAlbum
	}
	if enrichedGenre != "" {
		resp["genre"] = enrichedGenre
	}
	if enrichedYear > 0 {
		resp["year"] = enrichedYear
	}

	json.NewEncoder(w).Encode(resp)
}

// isLowResCoverURL reports whether a stored cover art URL is missing or a
// low-res / letterboxed YouTube thumbnail that should be upgraded by enrichment.
// High-res `maxresdefault` covers are preserved.
func isLowResCoverURL(u string) bool {
	lower := strings.ToLower(strings.TrimSpace(u))
	if lower == "" {
		return true
	}
	if strings.Contains(lower, "maxresdefault") {
		return false
	}
	return strings.Contains(lower, "hqdefault") ||
		strings.Contains(lower, "sddefault") ||
		strings.Contains(lower, "mqdefault") ||
		strings.Contains(lower, "/default.")
}

type enrichCacheEntry struct {
	meta      EnrichedMetadata
	expiresAt time.Time
}

type enrichInFlightCall struct {
	done chan struct{}
	meta EnrichedMetadata
}

const (
	enrichCacheMaxEntries = 512
	enrichCacheHitTTL     = 30 * time.Minute
	enrichCacheMissTTL    = 5 * time.Minute
)

var (
	enrichCacheMu    sync.Mutex
	enrichCache      = make(map[string]enrichCacheEntry)
	enrichCacheOrder []string
	enrichInFlight   = make(map[string]*enrichInFlightCall)
)

func resetEnrichCacheForTest() {
	enrichCacheMu.Lock()
	enrichCache = make(map[string]enrichCacheEntry)
	enrichCacheOrder = nil
	enrichInFlight = make(map[string]*enrichInFlightCall)
	enrichCacheMu.Unlock()
}

func enrichMetadataCached(ctx context.Context, id, title, artist, albumHint string) EnrichedMetadata {
	key := id + "|" + strings.ToLower(strings.TrimSpace(title)) + "|" + strings.ToLower(strings.TrimSpace(artist))
	now := time.Now()

	enrichCacheMu.Lock()
	if entry, ok := enrichCache[key]; ok {
		if now.Before(entry.expiresAt) {
			enrichCacheMu.Unlock()
			return entry.meta
		}
		delete(enrichCache, key)
	}
	if existing, ok := enrichInFlight[key]; ok {
		enrichCacheMu.Unlock()
		select {
		case <-existing.done:
			return existing.meta
		case <-ctx.Done():
			return EnrichedMetadata{}
		}
	}
	call := &enrichInFlightCall{done: make(chan struct{})}
	enrichInFlight[key] = call
	enrichCacheMu.Unlock()

	defer func() {
		enrichCacheMu.Lock()
		delete(enrichInFlight, key)
		enrichCacheMu.Unlock()
		close(call.done)
	}()

	enrichCtx, cancel := context.WithTimeout(ctx, 3500*time.Millisecond)
	meta := enrichMetadataWithHintFn(enrichCtx, title, artist, albumHint)
	cancel()

	ttl := enrichCacheMissTTL
	if meta.CoverArtURL != "" || meta.Album != "" || meta.Genre != "" || meta.Year > 0 {
		ttl = enrichCacheHitTTL
	}

	enrichCacheMu.Lock()
	if _, exists := enrichCache[key]; !exists {
		if len(enrichCacheOrder) >= enrichCacheMaxEntries {
			oldest := enrichCacheOrder[0]
			enrichCacheOrder = enrichCacheOrder[1:]
			delete(enrichCache, oldest)
		}
		enrichCacheOrder = append(enrichCacheOrder, key)
	}
	enrichCache[key] = enrichCacheEntry{
		meta:      meta,
		expiresAt: time.Now().Add(ttl),
	}
	enrichCacheMu.Unlock()

	call.meta = meta
	return meta
}

func enrichTrackFields(ctx context.Context, id, title, artist, albumHint string, skipEnrich bool) (cover, album, genre string, year int) {
	if DB != nil {
		_ = DB.QueryRowContext(ctx,
			"SELECT album, genre, year, COALESCE(NULLIF(thumbnail, ''), thumbnail_url, '') FROM music_tracks WHERE id = ? OR yt_dlp_id = ? LIMIT 1",
			id, id,
		).Scan(&album, &genre, &year, &cover)
	}
	effectiveAlbum := album
	if effectiveAlbum == "" {
		effectiveAlbum = albumHint
	}
	lowRes := isLowResCoverURL(cover)
	if !skipEnrich && (lowRes || genre == "" || effectiveAlbum == "") && (title != "" || artist != "") {
		meta := enrichMetadataCached(ctx, id, title, artist, effectiveAlbum)
		if lowRes && meta.CoverArtURL != "" {
			cover = meta.CoverArtURL
			if DB != nil {
				_, _ = DB.ExecContext(ctx, "UPDATE music_tracks SET thumbnail = ?, thumbnail_url = ? WHERE id = ? OR yt_dlp_id = ?", cover, cover, id, id)
			}
		}
		if meta.Album != "" && effectiveAlbum == "" {
			album = meta.Album
		}
		if meta.Genre != "" && genre == "" {
			genre = meta.Genre
		}
		if meta.Year > 0 && year == 0 {
			year = meta.Year
		}
	}
	return cover, album, genre, year
}

// HandleYTStream serves the audio stream. If locally archived/downloaded on disk, serves with 206 Range.
// Otherwise, it immediately resolves the direct signed stream URL and proxies with 206 Range audio headers,
// completely eliminating yt-dlp CLI subprocess execution and GoogleVideo IP-binding failures on clients.
func HandleYTStream(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	serveYTStreamByID(w, r, id)
}

func serveYTStreamByID(w http.ResponseWriter, r *http.Request, id string) {
	w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type, X-Stream-Error")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	if !streamRateLimiter.allow(clientIP(r)) {
		w.Header().Set("Retry-After", "2")
		http.Error(w, "Too many requests", http.StatusTooManyRequests)
		return
	}

	id = strings.TrimSpace(id)
	if id == "" {
		http.Error(w, "Missing video id", http.StatusBadRequest)
		return
	}

	// Strictly validate track/video ID against safe identifier characters.
	if !isValidMediaID(id) {
		http.Error(w, "Invalid video id", http.StatusBadRequest)
		return
	}

	// Validate proxy parameter. Streaming is always proxied; accepted values are
	// "true", "false" and "" (absent) for compatibility with existing clients.
	if proxy := r.URL.Query().Get("proxy"); proxy != "" && proxy != "true" && proxy != "false" {
		http.Error(w, "Invalid proxy parameter", http.StatusBadRequest)
		return
	}

	// 0. Check locally archived/library track on daemon disk first.
	if serveLocalLibraryTrack(w, r, id) {
		return
	}

	cacheDir := getCacheDir()
	_ = os.MkdirAll(cacheDir, 0755)
	cacheFilePath, pathErr := safeCacheFilePath(cacheDir, id)
	if pathErr != nil {
		http.Error(w, "Invalid video id", http.StatusBadRequest)
		return
	}

	// 1. Serve the on-disk copy only while it is a whole, fresh audio file AND
	// safe to serve without swapping formats mid-playback.
	// A stale, short or corrupt file would keep the client waiting for audio
	// that never arrives, so drop it here and resolve a live stream instead.
	stat, usable := cachedStreamFileUsable(cacheFilePath)
	if usable {
		if canServeCachedFileForRequest(r, id, cacheFilePath, stat) {
			serveCachedFile(w, r, cacheFilePath, stat)
			return
		}
	} else if stat != nil {
		_ = os.Remove(cacheFilePath)
		log.Printf("music ytstream %s dropping stale cached file (%d bytes); re-resolving", id, stat.Size())
	}

	// 2. Resolve direct signed audio stream URL via in-memory cache/bridge (Zero CLI subprocesses)
	stream, err := resolveAudioStreamFn(r.Context(), id)
	if err != nil {
		log.Printf("music ytstream %s failed to resolve: %v", id, err)
		w.Header().Set("X-Stream-Error", "resolve-failed")
		http.Error(w, "Failed to fetch audio stream", http.StatusBadGateway)
		return
	}

	// 3. Default: Always stream through reverse proxy to avoid GoogleVideo IP-binding 403 Forbidden.
	// Only redirect to verified HTTPS GoogleVideo hosts when explicitly requested.
	if r.URL.Query().Get("redirect") == "true" && isAllowedRedirectURL(stream.URL) {
		http.Redirect(w, r, stream.URL, http.StatusTemporaryRedirect)
		return
	}

	// 4. Serve live. proxyLiveAudio also keeps a copy of the same bytes on
	// disk, so the next play of this track comes from disk with no lookup.
	proxyLiveAudio(w, r, id, stream)
}

type liveStreamSession struct {
	startedAt   time.Time
	lastActive  time.Time
	totalSize   int64
	contentType string
	itag        int
}

const liveSessionTTL = 15 * time.Minute

var (
	liveSessionsMu sync.RWMutex
	liveSessions   = make(map[string]liveStreamSession)
)

func markLiveSessionStarted(id string, itag int) {
	if id == "" {
		return
	}
	now := time.Now()
	liveSessionsMu.Lock()
	defer liveSessionsMu.Unlock()
	if len(liveSessions) > 200 {
		for k, v := range liveSessions {
			if now.Sub(v.lastActive) > liveSessionTTL {
				delete(liveSessions, k)
			}
		}
	}
	if sess, ok := liveSessions[id]; ok && now.Sub(sess.lastActive) <= liveSessionTTL {
		sess.lastActive = now
		if sess.itag == 0 && itag > 0 {
			sess.itag = itag
		}
		liveSessions[id] = sess
		return
	}
	liveSessions[id] = liveStreamSession{
		startedAt:  now,
		lastActive: now,
		itag:       itag,
	}
}

func updateLiveSessionMeta(id string, totalSize int64, contentType string, itag int) {
	if id == "" {
		return
	}
	now := time.Now()
	liveSessionsMu.Lock()
	defer liveSessionsMu.Unlock()
	sess, ok := liveSessions[id]
	if !ok {
		sess = liveStreamSession{startedAt: now}
	}
	sess.lastActive = now
	if totalSize > 0 {
		sess.totalSize = totalSize
	}
	if contentType != "" {
		sess.contentType = contentType
	}
	if itag > 0 {
		sess.itag = itag
	}
	liveSessions[id] = sess
}

func clearLiveSession(id string) {
	if id == "" {
		return
	}
	liveSessionsMu.Lock()
	delete(liveSessions, id)
	liveSessionsMu.Unlock()
}

func getActiveLiveSession(id string) (liveStreamSession, bool) {
	liveSessionsMu.RLock()
	sess, ok := liveSessions[id]
	liveSessionsMu.RUnlock()
	if !ok || time.Since(sess.lastActive) > liveSessionTTL {
		return liveStreamSession{}, false
	}
	return sess, true
}

func sameBaseMediaType(ctA, ctB string) bool {
	base := func(s string) string {
		if idx := strings.IndexByte(s, ';'); idx >= 0 {
			s = s[:idx]
		}
		return strings.ToLower(strings.TrimSpace(s))
	}
	a, b := base(ctA), base(ctB)
	return a != "" && a == b
}

func sniffFileAudioContentType(filePath string) string {
	f, err := os.Open(filePath)
	if err != nil {
		return ""
	}
	defer f.Close()
	buf := make([]byte, 512)
	n, _ := f.Read(buf)
	return sniffMagicAudioContentType(buf[:n])
}

func canServeCachedFileForRequest(r *http.Request, id, cacheFilePath string, stat os.FileInfo) bool {
	if isStartOfStreamRequest(r) {
		clearLiveSession(id)
		return true
	}
	sess, active := getActiveLiveSession(id)
	if !active {
		return true
	}
	if sess.totalSize <= 0 || stat.Size() != sess.totalSize {
		return false
	}
	if sess.contentType != "" {
		cachedCT := sniffFileAudioContentType(cacheFilePath)
		if cachedCT == "" || !sameBaseMediaType(cachedCT, sess.contentType) {
			return false
		}
	}
	return true
}

func isUpstreamRetryableStatus(status int) bool {
	return status == http.StatusUnauthorized ||
		status == http.StatusForbidden ||
		status == http.StatusGone ||
		status == http.StatusTooManyRequests
}

type parsedByteRange struct {
	hasRange bool
	valid    bool
	start    int64
	end      int64 // -1 means open-ended ("bytes=start-")
	suffix   int64 // > 0 means suffix range ("bytes=-N")
}

func parseClientByteRange(header string) parsedByteRange {
	hdr := strings.TrimSpace(header)
	if hdr == "" {
		return parsedByteRange{hasRange: false, valid: true, start: 0, end: -1}
	}
	if !strings.HasPrefix(strings.ToLower(hdr), "bytes=") {
		return parsedByteRange{hasRange: true, valid: false}
	}
	spec := strings.TrimSpace(hdr[len("bytes="):])
	if spec == "" || strings.Contains(spec, ",") {
		return parsedByteRange{hasRange: true, valid: false}
	}
	dash := strings.IndexByte(spec, '-')
	if dash < 0 {
		return parsedByteRange{hasRange: true, valid: false}
	}
	startStr := strings.TrimSpace(spec[:dash])
	endStr := strings.TrimSpace(spec[dash+1:])
	if startStr == "" {
		n, err := strconv.ParseInt(endStr, 10, 64)
		if err != nil || n <= 0 {
			return parsedByteRange{hasRange: true, valid: false}
		}
		return parsedByteRange{hasRange: true, valid: true, suffix: n, end: -1}
	}
	start, err := strconv.ParseInt(startStr, 10, 64)
	if err != nil || start < 0 {
		return parsedByteRange{hasRange: true, valid: false}
	}
	if endStr == "" {
		return parsedByteRange{hasRange: true, valid: true, start: start, end: -1}
	}
	end, err := strconv.ParseInt(endStr, 10, 64)
	if err != nil || end < start {
		return parsedByteRange{hasRange: true, valid: false}
	}
	return parsedByteRange{hasRange: true, valid: true, start: start, end: end}
}

func parseContentRangeHeader(cr string) (start, end, total int64, ok bool) {
	s := strings.TrimSpace(cr)
	if !strings.HasPrefix(strings.ToLower(s), "bytes ") {
		return 0, 0, 0, false
	}
	rest := strings.TrimSpace(s[len("bytes "):])
	slash := strings.IndexByte(rest, '/')
	if slash < 0 {
		return 0, 0, 0, false
	}
	rangePart := strings.TrimSpace(rest[:slash])
	totalPart := strings.TrimSpace(rest[slash+1:])
	if rangePart == "*" {
		return 0, 0, 0, false
	}
	dash := strings.IndexByte(rangePart, '-')
	if dash < 0 {
		return 0, 0, 0, false
	}
	st, err1 := strconv.ParseInt(strings.TrimSpace(rangePart[:dash]), 10, 64)
	en, err2 := strconv.ParseInt(strings.TrimSpace(rangePart[dash+1:]), 10, 64)
	if err1 != nil || err2 != nil || st < 0 || en < st {
		return 0, 0, 0, false
	}
	if totalPart == "*" {
		return st, en, -1, true
	}
	tot, err3 := strconv.ParseInt(totalPart, 10, 64)
	if err3 != nil || tot <= 0 {
		return 0, 0, 0, false
	}
	return st, en, tot, true
}

func isStartOfStreamRequest(r *http.Request) bool {
	rng := parseClientByteRange(r.Header.Get("Range"))
	return !rng.hasRange || (rng.valid && rng.suffix == 0 && rng.start == 0)
}

func isWholeTrackFromZeroResponse(r *http.Request, statusCode int, contentRange string) bool {
	if !isStartOfStreamRequest(r) {
		return false
	}
	if statusCode == http.StatusOK {
		return true
	}
	if statusCode == http.StatusPartialContent {
		st, en, total, ok := parseContentRangeHeader(contentRange)
		if ok && st == 0 && total > 0 && en == total-1 {
			return true
		}
	}
	return false
}

func defaultIsGoogleVideoURL(rawURL string) bool {
	u, err := url.Parse(rawURL)
	if err != nil {
		return false
	}
	host := strings.ToLower(u.Hostname())
	return host == "googlevideo.com" || strings.HasSuffix(host, ".googlevideo.com")
}

func parseGoogleVideoContentLength(rawURL string) int64 {
	u, err := url.Parse(rawURL)
	if err != nil {
		return 0
	}
	clenStr := strings.TrimSpace(u.Query().Get("clen"))
	if clenStr == "" {
		return 0
	}
	n, err := strconv.ParseInt(clenStr, 10, 64)
	if err != nil || n <= 0 {
		return 0
	}
	return n
}

func withRangeQueryParam(rawURL string, start, end int64) (string, error) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return "", err
	}
	rawQuery := u.RawQuery
	if rawQuery == "" {
		u.RawQuery = fmt.Sprintf("range=%d-%d", start, end)
		return u.String(), nil
	}
	parts := strings.Split(rawQuery, "&")
	kept := make([]string, 0, len(parts)+1)
	for _, p := range parts {
		if p == "" || p == "range" || strings.HasPrefix(p, "range=") {
			continue
		}
		kept = append(kept, p)
	}
	kept = append(kept, fmt.Sprintf("range=%d-%d", start, end))
	u.RawQuery = strings.Join(kept, "&")
	return u.String(), nil
}

// hasContainerStartMagic reports whether buf begins with a file-start audio container
// header (WebM EBML, MP4 ftyp, FLAC, or ID3v2) that cannot legitimately appear mid-stream.
func hasContainerStartMagic(buf []byte) bool {
	if len(buf) < 4 {
		return false
	}
	if bytes.HasPrefix(buf, []byte("\x1a\x45\xdf\xa3")) {
		return true
	}
	if len(buf) >= 8 && string(buf[4:8]) == "ftyp" {
		return true
	}
	if bytes.HasPrefix(buf, []byte("fLaC")) {
		return true
	}
	if len(buf) >= 5 && bytes.HasPrefix(buf, []byte("ID3")) && buf[3] <= 4 && buf[4] == 0 {
		return true
	}
	return false
}

// sniffMagicAudioContentType inspects leading magic bytes of an audio container.
// Returns "" when the bytes do not match a known signature.
func sniffMagicAudioContentType(buf []byte) string {
	if len(buf) < 4 {
		return ""
	}
	if bytes.HasPrefix(buf, []byte("\x1a\x45\xdf\xa3")) {
		return `audio/webm; codecs="opus"`
	}
	if bytes.HasPrefix(buf, []byte("ID3")) || (buf[0] == 0xff && (buf[1]&0xe0) == 0xe0) {
		return "audio/mpeg"
	}
	if bytes.HasPrefix(buf, []byte("OggS")) {
		return "audio/ogg"
	}
	if bytes.HasPrefix(buf, []byte("fLaC")) {
		return "audio/flac"
	}
	if len(buf) >= 8 && (string(buf[4:8]) == "ftyp" || bytes.Contains(buf[:min(len(buf), 64)], []byte("ftyp"))) {
		return "audio/mp4"
	}
	return ""
}

// resolveAudioContentType determines the accurate audio MIME type without mislabeling
// WebM/Opus bytes as audio/mp4.
func resolveAudioContentType(sniffBuf []byte, stream StreamCacheItem, upstreamCT string) string {
	// 1. Magic byte sniffing on start-of-stream bytes is authoritative.
	if sniffed := sniffMagicAudioContentType(sniffBuf); sniffed != "" {
		return sniffed
	}

	// 2. Preserve concrete upstream audio/* Content-Type unchanged.
	ctLower := strings.ToLower(strings.TrimSpace(upstreamCT))
	if strings.HasPrefix(ctLower, "audio/") {
		return upstreamCT
	}

	// 3. Infer from resolved stream itag / codec metadata.
	switch stream.Itag {
	case 251, 250, 249:
		return `audio/webm; codecs="opus"`
	case 140, 139, 141:
		return "audio/mp4"
	}

	stLower := strings.ToLower(strings.TrimSpace(stream.StreamType))
	if strings.Contains(stLower, "opus") || strings.Contains(stLower, "webm") {
		return `audio/webm; codecs="opus"`
	}
	if strings.Contains(stLower, "aac") || strings.Contains(stLower, "mp4") || strings.Contains(stLower, "m4a") {
		return "audio/mp4"
	}
	if strings.Contains(stLower, "mp3") || strings.Contains(stLower, "mpeg") {
		return "audio/mpeg"
	}
	if strings.Contains(stLower, "flac") {
		return "audio/flac"
	}
	if strings.Contains(stLower, "ogg") || strings.Contains(stLower, "vorbis") {
		return "audio/ogg"
	}

	// 4. Correct video/* container types to their matching audio/* MIME type.
	if strings.HasPrefix(ctLower, "video/webm") {
		return "audio/webm"
	}
	if strings.HasPrefix(ctLower, "video/mp4") {
		return "audio/mp4"
	}

	return "audio/mp4"
}

func resolveStreamUserAgent(stream StreamCacheItem) string {
	if ua := strings.TrimSpace(stream.UserAgent); ua != "" {
		return ua
	}
	return defaultStreamUserAgent
}

func waitRetryAfter(ctx context.Context, retryAfter string) bool {
	waitDur := 500 * time.Millisecond
	if secs, err := strconv.Atoi(strings.TrimSpace(retryAfter)); err == nil && secs > 0 {
		waitDur = time.Duration(min(secs, 2)) * time.Second
	}
	select {
	case <-time.After(waitDur):
		return true
	case <-ctx.Done():
		return false
	}
}

func proxyLiveAudio(w http.ResponseWriter, r *http.Request, videoID string, stream StreamCacheItem) {
	markLiveSessionStarted(videoID, stream.Itag)

	clientRange := parseClientByteRange(r.Header.Get("Range"))
	if r.Method == http.MethodGet && clientRange.valid && isGoogleVideoURLFn(stream.URL) {
		if clientRange.suffix > 0 {
			if clen := parseGoogleVideoContentLength(stream.URL); clen > 0 {
				start := clen - clientRange.suffix
				if start < 0 {
					start = 0
				}
				clientRange = parsedByteRange{
					hasRange: true,
					valid:    true,
					start:    start,
					end:      clen - 1,
				}
				proxyGoogleVideoChunked(w, r, videoID, stream, clientRange)
				return
			}
		} else {
			proxyGoogleVideoChunked(w, r, videoID, stream, clientRange)
			return
		}
	}

	proxyLiveAudioDirect(w, r, videoID, stream, clientRange)
}

// proxyGoogleVideoChunked streams YouTube googlevideo.com URLs using bounded
// `&range=start-chunkEnd` query windows (no open-ended HTTP Range header) to avoid
// GoogleVideo throttling, while presenting exact HTTP 200/206 + Content-Range/Length
// semantics to the client.
func proxyGoogleVideoChunked(w http.ResponseWriter, r *http.Request, videoID string, stream StreamCacheItem, clientRange parsedByteRange) {
	current := stream
	chunkSize := googleVideoChunkSize
	if chunkSize <= 0 {
		chunkSize = 2 * 1024 * 1024
	}

	reqStart := clientRange.start
	reqEnd := clientRange.end // -1 if open-ended

	var (
		resp             *http.Response
		totalSize        int64
		effectiveEnd     int64
		chunkStart       int64
		chunkEnd         int64
		expectedChunkLen int64
		firstChunk       []byte
		firstReadErr     error
	)
	buf := make([]byte, 32*1024)

	for attempt := 0; attempt < 2; attempt++ {
		if !isGoogleVideoURLFn(current.URL) {
			proxyLiveAudioDirect(w, r, videoID, current, clientRange)
			return
		}

		totalSize = parseGoogleVideoContentLength(current.URL)
		if totalSize > 0 {
			if reqStart >= totalSize {
				w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", totalSize))
				http.Error(w, "Range Not Satisfiable", http.StatusRequestedRangeNotSatisfiable)
				return
			}
			if reqEnd < 0 || reqEnd >= totalSize {
				effectiveEnd = totalSize - 1
			} else {
				effectiveEnd = reqEnd
			}
		} else {
			effectiveEnd = reqEnd
		}

		chunkStart = reqStart
		chunkEnd = chunkStart + chunkSize - 1
		if totalSize > 0 && chunkEnd > effectiveEnd {
			chunkEnd = effectiveEnd
		} else if totalSize == 0 && reqEnd >= 0 && chunkEnd > reqEnd {
			chunkEnd = reqEnd
		}
		expectedChunkLen = chunkEnd - chunkStart + 1

		chunkURL, err := withRangeQueryParam(current.URL, chunkStart, chunkEnd)
		if err != nil {
			log.Printf("music ytstream %s chunk URL build failed: %v", videoID, err)
			w.Header().Set("X-Stream-Error", "request-build-failed")
			http.Error(w, "Stream request failed", http.StatusInternalServerError)
			return
		}

		outReq, err := http.NewRequestWithContext(r.Context(), http.MethodGet, chunkURL, nil)
		if err != nil {
			log.Printf("music ytstream %s request build failed: %v", videoID, err)
			w.Header().Set("X-Stream-Error", "request-build-failed")
			http.Error(w, "Stream request failed", http.StatusInternalServerError)
			return
		}
		outReq.Header.Set("User-Agent", resolveStreamUserAgent(current))

		var doErr error
		resp, doErr = upstreamHTTPClient.Do(outReq)
		if doErr != nil {
			GlobalStreamCache.Delete(videoID)
			if attempt == 0 && r.Context().Err() == nil {
				if fresh, rErr := resolveAudioStreamFn(r.Context(), videoID); rErr == nil {
					current = fresh
					continue
				}
			}
			log.Printf("music ytstream %s upstream network error: %v", videoID, doErr)
			w.Header().Set("X-Stream-Error", "upstream-network")
			http.Error(w, "Upstream stream unavailable", http.StatusBadGateway)
			return
		}

		if isUpstreamRetryableStatus(resp.StatusCode) {
			statusCode := resp.StatusCode
			retryAfter := resp.Header.Get("Retry-After")
			resp.Body.Close()
			resp = nil
			GlobalStreamCache.Delete(videoID)

			if attempt == 0 && r.Context().Err() == nil {
				log.Printf("music ytstream %s upstream HTTP %d; evicting cache and re-resolving once", videoID, statusCode)
				if statusCode == http.StatusTooManyRequests && !waitRetryAfter(r.Context(), retryAfter) {
					return
				}
				fresh, rErr := resolveAudioStreamReliableFn(r.Context(), videoID)
				if rErr == nil {
					current = fresh
					continue
				}
				log.Printf("music ytstream %s re-resolve after HTTP %d failed: %v", videoID, statusCode, rErr)
			}

			GlobalStreamCache.Delete(videoID)
			w.Header().Set("X-Stream-Error", fmt.Sprintf("upstream-%d", statusCode))
			http.Error(w, fmt.Sprintf("Upstream stream rejected with HTTP %d", statusCode), http.StatusBadGateway)
			return
		}

		if resp.StatusCode == http.StatusRequestedRangeNotSatisfiable {
			if cr := resp.Header.Get("Content-Range"); cr != "" {
				w.Header().Set("Content-Range", cr)
			}
			resp.Body.Close()
			http.Error(w, "Range Not Satisfiable", http.StatusRequestedRangeNotSatisfiable)
			return
		}

		if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent {
			statusCode := resp.StatusCode
			resp.Body.Close()
			w.Header().Set("X-Stream-Error", fmt.Sprintf("upstream-%d", statusCode))
			http.Error(w, fmt.Sprintf("Upstream stream rejected with HTTP %d", statusCode), http.StatusBadGateway)
			return
		}

		// Validate that upstream actually honored our bounded range when reqStart > 0.
		rangeIgnored := false
		if resp.StatusCode == http.StatusPartialContent {
			if crStart, _, crTotal, crOK := parseContentRangeHeader(resp.Header.Get("Content-Range")); crOK {
				if reqStart > 0 && crStart != chunkStart {
					rangeIgnored = true
				} else if crTotal > 0 && totalSize == 0 {
					totalSize = crTotal
					if reqEnd < 0 || reqEnd >= totalSize {
						effectiveEnd = totalSize - 1
					} else {
						effectiveEnd = reqEnd
					}
				}
			}
		} else if reqStart > 0 && resp.ContentLength > expectedChunkLen {
			rangeIgnored = true
		}

		// Peek first chunk bytes for magic sniffing (when reqStart == 0) or byte-0 detection (when reqStart > 0).
		firstChunk = nil
		firstReadErr = nil
		if !rangeIgnored {
			peekCap := int64(len(buf))
			if expectedChunkLen < peekCap {
				peekCap = expectedChunkLen
			}
			var n int
			n, firstReadErr = resp.Body.Read(buf[:peekCap])
			if n > 0 {
				firstChunk = append([]byte(nil), buf[:n]...)
			}
			if reqStart > 0 && resp.StatusCode == http.StatusOK && hasContainerStartMagic(firstChunk) {
				rangeIgnored = true
			}
		}

		if rangeIgnored {
			resp.Body.Close()
			resp = nil
			GlobalStreamCache.Delete(videoID)
			if attempt == 0 && r.Context().Err() == nil {
				log.Printf("music ytstream %s upstream ignored range start=%d (HTTP %d); re-resolving once", videoID, reqStart, http.StatusOK)
				if fresh, rErr := resolveAudioStreamReliableFn(r.Context(), videoID); rErr == nil {
					current = fresh
					continue
				}
			}
			w.Header().Set("X-Stream-Error", "upstream-range-ignored")
			http.Error(w, "Upstream ignored Range request", http.StatusBadGateway)
			return
		}

		break
	}

	if resp == nil {
		w.Header().Set("X-Stream-Error", "upstream-empty")
		http.Error(w, "Upstream stream unavailable", http.StatusBadGateway)
		return
	}

	copyUpstreamAudioHeaders(w.Header(), resp.Header)
	w.Header().Del("Content-Length")
	w.Header().Del("Content-Range")
	w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type, X-Stream-Error")
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Cache-Control", "private, max-age=3600")

	var sniffBytes []byte
	if reqStart == 0 {
		sniffBytes = firstChunk
	}
	contentType := resolveAudioContentType(sniffBytes, current, resp.Header.Get("Content-Type"))
	w.Header().Set("Content-Type", contentType)

	// Determine client response framing (status, Content-Range, Content-Length, targetEnd).
	var (
		respStatus int
		targetEnd  int64 = -1
	)
	if totalSize > 0 {
		targetEnd = effectiveEnd
		totalRespBytes := targetEnd - reqStart + 1
		w.Header().Set("Content-Length", strconv.FormatInt(totalRespBytes, 10))
		if clientRange.hasRange {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", reqStart, targetEnd, totalSize))
			respStatus = http.StatusPartialContent
		} else {
			respStatus = http.StatusOK
		}
	} else if resp.ContentLength > 0 && resp.ContentLength < expectedChunkLen {
		// Upstream returned fewer bytes than requested: EOF reached in chunk 0.
		totalSize = chunkStart + resp.ContentLength
		targetEnd = totalSize - 1
		w.Header().Set("Content-Length", strconv.FormatInt(resp.ContentLength, 10))
		if clientRange.hasRange {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", reqStart, targetEnd, totalSize))
			respStatus = http.StatusPartialContent
		} else {
			respStatus = http.StatusOK
		}
	} else if !clientRange.hasRange {
		targetEnd = -1
		respStatus = http.StatusOK
	} else if reqEnd >= 0 {
		targetEnd = reqEnd
		w.Header().Set("Content-Length", strconv.FormatInt(targetEnd-reqStart+1, 10))
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/*", reqStart, targetEnd))
		respStatus = http.StatusPartialContent
	} else {
		// Open-ended client range with unknown total length: return bounded first chunk as 206.
		if resp.ContentLength > 0 {
			targetEnd = chunkStart + resp.ContentLength - 1
			w.Header().Set("Content-Length", strconv.FormatInt(resp.ContentLength, 10))
		} else {
			targetEnd = chunkEnd
		}
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/*", reqStart, targetEnd))
		respStatus = http.StatusPartialContent
	}

	updateLiveSessionMeta(videoID, totalSize, contentType, current.Itag)

	var tee *streamTee
	streamComplete := false
	shouldTee := reqStart == 0 && ((totalSize > 0 && targetEnd == totalSize-1) || (totalSize == 0 && !clientRange.hasRange))
	if shouldTee {
		tee = startStreamTee(videoID)
	}
	var totalWritten int64
	defer func() {
		if streamComplete {
			expected := totalSize
			if expected <= 0 {
				expected = totalWritten
			}
			tee.commit(expected)
			return
		}
		tee.abort()
	}()

	w.WriteHeader(respStatus)
	flusher, hasFlusher := w.(http.Flusher)
	flushedFirst := false

	// Drain chunk 0 (starting with already-peeked firstChunk).
	var chunk0Written int64
	if len(firstChunk) > 0 {
		if _, wErr := w.Write(firstChunk); wErr != nil {
			resp.Body.Close()
			return
		}
		tee.write(firstChunk)
		chunk0Written += int64(len(firstChunk))
		totalWritten += int64(len(firstChunk))
		if hasFlusher {
			flusher.Flush()
			flushedFirst = true
		}
	}
	if firstReadErr != nil && firstReadErr != io.EOF {
		resp.Body.Close()
		return
	}
	if firstReadErr == nil && chunk0Written < expectedChunkLen {
		rem := expectedChunkLen - chunk0Written
		lr := io.LimitReader(resp.Body, rem)
		for {
			n, rErr := lr.Read(buf)
			if n > 0 {
				if _, wErr := w.Write(buf[:n]); wErr != nil {
					resp.Body.Close()
					return
				}
				tee.write(buf[:n])
				chunk0Written += int64(n)
				totalWritten += int64(n)
				if !flushedFirst && hasFlusher {
					flusher.Flush()
					flushedFirst = true
				}
			}
			if rErr != nil {
				if rErr != io.EOF {
					resp.Body.Close()
					return
				}
				break
			}
		}
	}
	resp.Body.Close()

	// If chunk 0 returned short when streaming unknown-length 200 OK, we reached EOF.
	if targetEnd < 0 && chunk0Written < expectedChunkLen {
		streamComplete = true
		return
	}
	if targetEnd >= 0 && reqStart+totalWritten > targetEnd {
		streamComplete = true
		return
	}

	// Stream remaining bounded chunks sequentially.
	for {
		if r.Context().Err() != nil {
			return
		}
		nextStart := reqStart + totalWritten
		if targetEnd >= 0 && nextStart > targetEnd {
			streamComplete = true
			return
		}
		nextEnd := nextStart + chunkSize - 1
		if targetEnd >= 0 && nextEnd > targetEnd {
			nextEnd = targetEnd
		}
		nextExpected := nextEnd - nextStart + 1

		var chunkResp *http.Response
		for cAttempt := 0; cAttempt < 2; cAttempt++ {
			nextURL, err := withRangeQueryParam(current.URL, nextStart, nextEnd)
			if err != nil {
				return
			}
			cReq, err := http.NewRequestWithContext(r.Context(), http.MethodGet, nextURL, nil)
			if err != nil {
				return
			}
			cReq.Header.Set("User-Agent", resolveStreamUserAgent(current))

			var cErr error
			chunkResp, cErr = upstreamHTTPClient.Do(cReq)
			if cErr != nil {
				if cAttempt == 0 && r.Context().Err() == nil {
					continue
				}
				return
			}
			if isUpstreamRetryableStatus(chunkResp.StatusCode) {
				sc := chunkResp.StatusCode
				ra := chunkResp.Header.Get("Retry-After")
				chunkResp.Body.Close()
				chunkResp = nil
				GlobalStreamCache.Delete(videoID)
				if cAttempt == 0 && r.Context().Err() == nil {
					if sc == http.StatusTooManyRequests && !waitRetryAfter(r.Context(), ra) {
						return
					}
					fresh, rErr := resolveAudioStreamReliableFn(r.Context(), videoID)
					if rErr == nil && isGoogleVideoURLFn(fresh.URL) {
						freshTotal := parseGoogleVideoContentLength(fresh.URL)
						if (totalSize == 0 || freshTotal == 0 || freshTotal == totalSize) &&
							(current.Itag == 0 || fresh.Itag == 0 || fresh.Itag == current.Itag) {
							current = fresh
							continue
						}
					}
				}
				return
			}
			break
		}
		if chunkResp == nil {
			return
		}

		if chunkResp.StatusCode == http.StatusRequestedRangeNotSatisfiable {
			chunkResp.Body.Close()
			if targetEnd < 0 {
				streamComplete = true
			}
			return
		}
		if chunkResp.StatusCode != http.StatusOK && chunkResp.StatusCode != http.StatusPartialContent {
			chunkResp.Body.Close()
			return
		}
		if chunkResp.StatusCode == http.StatusOK && chunkResp.ContentLength > nextExpected {
			chunkResp.Body.Close()
			return
		}

		var chunkWritten int64
		lr := io.LimitReader(chunkResp.Body, nextExpected)
		for {
			n, rErr := lr.Read(buf)
			if n > 0 {
				if _, wErr := w.Write(buf[:n]); wErr != nil {
					chunkResp.Body.Close()
					return
				}
				tee.write(buf[:n])
				chunkWritten += int64(n)
				totalWritten += int64(n)
			}
			if rErr != nil {
				if rErr != io.EOF {
					chunkResp.Body.Close()
					return
				}
				break
			}
		}
		chunkResp.Body.Close()

		if chunkWritten == 0 {
			if targetEnd < 0 {
				streamComplete = true
			}
			return
		}
		if targetEnd < 0 && chunkWritten < nextExpected {
			streamComplete = true
			return
		}
		if targetEnd >= 0 && reqStart+totalWritten > targetEnd {
			streamComplete = true
			return
		}
	}
}

func proxyLiveAudioDirect(w http.ResponseWriter, r *http.Request, videoID string, stream StreamCacheItem, clientRange parsedByteRange) {
	current := stream
	var resp *http.Response
	needsNonZeroRange := clientRange.hasRange && ((clientRange.valid && (clientRange.start > 0 || clientRange.suffix > 0)) || !clientRange.valid)

	for attempt := 0; attempt < 2; attempt++ {
		outReq, err := http.NewRequestWithContext(r.Context(), r.Method, current.URL, nil)
		if err != nil {
			log.Printf("music ytstream %s request build failed: %v", videoID, err)
			w.Header().Set("X-Stream-Error", "request-build-failed")
			http.Error(w, "Stream request failed", http.StatusInternalServerError)
			return
		}

		outReq.Header.Set("User-Agent", resolveStreamUserAgent(current))
		if rangeHeader := r.Header.Get("Range"); rangeHeader != "" {
			outReq.Header.Set("Range", rangeHeader)
		}

		var doErr error
		resp, doErr = upstreamHTTPClient.Do(outReq)
		if doErr != nil {
			GlobalStreamCache.Delete(videoID)
			if attempt == 0 && r.Context().Err() == nil {
				if fresh, rErr := resolveAudioStreamFn(r.Context(), videoID); rErr == nil {
					current = fresh
					continue
				}
			}
			log.Printf("music ytstream %s upstream network error: %v", videoID, doErr)
			w.Header().Set("X-Stream-Error", "upstream-network")
			http.Error(w, "Upstream stream unavailable", http.StatusBadGateway)
			return
		}

		if isUpstreamRetryableStatus(resp.StatusCode) {
			statusCode := resp.StatusCode
			retryAfter := resp.Header.Get("Retry-After")
			resp.Body.Close()
			resp = nil

			// Always evict stale/rejected cache entry immediately.
			GlobalStreamCache.Delete(videoID)

			if attempt == 0 && r.Context().Err() == nil {
				log.Printf("music ytstream %s upstream HTTP %d; evicting cache and re-resolving once", videoID, statusCode)
				if statusCode == http.StatusTooManyRequests && !waitRetryAfter(r.Context(), retryAfter) {
					return
				}
				fresh, rErr := resolveAudioStreamReliableFn(r.Context(), videoID)
				if rErr == nil {
					current = fresh
					continue
				}
				log.Printf("music ytstream %s re-resolve after HTTP %d failed: %v", videoID, statusCode, rErr)
			}

			GlobalStreamCache.Delete(videoID)
			w.Header().Set("X-Stream-Error", fmt.Sprintf("upstream-%d", statusCode))
			http.Error(w, fmt.Sprintf("Upstream stream rejected with HTTP %d", statusCode), http.StatusBadGateway)
			return
		}

		// Never forward a 200 OK (byte-0) payload or mismatched Content-Range in
		// response to a client Range request with start > 0 (restarts playback from 0:00).
		if needsNonZeroRange {
			rangeRejected := resp.StatusCode == http.StatusOK
			if !rangeRejected && resp.StatusCode == http.StatusPartialContent && clientRange.valid && clientRange.suffix == 0 && clientRange.start > 0 {
				if crStart, _, _, crOK := parseContentRangeHeader(resp.Header.Get("Content-Range")); crOK && crStart != clientRange.start {
					rangeRejected = true
				}
			}
			if rangeRejected {
				resp.Body.Close()
				resp = nil
				GlobalStreamCache.Delete(videoID)
				if attempt == 0 && r.Context().Err() == nil {
					log.Printf("music ytstream %s upstream returned byte-0/mismatched range for %q; re-resolving once", videoID, r.Header.Get("Range"))
					if fresh, rErr := resolveAudioStreamReliableFn(r.Context(), videoID); rErr == nil {
						if r.Method == http.MethodGet && clientRange.valid && clientRange.suffix == 0 && isGoogleVideoURLFn(fresh.URL) {
							proxyGoogleVideoChunked(w, r, videoID, fresh, clientRange)
							return
						}
						current = fresh
						continue
					}
				}
				w.Header().Set("X-Stream-Error", "upstream-range-ignored")
				http.Error(w, "Upstream ignored Range request", http.StatusBadGateway)
				return
			}
		}

		break
	}

	if resp == nil {
		w.Header().Set("X-Stream-Error", "upstream-empty")
		http.Error(w, "Upstream stream unavailable", http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	// For GET requests starting at byte 0, peek the first chunk so magic bytes can confirm the container.
	var firstChunk []byte
	var firstReadErr error
	buf := make([]byte, 32*1024)
	if r.Method != http.MethodHead && isStartOfStreamRequest(r) {
		var n int
		n, firstReadErr = resp.Body.Read(buf)
		if n > 0 {
			firstChunk = buf[:n]
		}
	}

	copyUpstreamAudioHeaders(w.Header(), resp.Header)

	// Expose byte-range streaming headers (origin allowlist is enforced by withCORS middleware)
	w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type, X-Stream-Error")
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Cache-Control", "private, max-age=3600")

	contentType := resolveAudioContentType(firstChunk, current, resp.Header.Get("Content-Type"))
	w.Header().Set("Content-Type", contentType)

	var totalSize int64
	if resp.StatusCode == http.StatusOK && resp.ContentLength > 0 {
		totalSize = resp.ContentLength
	} else if resp.StatusCode == http.StatusPartialContent {
		if _, _, crTotal, ok := parseContentRangeHeader(resp.Header.Get("Content-Range")); ok && crTotal > 0 {
			totalSize = crTotal
		}
	}
	updateLiveSessionMeta(videoID, totalSize, contentType, current.Itag)

	// Keep one copy on disk from these same bytes. The track is fetched from
	// YouTube once; later plays come from the copy.
	var tee *streamTee
	streamComplete := false
	if r.Method != http.MethodHead &&
		isWholeTrackFromZeroResponse(r, resp.StatusCode, resp.Header.Get("Content-Range")) {
		tee = startStreamTee(videoID)
	}
	defer func() {
		if streamComplete {
			tee.commit(resp.ContentLength)
			return
		}
		tee.abort()
	}()

	w.WriteHeader(resp.StatusCode)
	if r.Method != http.MethodHead {
		flusher, hasFlusher := w.(http.Flusher)
		flushedFirst := false
		if len(firstChunk) > 0 {
			if _, wErr := w.Write(firstChunk); wErr != nil {
				return
			}
			tee.write(firstChunk)
			if hasFlusher {
				flusher.Flush()
				flushedFirst = true
			}
		}
		if firstReadErr != nil {
			streamComplete = firstReadErr == io.EOF
			return
		}
		for {
			n, rErr := resp.Body.Read(buf)
			if n > 0 {
				if _, wErr := w.Write(buf[:n]); wErr != nil {
					return
				}
				tee.write(buf[:n])
				if !flushedFirst && hasFlusher {
					flusher.Flush()
					flushedFirst = true
				}
			}
			if rErr != nil {
				streamComplete = rErr == io.EOF
				break
			}
		}
	}
}

// copyUpstreamAudioHeaders copies safe response headers from the upstream audio
// server. It drops hop-by-hop headers, upstream server identity (Server, Via,
// Alt-Svc), cookies, and cache headers so the daemon's own values stay in effect.
func copyUpstreamAudioHeaders(dst, src http.Header) {
	skip := map[string]bool{
		"Server":              true,
		"Via":                 true,
		"Alt-Svc":             true,
		"Date":                true,
		"Set-Cookie":          true,
		"Cache-Control":       true,
		"Pragma":              true,
		"Expires":             true,
		"Content-Type":        true,
		"Accept-Ranges":       true,
		"Connection":          true,
		"Keep-Alive":          true,
		"Proxy-Authenticate":  true,
		"Proxy-Authorization": true,
		"Te":                  true,
		"Trailer":             true,
		"Transfer-Encoding":   true,
		"Upgrade":             true,
	}
	for k, v := range src {
		if skip[http.CanonicalHeaderKey(k)] {
			continue
		}
		dst[k] = v
	}
}

func serveCachedFile(w http.ResponseWriter, r *http.Request, filePath string, stat os.FileInfo) {
	file, err := os.Open(filePath)
	if err != nil {
		log.Printf("music cached file open failed: %v", err)
		http.Error(w, "Failed to open cached audio", http.StatusInternalServerError)
		return
	}
	defer file.Close()

	// Sniff first 512 bytes for exact audio container to prevent extractor mismatch
	buf := make([]byte, 512)
	n, _ := file.Read(buf)
	_, _ = file.Seek(0, 0) // rewind

	contentType := sniffMagicAudioContentType(buf[:n])
	if contentType == "" {
		contentType = "audio/mp4"
	}

	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Cache-Control", "private, max-age=3600")
	http.ServeContent(w, r, filepath.Base(filePath), stat.ModTime(), file)
}
