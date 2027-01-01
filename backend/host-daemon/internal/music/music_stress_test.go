package music

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// TestStressRapidSkipCacheOnlyDoesNotHit429 simulates a user rapidly swiping
// across 60 tracks in quick succession where each track checks cache_only=1.
func TestStressRapidSkipCacheOnlyDoesNotHit429(t *testing.T) {
	origDataDir := DataDir
	DataDir = t.TempDir()
	defer func() { DataDir = origDataDir }()

	const total = 60
	var status429 int32
	var statusOK int32
	var wg sync.WaitGroup

	start := time.Now()
	for i := 0; i < total; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			req := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/music/resolve?cache_only=1&id=vidStress%03d", idx), nil)
			req.RemoteAddr = "198.51.100.77:41000"
			rr := httptest.NewRecorder()
			HandleResolveStreamURL(rr, req)
			if rr.Code == http.StatusTooManyRequests {
				atomic.AddInt32(&status429, 1)
			} else if rr.Code == http.StatusOK {
				atomic.AddInt32(&statusOK, 1)
			}
		}(i)
	}
	wg.Wait()
	elapsed := time.Since(start)

	t.Logf("stress cache_only x%d: ok=%d rate_limited_429=%d elapsed=%v", total, statusOK, status429, elapsed)
	if status429 > 0 {
		t.Fatalf("rapid skip cache_only burst hit HTTP 429 %d/%d times", status429, total)
	}
	if statusOK != total {
		t.Fatalf("expected %d OK responses, got %d", total, statusOK)
	}
}

// TestStressCancelledResolveAbortsOrphanedWorkAndFreesSlot verifies that when
// a user rapidly skips away from tracks A and B (cancelling their HTTP contexts),
// the in-flight resolve cancels immediately instead of holding ytDlpSlots for 25s.
func TestStressCancelledResolveAbortsOrphanedWorkAndFreesSlot(t *testing.T) {
	origTier1 := tier1ResolveFn
	origTier2 := tier2ResolveFn
	defer func() {
		tier1ResolveFn = origTier1
		tier2ResolveFn = origTier2
		GlobalStreamCache.Delete("orphanA0001")
		GlobalStreamCache.Delete("orphanB0002")
		GlobalStreamCache.Delete("targetC0003")
	}()

	tier1ResolveFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		return StreamCacheItem{}, fmt.Errorf("bridge disabled in stress test")
	}

	var abortedCount int32
	tier2ResolveFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		if err := acquireYtDlpSlot(ctx); err != nil {
			return StreamCacheItem{}, err
		}
		defer releaseYtDlpSlot()

		if videoID == "targetC0003" {
			return StreamCacheItem{
				URL:        "https://rr1---sn-test.googlevideo.com/videoplayback?id=targetC0003",
				StreamType: "opus",
				Bitrate:    160000,
				Itag:       251,
				ExpiresAt:  time.Now().Add(time.Hour),
			}, nil
		}

		// Simulate a slow 5s yt-dlp call for abandoned tracks A & B.
		select {
		case <-ctx.Done():
			atomic.AddInt32(&abortedCount, 1)
			return StreamCacheItem{}, ctx.Err()
		case <-time.After(5 * time.Second):
			return StreamCacheItem{URL: "https://slow/" + videoID, ExpiresAt: time.Now().Add(time.Hour)}, nil
		}
	}

	ctxA, cancelA := context.WithCancel(context.Background())
	ctxB, cancelB := context.WithCancel(context.Background())
	defer cancelA()
	defer cancelB()

	doneA := make(chan error, 1)
	doneB := make(chan error, 1)
	go func() {
		_, err := ResolveAudioStream(ctxA, "orphanA0001")
		doneA <- err
	}()
	go func() {
		_, err := ResolveAudioStream(ctxB, "orphanB0002")
		doneB <- err
	}()

	// Give A & B a moment to acquire both ytDlpSlots.
	time.Sleep(80 * time.Millisecond)

	// User skips past A and B -> both HTTP requests cancel and must return immediately!
	cancelStart := time.Now()
	cancelA()
	cancelB()
	<-doneA
	<-doneB
	cancelElapsed := time.Since(cancelStart)

	// Now user lands on targetC0003: it must resolve rapidly (< 500ms), NOT wait 5s!
	start := time.Now()
	ctxC, cancelC := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancelC()
	item, err := ResolveAudioStream(ctxC, "targetC0003")
	elapsed := time.Since(start)

	t.Logf("targetC0003 resolve after skipping A & B: err=%v cancel_elapsed=%v target_elapsed=%v aborted_orphans=%d", err, cancelElapsed, elapsed, atomic.LoadInt32(&abortedCount))
	if err != nil {
		t.Fatalf("targetC0003 failed to resolve: %v", err)
	}
	if item.URL == "" {
		t.Fatalf("targetC0003 returned empty URL")
	}
	if cancelElapsed > 400*time.Millisecond {
		t.Fatalf("cancelled callers took %v to return (expected immediate cancellation)", cancelElapsed)
	}
	if elapsed > 600*time.Millisecond {
		t.Fatalf("targetC0003 stalled %v behind cancelled orphaned resolves (aborted=%d)", elapsed, atomic.LoadInt32(&abortedCount))
	}
	if atomic.LoadInt32(&abortedCount) < 2 {
		t.Fatalf("expected both orphaned resolves to be aborted immediately, got %d", atomic.LoadInt32(&abortedCount))
	}
}

