package music

import (
	"io"
	"os"
	"time"
)

const (
	// streamCacheMinFileBytes is the smallest on-disk copy that can hold a whole track.
	streamCacheMinFileBytes = 50000

	// streamCacheMaxAge is how long an on-disk copy stays trusted. Older
	// copies are dropped and resolved again instead of served.
	streamCacheMaxAge = 7 * 24 * time.Hour
)

// cachedStreamFileUsable reports whether the on-disk copy can be served as a
// whole track. A file that is too small, older than streamCacheMaxAge, or does
// not start like audio (for example a saved HTML or JSON error page) is stale.
// Serving such a file makes the client wait for audio that never arrives, so
// the caller must resolve a live stream instead.
func cachedStreamFileUsable(path string) (os.FileInfo, bool) {
	stat, err := os.Stat(path)
	if err != nil || stat.IsDir() || stat.Size() <= streamCacheMinFileBytes {
		return stat, false
	}
	if time.Since(stat.ModTime()) > streamCacheMaxAge {
		return stat, false
	}
	f, err := os.Open(path)
	if err != nil {
		return stat, false
	}
	defer f.Close()

	// Read 64 bytes: an MP4 can have another box (free, wide) before ftyp,
	// so the ftyp marker may not sit in the first 16 bytes.
	head := make([]byte, 64)
	n, _ := io.ReadFull(f, head)
	if n < 4 {
		return stat, false
	}
	head = head[:n]
	switch head[0] {
	case '<', '{', '[':
		return stat, false
	}
	if sniffMagicAudioContentType(head) == "" {
		return stat, false
	}
	return stat, true
}
