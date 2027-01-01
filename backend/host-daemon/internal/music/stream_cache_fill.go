package music

import (
	"context"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// The daemon streams live audio on the first play so the song starts at once.
// While the bytes travel to the player, a copy goes to disk, so every later
// play of the same track comes from disk with no YouTube lookup. The track is
// fetched from YouTube only once.
//
// The copy is written to ".tee-<id>.part" and renamed to "<id>.mp4" only when
// it is whole, so a stopped or broken stream never leaves a file that
// playback would trust.

const (
	defaultCacheFillMaxMB = 2000
	teeMaxBytes           = 80 * 1024 * 1024
)

var (
	teeMu       sync.Mutex
	teeInFlight = make(map[string]bool)
)

// cacheFillEnabled is off when MUSIC_CACHE_FILL is "0" or "false".
func cacheFillEnabled() bool {
	v := strings.TrimSpace(os.Getenv("MUSIC_CACHE_FILL"))
	return v != "0" && !strings.EqualFold(v, "false")
}

// cacheFillMaxBytes reads the disk budget from MUSIC_CACHE_MAX_MB (0 = no copy).
func cacheFillMaxBytes() int64 {
	mb := defaultCacheFillMaxMB
	if v := strings.TrimSpace(os.Getenv("MUSIC_CACHE_MAX_MB")); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n >= 0 {
			mb = n
		}
	}
	return int64(mb) * 1024 * 1024
}

// startsAtByteZero reports whether this upstream answer carries the whole
// track from its first byte. A range in the middle of a track cannot be used
// as a whole-track copy.
func startsAtByteZero(statusCode int, contentRange string) bool {
	if statusCode == 200 {
		return true
	}
	return strings.HasPrefix(strings.TrimSpace(contentRange), "bytes 0-")
}

// streamTee copies streamed bytes into a scratch file and moves it into the
// cache when the stream ends whole.
type streamTee struct {
	videoID  string
	tmpPath  string
	finalPath string
	file     *os.File
	written  int64
	maxBytes int64
	failed   bool
	done     bool
}

// startStreamTee opens the scratch file. It returns nil when a copy is already
// running for this track, when filling is off, or when the cache is full.
func startStreamTee(videoID string) *streamTee {
	if !cacheFillEnabled() || videoID == "" {
		return nil
	}
	maxBytes := cacheFillMaxBytes()
	if maxBytes == 0 {
		return nil
	}

	cacheDir := getCacheDir()
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		return nil
	}
	finalPath := filepath.Join(cacheDir, videoID+".mp4")
	if _, ok := cachedStreamFileUsable(finalPath); ok {
		return nil
	}

	teeMu.Lock()
	if teeInFlight[videoID] {
		teeMu.Unlock()
		return nil
	}
	teeInFlight[videoID] = true
	teeMu.Unlock()

	tmpPath := filepath.Join(cacheDir, ".tee-"+videoID+".part")
	file, err := os.OpenFile(tmpPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
	if err != nil {
		releaseStreamTeeSlot(videoID)
		log.Printf("music cache tee %s: open failed: %v", videoID, err)
		return nil
	}

	return &streamTee{
		videoID:  videoID,
		tmpPath:  tmpPath,
		finalPath: finalPath,
		file:     file,
		maxBytes: teeMaxBytes,
	}
}

func releaseStreamTeeSlot(videoID string) {
	teeMu.Lock()
	delete(teeInFlight, videoID)
	teeMu.Unlock()
}

// write appends the bytes that just went to the player. A write error stops
// the copy but never stops playback.
func (t *streamTee) write(p []byte) {
	if t == nil || t.failed || t.done {
		return
	}
	if t.written+int64(len(p)) > t.maxBytes {
		log.Printf("music cache tee %s: copy larger than %d bytes; giving up", t.videoID, t.maxBytes)
		t.abort()
		return
	}
	n, err := t.file.Write(p)
	t.written += int64(n)
	if err != nil {
		log.Printf("music cache tee %s: write failed: %v", t.videoID, err)
		t.abort()
	}
}

