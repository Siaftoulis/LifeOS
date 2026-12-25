package music

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Injectable hooks for unit tests.
var (
	resolveAudioStreamFn         = ResolveAudioStream
	resolveAudioStreamReliableFn = ResolveAudioStreamReliable
	upstreamHTTPClient           = http.DefaultClient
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

	if !resolveRateLimiter.allow(clientIP(r)) {
		w.Header().Set("Retry-After", "2")
		http.Error(w, `{"error":"Too many requests"}`, http.StatusTooManyRequests)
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

	// Serve tracks already stored in the daemon's local library immediately
	// without invoking YouTube stream resolution or background prefetch.
	if localPath, _, ok := lookupLocalLibraryTrack(r.Context(), id); ok {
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
	if r.URL.Query().Get("cache_only") == "1" {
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
	if r.URL.Query().Get("metadata_only") == "1" {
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
		enrichCtx, cancel := context.WithTimeout(ctx, 3500*time.Millisecond)
		meta := EnrichMetadataWithHint(enrichCtx, title, artist, effectiveAlbum)
		cancel()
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
	w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
	w.Header().Set("Pragma", "no-cache")
	w.Header().Set("Expires", "0")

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

	// 1. Serve the on-disk copy only while it is a whole, fresh audio file.
	// A stale, short or corrupt file would keep the client waiting for audio
	// that never arrives, so drop it here and resolve a live stream instead.
	stat, usable := cachedStreamFileUsable(cacheFilePath)
	if usable {
		serveCachedFile(w, r, cacheFilePath, stat)
		return
	}
	if stat != nil {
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

func isUpstreamRetryableStatus(status int) bool {
	return status == http.StatusUnauthorized ||
		status == http.StatusForbidden ||
		status == http.StatusGone ||
		status == http.StatusTooManyRequests
}

func isStartOfStreamRequest(r *http.Request) bool {
	rng := strings.TrimSpace(r.Header.Get("Range"))
	return rng == "" || strings.HasPrefix(rng, "bytes=0-")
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

func proxyLiveAudio(w http.ResponseWriter, r *http.Request, videoID string, stream StreamCacheItem) {
	current := stream
	var resp *http.Response

	for attempt := 0; attempt < 2; attempt++ {
		outReq, err := http.NewRequestWithContext(r.Context(), r.Method, current.URL, nil)
		if err != nil {
			log.Printf("music ytstream %s request build failed: %v", videoID, err)
			w.Header().Set("X-Stream-Error", "request-build-failed")
			http.Error(w, "Stream request failed", http.StatusInternalServerError)
			return
		}

		ua := current.UserAgent
		if ua == "" {
			ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
		}
		outReq.Header.Set("User-Agent", ua)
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

			// Always evict stale/rejected cache entry immediately.
			GlobalStreamCache.Delete(videoID)

			if attempt == 0 && r.Context().Err() == nil {
				log.Printf("music ytstream %s upstream HTTP %d; evicting cache and re-resolving once", videoID, statusCode)
				if statusCode == http.StatusTooManyRequests {
					waitDur := 500 * time.Millisecond
					if secs, err := strconv.Atoi(strings.TrimSpace(retryAfter)); err == nil && secs > 0 {
						waitDur = time.Duration(min(secs, 2)) * time.Second
					}
					select {
					case <-time.After(waitDur):
					case <-r.Context().Done():
						return
					}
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

	contentType := resolveAudioContentType(firstChunk, current, resp.Header.Get("Content-Type"))
	w.Header().Set("Content-Type", contentType)

	// Keep one copy on disk from these same bytes. The track is fetched from
	// YouTube once; later plays come from the copy.
	var tee *streamTee
	streamComplete := false
	if r.Method != http.MethodHead && isStartOfStreamRequest(r) &&
		startsAtByteZero(resp.StatusCode, resp.Header.Get("Content-Range")) {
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
	http.ServeContent(w, r, filepath.Base(filePath), stat.ModTime(), file)
}
