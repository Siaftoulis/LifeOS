package music

import (
	"os"
	"path/filepath"
	"testing"
)

func useTempDataDir(t *testing.T) string {
	t.Helper()
	previous := DataDir
	DataDir = t.TempDir()
	t.Cleanup(func() { DataDir = previous })
	t.Setenv("MUSIC_CACHE_FILL", "1")
	t.Setenv("MUSIC_CACHE_MAX_MB", "100")
	return DataDir
}

// buildTeeStream writes n bytes of WebM-looking audio through a tee, the same
// way proxyLiveAudio feeds it while bytes go to the player.
func buildTeeStream(t *testing.T, tee *streamTee, n int) {
	t.Helper()
	if tee == nil {
		t.Fatal("startStreamTee returned nil")
	}
	head := []byte{0x1a, 0x45, 0xdf, 0xa3, 0x01, 0x02, 0x03, 0x04}
	chunk := make([]byte, 8192)
	copy(chunk, head)
	written := 0
	for written < n {
		size := min(len(chunk), n-written)
		tee.write(chunk[:size])
		written += size
	}
}

func cachePaths(t *testing.T, videoID string) (finalPath, partPath string) {
	t.Helper()
	return filepath.Join(getCacheDir(), videoID+".mp4"),
		filepath.Join(getCacheDir(), ".tee-"+videoID+".part")
}

// A whole stream must become a cached file that playback can serve.
func TestStreamTeeKeepsWholeStream(t *testing.T) {
	useTempDataDir(t)
	const videoID = "wholeTrack001"

	tee := startStreamTee(videoID)
	buildTeeStream(t, tee, 60000)
	tee.commit(60000)

	finalPath, partPath := cachePaths(t, videoID)
	if _, ok := cachedStreamFileUsable(finalPath); !ok {
		t.Fatalf("whole stream must be cached and usable at %s", finalPath)
	}
	if _, err := os.Stat(partPath); !os.IsNotExist(err) {
		t.Fatalf("scratch file must be gone, stat err = %v", err)
	}
	teeMu.Lock()
	inFlight := teeInFlight[videoID]
	teeMu.Unlock()
	if inFlight {
		t.Fatal("track must not stay marked as in flight")
	}
}

// A stream that stops in the middle must leave nothing behind.
func TestStreamTeeDropsHalfStream(t *testing.T) {
	useTempDataDir(t)
	const videoID = "halfTrack0001"

	tee := startStreamTee(videoID)
	buildTeeStream(t, tee, 60000)
	tee.abort()

	finalPath, partPath := cachePaths(t, videoID)
	if _, err := os.Stat(finalPath); !os.IsNotExist(err) {
		t.Fatalf("half stream must not leave a cached file, stat err = %v", err)
	}
	if _, err := os.Stat(partPath); !os.IsNotExist(err) {
		t.Fatalf("half stream must not leave a scratch file, stat err = %v", err)
	}
	if _, ok := cachedStreamFileUsable(finalPath); ok {
		t.Fatal("half stream must never be servable")
	}
}

// A stream that ends early but claims success must still be dropped: fewer
// bytes than the upstream announced means the copy is not whole.
func TestStreamTeeDropsShortStream(t *testing.T) {
	useTempDataDir(t)
	const videoID = "shortTrack001"

	tee := startStreamTee(videoID)
	buildTeeStream(t, tee, 60000)
	tee.commit(120000) // upstream said twice as many bytes

	finalPath, _ := cachePaths(t, videoID)
	if _, err := os.Stat(finalPath); !os.IsNotExist(err) {
		t.Fatalf("short copy must not be cached, stat err = %v", err)
	}
}

// A second copy for the same track must not start while one is running.
func TestStreamTeeSingleCopyPerTrack(t *testing.T) {
	useTempDataDir(t)
	const videoID = "busyTrack0001"

	first := startStreamTee(videoID)
	if first == nil {
		t.Fatal("first copy must start")
	}
	if second := startStreamTee(videoID); second != nil {
		t.Fatal("second copy must not start for the same track")
	}
	buildTeeStream(t, first, 60000)
	first.commit(60000)

	if third := startStreamTee(videoID); third != nil {
		third.abort()
		t.Fatal("no new copy must start when a whole file is already cached")
	}
}