// commit keeps the copy when the stream arrived whole.
func (t *streamTee) commit(expected int64) {
	if t == nil || t.done {
		return
	}
	t.done = true
	if t.failed {
		t.cleanup()
		return
	}
	if t.written <= streamCacheMinFileBytes {
		log.Printf("music cache tee %s: only %d bytes; not cached", t.videoID, t.written)
		t.cleanup()
		return
	}
	if expected > 0 && t.written < expected {
		log.Printf("music cache tee %s: short copy (%d of %d bytes); not cached", t.videoID, t.written, expected)
		t.cleanup()
		return
	}
	if err := t.file.Sync(); err != nil {
		log.Printf("music cache tee %s: sync failed: %v", t.videoID, err)
		t.cleanup()
		return
	}
	if err := t.file.Close(); err != nil {
		log.Printf("music cache tee %s: close failed: %v", t.videoID, err)
		t.cleanup()
		return
	}
	t.file = nil
	if err := os.Rename(t.tmpPath, t.finalPath); err != nil {
		log.Printf("music cache tee %s: rename failed: %v", t.videoID, err)
		t.cleanup()
		return
	}
	releaseStreamTeeSlot(t.videoID)
	log.Printf("music cache tee %s: stored on disk (%d bytes)", t.videoID, t.written)
	evictStreamCache(cacheFillMaxBytes())
	EnqueueTrackAnalysis(t.videoID, t.finalPath)
}

// abort throws the partial copy away.
func (t *streamTee) abort() {
	if t == nil || t.done {
		return
	}
	t.failed = true
	t.done = true
	t.cleanup()
}

func (t *streamTee) cleanup() {
	if t.file != nil {
		_ = t.file.Close()
		t.file = nil
	}
	if err := os.Remove(t.tmpPath); err != nil && !os.IsNotExist(err) {
		log.Printf("music cache tee %s: remove failed: %v", t.videoID, err)
	}
	releaseStreamTeeSlot(t.videoID)
}

// evictStreamCache removes the oldest cached tracks until the folder fits maxBytes.
func evictStreamCache(maxBytes int64) {
	dir := getCacheDir()
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}

	type cachedFile struct {
		path    string
		size    int64
		modTime time.Time
	}
	files := make([]cachedFile, 0, len(entries))
	var total int64
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(strings.ToLower(e.Name()), ".mp4") {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		files = append(files, cachedFile{
			path:    filepath.Join(dir, e.Name()),
			size:    info.Size(),
			modTime: info.ModTime(),
		})
		total += info.Size()
	}
	if total <= maxBytes {
		return
	}

	sort.Slice(files, func(i, j int) bool { return files[i].modTime.Before(files[j].modTime) })
	for _, f := range files {
		if total <= maxBytes {
			break
		}
		if err := os.Remove(f.path); err == nil {
			total -= f.size
		}
	}
}

var prefetchSem = make(chan struct{}, 2)