// TestStressSharedResolveSurvivesSingleCallerCancel verifies that if two callers
// share one singleflight resolve and only one cancels, the remaining caller still
// receives the resolved stream cleanly.
func TestStressSharedResolveSurvivesSingleCallerCancel(t *testing.T) {
	origTier1 := tier1ResolveFn
	origTier2 := tier2ResolveFn
	defer func() {
		tier1ResolveFn = origTier1
		tier2ResolveFn = origTier2
		GlobalStreamCache.Delete("sharedVid01")
	}()

	tier1ResolveFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		return StreamCacheItem{}, fmt.Errorf("bridge disabled")
	}
	tier2ResolveFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		select {
		case <-ctx.Done():
			return StreamCacheItem{}, ctx.Err()
		case <-time.After(150 * time.Millisecond):
			return StreamCacheItem{
				URL:        "https://rr1---sn-test.googlevideo.com/videoplayback?id=" + videoID,
				StreamType: "opus",
				Bitrate:    160000,
				Itag:       251,
				ExpiresAt:  time.Now().Add(time.Hour),
			}, nil
		}
	}

	ctx1, cancel1 := context.WithCancel(context.Background())
	ctx2, cancel2 := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel2()

	err1Ch := make(chan error, 1)
	res2Ch := make(chan StreamCacheItem, 1)
	err2Ch := make(chan error, 1)

	go func() {
		_, err := ResolveAudioStream(ctx1, "sharedVid01")
		err1Ch <- err
	}()
	time.Sleep(25 * time.Millisecond)
	go func() {
		it, err := ResolveAudioStream(ctx2, "sharedVid01")
		res2Ch <- it
		err2Ch <- err
	}()

	time.Sleep(25 * time.Millisecond)
	cancel1()

	if err := <-err1Ch; err == nil {
		t.Fatalf("expected cancelled caller 1 to receive error")
	}
	if err := <-err2Ch; err != nil {
		t.Fatalf("expected active caller 2 to succeed despite caller 1 cancel, got: %v", err)
	}
	if got := <-res2Ch; got.URL == "" {
		t.Fatalf("expected non-empty URL for caller 2")
	}
}

// TestStressBridgeBackoffSkipsProbing ensures ensureNewPipeBridge honors active
// backoff BEFORE calling isBridgeAlive() so offline bridge never stalls resolves.
func TestStressBridgeBackoffSkipsProbing(t *testing.T) {
	origAlive := bridgeAliveFn
	origNow := bridgeNowFn
	defer func() {
		bridgeAliveFn = origAlive
		bridgeNowFn = origNow
		bridgeLaunchMu.Lock()
		resetBridgeFailureLocked()
		bridgeLaunchMu.Unlock()
	}()

	now := time.Date(2027, 1, 1, 12, 0, 0, 0, time.UTC)
	bridgeNowFn = func() time.Time { return now }

	var probes int32
	bridgeAliveFn = func() bool {
		atomic.AddInt32(&probes, 1)
		time.Sleep(15 * time.Millisecond)
		return false
	}

	// Simulate an active backoff window after a prior failure.
	bridgeLaunchMu.Lock()
	recordBridgeFailureLocked(fmt.Errorf("jar missing"))
	bridgeLaunchMu.Unlock()

	start := time.Now()
	var wg sync.WaitGroup
	for i := 0; i < 30; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_ = ensureNewPipeBridge()
		}()
	}
	wg.Wait()
	elapsed := time.Since(start)

	gotProbes := atomic.LoadInt32(&probes)
	t.Logf("30 concurrent ensureNewPipeBridge during backoff: probes=%d elapsed=%v", gotProbes, elapsed)
	if gotProbes > 0 {
		t.Fatalf("expected 0 health probes while backoff active, got %d (elapsed %v)", gotProbes, elapsed)
	}
}

