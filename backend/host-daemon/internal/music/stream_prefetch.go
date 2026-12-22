package music

import (
	"context"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// Background stream prefetch: warm the on-disk stream cache while the current
// track plays, so the next track starts from disk (206 on local file) with no
// resolve wait and no proxy hop.
const (
	prefetchMinFileBytes  = 50000
	prefetchMaxDiskBytes  = int64(1200) << 20
	prefetchMaxFileCount  = 60
	prefetchMaxTrackBytes = int64(40) << 20
	prefetchMaxConcurrent = 2
)

var (
	prefetchMu         sync.Mutex
	prefetchActive     = make(map[string]bool)
	prefetchRunning    int
	prefetchHTTPClient = &http.Client{Timeout: 90 * time.Second}
)

// cachedStreamPath returns the same path serveYTStreamByID reads from disk.
func cachedStreamPath(videoID string) string {
	return filepath.Join(getCacheDir(), videoID+".mp4")
}

func prefetchFileReady(path string) bool {
	stat, err := os.Stat(path)
	return err == nil && stat.Size() > prefetchMinFileBytes
}

// PrefetchStreamAudio warms the on-disk stream cache for videoID in the
// background. A later play is served straight from disk.
func PrefetchStreamAudio(videoID string) {
	videoID = strings.TrimSpace(videoID)
	if videoID == "" || len(videoID) > 30 || strings.ContainsAny(videoID, "/\\?%*:|\"<> ") {
		return
	}
	if prefetchFileReady(cachedStreamPath(videoID)) {
		return
	}

	prefetchMu.Lock()
	if prefetchActive[videoID] || prefetchRunning >= prefetchMaxConcurrent {
		prefetchMu.Unlock()
		return
	}
	prefetchActive[videoID] = true
	prefetchRunning++
	prefetchMu.Unlock()

	go func() {
		defer func() {
			prefetchMu.Lock()
			delete(prefetchActive, videoID)
			prefetchRunning--
			prefetchMu.Unlock()
		}()
		if err := downloadStreamToCache(videoID); err != nil {
			log.Printf("music prefetch %s skipped: %v", videoID, err)
		}
	}()
}

func downloadStreamToCache(videoID string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()

	item, err := ResolveAudioStream(ctx, videoID)
	if err != nil {
		return err
	}

	finalPath := cachedStreamPath(videoID)
	if prefetchFileReady(finalPath) {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(finalPath), 0755); err != nil {
		return err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, item.URL, nil)
	if err != nil {
		return err
	}
	ua := item.UserAgent
	if ua == "" {
		ua = defaultStreamUserAgent
	}
	req.Header.Set("User-Agent", ua)

	resp, err := prefetchHTTPClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("upstream HTTP %d", resp.StatusCode)
	}
	if resp.ContentLength > prefetchMaxTrackBytes {
		return fmt.Errorf("track too large (%d bytes)", resp.ContentLength)
	}

	tmpPath := finalPath + ".part"
	f, err := os.Create(tmpPath)
	if err != nil {
		return err
	}
	written, copyErr := io.Copy(f, io.LimitReader(resp.Body, prefetchMaxTrackBytes+1))
	closeErr := f.Close()
	if copyErr != nil || closeErr != nil {
		_ = os.Remove(tmpPath)
		return fmt.Errorf("copy stream: %v %v", copyErr, closeErr)
	}
	if written > prefetchMaxTrackBytes {
		_ = os.Remove(tmpPath)
		return fmt.Errorf("track larger than prefetch limit")
	}
	if written <= prefetchMinFileBytes {
		_ = os.Remove(tmpPath)
		return fmt.Errorf("short download (%d bytes)", written)
	}
	if err := os.Rename(tmpPath, finalPath); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}

	enforcePrefetchLimit()
	return nil
}

// enforcePrefetchLimit keeps the stream cache dir bounded by deleting the
// oldest cached tracks first.
func enforcePrefetchLimit() {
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
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".mp4") {
			continue
		}
		info, statErr := entry.Info()
		if statErr != nil {
			continue
		}
		files = append(files, cachedFile{
			path:    filepath.Join(dir, entry.Name()),
			size:    info.Size(),
			modTime: info.ModTime(),
		})
		total += info.Size()
	}

	if len(files) <= prefetchMaxFileCount && total <= prefetchMaxDiskBytes {
		return
	}

	sort.Slice(files, func(i, j int) bool { return files[i].modTime.Before(files[j].modTime) })
	for _, f := range files {
		if len(files) <= prefetchMaxFileCount && total <= prefetchMaxDiskBytes {
			return
		}
		if err := os.Remove(f.path); err != nil {
			continue
		}
		total -= f.size
		for i := range files {
			if files[i].path == f.path {
				files = append(files[:i], files[i+1:]...)
				break
			}
		}
	}
}