// StartBackgroundStreamPrefetch warms the on-disk stream cache in the background
// (at most 2 concurrent transfers) so upcoming queue tracks start with near-zero delay.
func StartBackgroundStreamPrefetch(videoID string, stream StreamCacheItem) {
	if !cacheFillEnabled() || videoID == "" || stream.URL == "" {
		return
	}
	if len(videoID) > 30 || strings.ContainsAny(videoID, "/\\?%*:|\"<> ") {
		return
	}
	finalPath := filepath.Join(getCacheDir(), videoID+".mp4")
	if _, ok := cachedStreamFileUsable(finalPath); ok {
		return
	}

	select {
	case prefetchSem <- struct{}{}:
	default:
		// Both prefetch slots are already busy; skip without queuing unbounded work.
		return
	}

	go func() {
		defer func() { <-prefetchSem }()
		tee := startStreamTee(videoID)
		if tee == nil {
			return
		}
		complete := false
		var expected int64
		defer func() {
			if complete {
				tee.commit(expected)
			} else {
				tee.abort()
			}
		}()

		ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()

		ua := stream.UserAgent
		if ua == "" {
			ua = defaultStreamUserAgent
		}

		// GoogleVideo throttles un-ranged GETs to ~255 kbps (~90s per track).
		// Download in bounded `&range=start-end` windows so prefetch finishes in ~2-3s
		// without saturating prefetch slots during rapid playback.
		if isGoogleVideoURLFn(stream.URL) {
			complete, expected = prefetchGoogleVideoChunked(ctx, videoID, stream.URL, ua, tee)
			return
		}

		req, err := http.NewRequestWithContext(ctx, http.MethodGet, stream.URL, nil)
		if err != nil {
			return
		}
		req.Header.Set("User-Agent", ua)

		resp, err := upstreamHTTPClient.Do(req)
		if err != nil {
			return
		}
		defer resp.Body.Close()

		if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent {
			if isUpstreamRetryableStatus(resp.StatusCode) {
				GlobalStreamCache.Delete(videoID)
			}
			return
		}
		if !startsAtByteZero(resp.StatusCode, resp.Header.Get("Content-Range")) {
			return
		}
		expected = resp.ContentLength

		buf := make([]byte, 32*1024)
		for {
			n, rErr := resp.Body.Read(buf)
			if n > 0 {
				tee.write(buf[:n])
				if tee.failed {
					return
				}
			}
			if rErr != nil {
				complete = rErr == io.EOF
				return
			}
		}
	}()
}

func prefetchGoogleVideoChunked(ctx context.Context, videoID, rawURL, ua string, tee *streamTee) (bool, int64) {
	chunkSize := googleVideoChunkSize
	if chunkSize <= 0 {
		chunkSize = 2 * 1024 * 1024
	}
	totalSize := parseGoogleVideoContentLength(rawURL)
	var offset int64
	buf := make([]byte, 32*1024)

	for {
		if ctx.Err() != nil {
			return false, totalSize
		}
		if totalSize > 0 && offset >= totalSize {
			return true, totalSize
		}
		chunkEnd := offset + chunkSize - 1
		if totalSize > 0 && chunkEnd >= totalSize {
			chunkEnd = totalSize - 1
		}
		expectedChunk := chunkEnd - offset + 1

		chunkURL, err := withRangeQueryParam(rawURL, offset, chunkEnd)
		if err != nil {
			return false, totalSize
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, chunkURL, nil)
		if err != nil {
			return false, totalSize
		}
		req.Header.Set("User-Agent", ua)

		resp, err := upstreamHTTPClient.Do(req)
		if err != nil {
			return false, totalSize
		}
		if resp.StatusCode == http.StatusRequestedRangeNotSatisfiable {
			resp.Body.Close()
			if totalSize == 0 && offset > 0 {
				return true, offset
			}
			return false, totalSize
		}
		if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent {
			sc := resp.StatusCode
			resp.Body.Close()
			if isUpstreamRetryableStatus(sc) {
				GlobalStreamCache.Delete(videoID)
			}
			return false, totalSize
		}
		if totalSize == 0 && resp.StatusCode == http.StatusPartialContent {
			if _, _, crTotal, ok := parseContentRangeHeader(resp.Header.Get("Content-Range")); ok && crTotal > 0 {
				totalSize = crTotal
			}
		}

		var chunkWritten int64
		lr := io.LimitReader(resp.Body, expectedChunk)
		for {
			n, rErr := lr.Read(buf)
			if n > 0 {
				tee.write(buf[:n])
				if tee.failed {
					resp.Body.Close()
					return false, totalSize
				}
				chunkWritten += int64(n)
				offset += int64(n)
			}
			if rErr != nil {
				resp.Body.Close()
				if rErr != io.EOF {
					return false, totalSize
				}
				break
			}
		}

		if chunkWritten == 0 {
			if totalSize == 0 && offset > 0 {
				return true, offset
			}
			return false, totalSize
		}
		if totalSize == 0 && chunkWritten < expectedChunk {
			return true, offset
		}
		if totalSize > 0 && offset >= totalSize {
			return true, totalSize
		}
	}
}