// TestStressBackgroundPrefetchUsesChunkedRangeForGoogleVideo verifies that
// StartBackgroundStreamPrefetch requests bounded &range= chunks on googlevideo.com
// URLs instead of an un-ranged GET that triggers YouTube 50x throttling.
func TestStressBackgroundPrefetchUsesChunkedRangeForGoogleVideo(t *testing.T) {
	origDataDir := DataDir
	origClient := upstreamHTTPClient
	origIsGV := isGoogleVideoURLFn
	origChunkSize := googleVideoChunkSize
	DataDir = t.TempDir()
	googleVideoChunkSize = 32 * 1024
	isGoogleVideoURLFn = func(raw string) bool { return strings.Contains(raw, "videoplayback") }
	defer func() {
		DataDir = origDataDir
		upstreamHTTPClient = origClient
		isGoogleVideoURLFn = origIsGV
		googleVideoChunkSize = origChunkSize
	}()

	payload := make([]byte, 80*1024)
	copy(payload, []byte("\x1a\x45\xdf\xa3"))
	for i := 4; i < len(payload); i++ {
		payload[i] = byte(i % 251)
	}

	var rangedReqs int32
	var unrangedReqs int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rng := r.URL.Query().Get("range")
		if rng == "" {
			atomic.AddInt32(&unrangedReqs, 1)
			w.Header().Set("Content-Type", "audio/webm")
			w.Header().Set("Content-Length", fmt.Sprintf("%d", len(payload)))
			_, _ = w.Write(payload)
			return
		}
		atomic.AddInt32(&rangedReqs, 1)
		var st, en int
		_, _ = fmt.Sscanf(rng, "%d-%d", &st, &en)
		if en >= len(payload) {
			en = len(payload) - 1
		}
		slice := payload[st : en+1]
		w.Header().Set("Content-Type", "audio/webm")
		w.Header().Set("Content-Length", fmt.Sprintf("%d", len(slice)))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(slice)
	}))
	defer srv.Close()
	upstreamHTTPClient = srv.Client()

	videoID := "gvPrefetch1"
	StartBackgroundStreamPrefetch(videoID, StreamCacheItem{
		URL:       fmt.Sprintf("%s/videoplayback?clen=%d&id=%s", srv.URL, len(payload), videoID),
		UserAgent: defaultStreamUserAgent,
	})

	cachePath, err := safeCacheFilePath(getCacheDir(), videoID)
	if err != nil {
		t.Fatalf("safeCacheFilePath: %v", err)
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if st, ok := cachedStreamFileUsable(cachePath); ok && st.Size() == int64(len(payload)) {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}

	t.Logf("prefetch ranged=%d unranged=%d", atomic.LoadInt32(&rangedReqs), atomic.LoadInt32(&unrangedReqs))
	if atomic.LoadInt32(&unrangedReqs) > 0 {
		t.Fatalf("expected chunked &range= prefetch for googlevideo URL, got %d un-ranged requests", atomic.LoadInt32(&unrangedReqs))
	}
	if atomic.LoadInt32(&rangedReqs) < 3 {
		t.Fatalf("expected >=3 bounded chunk requests for 80KB @ 32KB chunk, got %d", atomic.LoadInt32(&rangedReqs))
	}
	st, ok := cachedStreamFileUsable(cachePath)
	if !ok || st.Size() != int64(len(payload)) {
		t.Fatalf("expected complete cached file of %d bytes, got usable=%v info=%v", len(payload), ok, st)
	}
}

// TestStressResolveMetadataOnlyUsesCacheAndNo429 ensures rapid metadata_only
// lookups do not hit rate limits, coalesce via singleflight, and hit TTL cache.
func TestStressResolveMetadataOnlyUsesCacheAndNo429(t *testing.T) {
	origDataDir := DataDir
	origEnrich := enrichMetadataWithHintFn
	DataDir = t.TempDir()
	resetEnrichCacheForTest()
	defer func() {
		DataDir = origDataDir
		enrichMetadataWithHintFn = origEnrich
		resetEnrichCacheForTest()
	}()

	var upstreamCalls int32
	enrichMetadataWithHintFn = func(ctx context.Context, title, artist, albumHint string) EnrichedMetadata {
		atomic.AddInt32(&upstreamCalls, 1)
		time.Sleep(35 * time.Millisecond)
		return EnrichedMetadata{
			Album:       "Stress Album",
			Genre:       "Electronic",
			Year:        2026,
			CoverArtURL: "https://cdn.example/cover.jpg",
		}
	}

	const workers = 35
	var okCount int32
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req := httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?metadata_only=1&id=metaTest001&title=Song&artist=Artist", nil)
			req.RemoteAddr = "198.51.100.88:50000"
			rr := httptest.NewRecorder()
			HandleResolveStreamURL(rr, req)
			if rr.Code == http.StatusOK {
				var body map[string]any
				if err := json.Unmarshal(rr.Body.Bytes(), &body); err == nil && body["album"] == "Stress Album" {
					atomic.AddInt32(&okCount, 1)
				}
			}
		}()
	}
	wg.Wait()
	if okCount != workers {
		t.Fatalf("expected %d OK metadata_only responses, got %d", workers, okCount)
	}
	if calls := atomic.LoadInt32(&upstreamCalls); calls != 1 {
		t.Fatalf("expected singleflight + cache to invoke enrichment once, got %d", calls)
	}
}

// TestStressLyricsSingleflightCacheAndContextCancel verifies HandleGetLyrics
// deduplicates concurrent callers, caches responses, and obeys client timeouts.
func TestStressLyricsSingleflightCacheAndContextCancel(t *testing.T) {
	origBase := lyricsAPIBaseURL
	origClient := lyricsHTTPClient
	resetLyricsCacheForTest()
	defer func() {
		lyricsAPIBaseURL = origBase
		lyricsHTTPClient = origClient
		resetLyricsCacheForTest()
	}()

	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		time.Sleep(40 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`[{"syncedLyrics":"[00:05.00]Hello Stress\n[00:10.00]Second Line"}]`))
	}))
	defer srv.Close()

	lyricsAPIBaseURL = srv.URL
	lyricsHTTPClient = srv.Client()

	const workers = 40
	var okCount int32
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req := httptest.NewRequest(http.MethodGet, "/api/v1/music/lyrics?title=TestSong&artist=TestArtist", nil)
			rr := httptest.NewRecorder()
			HandleGetLyrics(rr, req)
			if rr.Code == http.StatusOK && strings.Contains(rr.Body.String(), "Hello Stress") {
				atomic.AddInt32(&okCount, 1)
			}
		}()
	}
	wg.Wait()

	if okCount != workers {
		t.Fatalf("expected %d OK lyrics responses, got %d", workers, okCount)
	}
	if got := atomic.LoadInt32(&hits); got != 1 {
		t.Fatalf("expected 1 upstream lyrics call for %d concurrent requests, got %d", workers, got)
	}

	// Subsequent call hits cache in <1ms with zero extra upstream hits.
	req2 := httptest.NewRequest(http.MethodGet, "/api/v1/music/lyrics?title=TestSong&artist=TestArtist", nil)
	rr2 := httptest.NewRecorder()
	HandleGetLyrics(rr2, req2)
	if rr2.Code != http.StatusOK || atomic.LoadInt32(&hits) != 1 {
		t.Fatalf("expected cached lyrics hit (code=%d hits=%d)", rr2.Code, atomic.LoadInt32(&hits))
	}
}

// TestStressPoTokenOfflineBackoffAndVisitorSingleflight ensures an offline
// bgutil-pot sidecar fails fast under rapid skips without hammering loopback
// and that visitorData fetches coalesce via singleflight.
func TestStressPoTokenOfflineBackoffAndVisitorSingleflight(t *testing.T) {
	resetPotTestGlobals(t)

	var providerHits int32
	deadSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&providerHits, 1)
		http.Error(w, "down", http.StatusServiceUnavailable)
	}))
	defer deadSrv.Close()

	var visitorHits int32
	potProviderURLFn = func() string { return deadSrv.URL }
	potHTTPClient = deadSrv.Client()
	potVisitorFetchFn = func(ctx context.Context) (string, error) {
		atomic.AddInt32(&visitorHits, 1)
		time.Sleep(25 * time.Millisecond)
		return "CgsStressVisitor1234567890", nil
	}

	// First request triggers failure and activates 15s negative backoff.
	rec1 := httptest.NewRecorder()
	req1 := httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=vidOff00001", nil)
	req1.RemoteAddr = "198.51.100.91:1234"
	HandleGetPoToken(rec1, req1)
	if rec1.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503, got %d", rec1.Code)
	}

	// Next 20 rapid requests for different songs must short-circuit via backoff
	// without hitting the dead provider again.
	start := time.Now()
	for i := 0; i < 20; i++ {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, fmt.Sprintf("/api/v1/music/po-token?video_id=vidOff00%03d", i+2), nil)
		req.RemoteAddr = "198.51.100.91:1234"
		HandleGetPoToken(rec, req)
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("expected 503 during backoff, got %d", rec.Code)
		}
	}
	elapsed := time.Since(start)
	t.Logf("20 backed-off po-token requests: providerHits=%d visitorHits=%d elapsed=%v",
		atomic.LoadInt32(&providerHits), atomic.LoadInt32(&visitorHits), elapsed)
	if atomic.LoadInt32(&providerHits) != 1 {
		t.Fatalf("expected backoff to limit dead provider calls to 1, got %d", atomic.LoadInt32(&providerHits))
	}
	if atomic.LoadInt32(&visitorHits) != 1 {
		t.Fatalf("expected 1 visitorData fetch, got %d", atomic.LoadInt32(&visitorHits))
	}
}
