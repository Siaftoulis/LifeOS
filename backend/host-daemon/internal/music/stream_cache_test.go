package music

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestStreamCacheLRU(t *testing.T) {
	cache := NewStreamCache(2)

	item1 := StreamCacheItem{URL: "https://stream1", StreamType: "opus", Bitrate: 160000, ExpiresAt: time.Now().Add(1 * time.Hour)}
	item2 := StreamCacheItem{URL: "https://stream2", StreamType: "aac", Bitrate: 128000, ExpiresAt: time.Now().Add(1 * time.Hour)}
	item3 := StreamCacheItem{URL: "https://stream3", StreamType: "opus", Bitrate: 160000, ExpiresAt: time.Now().Add(1 * time.Hour)}

	cache.Set("v1", item1)
	cache.Set("v2", item2)

	if val, ok := cache.Get("v1"); !ok || val.URL != "https://stream1" {
		t.Fatalf("Expected v1 to be in cache")
	}

	// Adding v3 should evict v2 (since v1 was accessed recently)
	cache.Set("v3", item3)

	if _, ok := cache.Get("v2"); ok {
		t.Errorf("Expected v2 to be evicted from cache")
	}

	if _, ok := cache.Get("v1"); !ok {
		t.Errorf("Expected v1 to still be in cache")
	}

	if _, ok := cache.Get("v3"); !ok {
		t.Errorf("Expected v3 to be in cache")
	}
}

func TestStreamCacheExpiry(t *testing.T) {
	cache := NewStreamCache(10)
	expired := StreamCacheItem{
		URL:        "https://expired",
		StreamType: "opus",
		ExpiresAt:  time.Now().Add(-10 * time.Second),
	}
	cache.Set("vexp", expired)

	if _, ok := cache.Get("vexp"); ok {
		t.Errorf("Expected expired item to be evicted on Get")
	}
}

func TestStreamCacheDeleteAndExpiryCap(t *testing.T) {
	cache := NewStreamCache(10)
	cache.Set("v1", StreamCacheItem{
		URL:       "https://stale",
		ExpiresAt: time.Now().Add(2 * time.Hour),
	})
	cache.Delete("v1")
	if _, ok := cache.Get("v1"); ok {
		t.Fatalf("Expected deleted entry to be evicted")
	}

	now := time.Unix(1_700_000_000, 0)
	// Capped at 4h when expire is far in the future
	farExp := computeStreamExpiry("https://googlevideo.com/videoplayback?expire=1700030000", now)
	if farExp.Sub(now) != maxStreamCacheTTL {
		t.Errorf("Expected expiry capped at %v, got %v", maxStreamCacheTTL, farExp.Sub(now))
	}
	// Earlier than 4h when signed URL expires in 2h -> 2h - 15m = 1h45m
	soonExp := computeStreamExpiry("https://googlevideo.com/videoplayback?expire=1700007200", now)
	expectedSoon := 2*time.Hour - 15*time.Minute
	if soonExp.Sub(now) != expectedSoon {
		t.Errorf("Expected expiry %v, got %v", expectedSoon, soonExp.Sub(now))
	}
}

func TestProxyLiveAudio403ReResolveAndRetry(t *testing.T) {
	origResolve := resolveAudioStreamFn
	origReliable := resolveAudioStreamReliableFn
	origClient := upstreamHTTPClient
	defer func() {
		resolveAudioStreamFn = origResolve
		resolveAudioStreamReliableFn = origReliable
		upstreamHTTPClient = origClient
		GlobalStreamCache.Delete("vid403ok")
	}()

	var hits int32
	// WebM magic header bytes + payload
	webmPayload := append([]byte("\x1a\x45\xdf\xa3"), []byte("opus-audio-frame-data")...)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := atomic.AddInt32(&hits, 1)
		if r.URL.Path == "/stale" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		// Simulate YouTube returning generic octet-stream for WebM/Opus
		w.Header().Set("Content-Type", "application/octet-stream")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(webmPayload)
		_ = n
	}))
	defer srv.Close()

	// Seed stale entry in GlobalStreamCache
	GlobalStreamCache.Set("vid403ok", StreamCacheItem{
		URL:        srv.URL + "/stale",
		StreamType: "opus",
		Itag:       251,
		ExpiresAt:  time.Now().Add(time.Hour),
	})

	var resolveCalls int32
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		if cached, ok := GlobalStreamCache.Get(videoID); ok {
			return cached, nil
		}
		atomic.AddInt32(&resolveCalls, 1)
		fresh := StreamCacheItem{
			URL:        srv.URL + "/fresh",
			StreamType: "opus",
			Itag:       251,
			ExpiresAt:  time.Now().Add(time.Hour),
		}
		GlobalStreamCache.Set(videoID, fresh)
		return fresh, nil
	}
	resolveAudioStreamReliableFn = resolveAudioStreamFn
	upstreamHTTPClient = srv.Client()

	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=vid403ok&proxy=true", nil)
	rec := httptest.NewRecorder()
	HandleYTStream(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("Expected 200 after automatic 403 re-resolve, got %d (X-Stream-Error=%q)", rec.Code, rec.Header().Get("X-Stream-Error"))
	}
	if atomic.LoadInt32(&resolveCalls) != 1 {
		t.Errorf("Expected exactly 1 re-resolve call, got %d", resolveCalls)
	}
	ct := rec.Header().Get("Content-Type")
	if !strings.HasPrefix(ct, "audio/webm") {
		t.Errorf("Expected audio/webm Content-Type for itag 251 Opus stream, got %q", ct)
	}
	if rec.Body.Len() != len(webmPayload) {
		t.Errorf("Expected full payload (%d bytes), got %d", len(webmPayload), rec.Body.Len())
	}
}

func TestProxyLiveAudioPersistent403Returns502AndEvictsCache(t *testing.T) {
	origResolve := resolveAudioStreamFn
	origReliable := resolveAudioStreamReliableFn
	origClient := upstreamHTTPClient
	defer func() {
		resolveAudioStreamFn = origResolve
		resolveAudioStreamReliableFn = origReliable
		upstreamHTTPClient = origClient
		GlobalStreamCache.Delete("vid403fail")
	}()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
	}))
	defer srv.Close()

	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		item := StreamCacheItem{
			URL:        srv.URL + "/always403",
			StreamType: "opus",
			Itag:       251,
			ExpiresAt:  time.Now().Add(time.Hour),
		}
		GlobalStreamCache.Set(videoID, item)
		return item, nil
	}
	resolveAudioStreamReliableFn = resolveAudioStreamFn
	upstreamHTTPClient = srv.Client()

	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=vid403fail", nil)
	rec := httptest.NewRecorder()
	HandleYTStream(rec, req)

	if rec.Code != http.StatusBadGateway {
		t.Fatalf("Expected 502 on persistent upstream 403, got %d", rec.Code)
	}
	if got := rec.Header().Get("X-Stream-Error"); got != "upstream-403" {
		t.Errorf("Expected X-Stream-Error=upstream-403, got %q", got)
	}
	if _, ok := GlobalStreamCache.Get("vid403fail"); ok {
		t.Errorf("Stale cache entry must not survive upstream 403 rejection")
	}
}

func TestResolveAudioContentTypeMatrix(t *testing.T) {
	cases := []struct {
		name       string
		sniff      []byte
		stream     StreamCacheItem
		upstreamCT string
		wantPrefix string
	}{
		{
			name:       "itag 251 with empty upstream CT",
			stream:     StreamCacheItem{Itag: 251, StreamType: "opus"},
			upstreamCT: "",
			wantPrefix: "audio/webm",
		},
		{
			name:       "itag 251 with application/octet-stream",
			stream:     StreamCacheItem{Itag: 251, StreamType: "opus"},
			upstreamCT: "application/octet-stream",
			wantPrefix: "audio/webm",
		},
		{
			name:       "itag 140 AAC",
			stream:     StreamCacheItem{Itag: 140, StreamType: "aac"},
			upstreamCT: "video/mp4",
			wantPrefix: "audio/mp4",
		},
		{
			name:       "preserves concrete upstream audio/*",
			stream:     StreamCacheItem{Itag: 251, StreamType: "opus"},
			upstreamCT: "audio/ogg; codecs=opus",
			wantPrefix: "audio/ogg",
		},
		{
			name:       "magic sniff WebM overrides misleading CT",
			sniff:      []byte("\x1a\x45\xdf\xa3payload"),
			stream:     StreamCacheItem{Itag: 140, StreamType: "aac"},
			upstreamCT: "application/octet-stream",
			wantPrefix: "audio/webm",
		},
		{
			name:       "magic sniff MP4 ftyp",
			sniff:      []byte("\x00\x00\x00\x20ftypM4A "),
			stream:     StreamCacheItem{},
			upstreamCT: "",
			wantPrefix: "audio/mp4",
		},
	}

	for _, tc := range cases {
		got := resolveAudioContentType(tc.sniff, tc.stream, tc.upstreamCT)
		if !strings.HasPrefix(got, tc.wantPrefix) {
			t.Errorf("%s: got %q, want prefix %q", tc.name, got, tc.wantPrefix)
		}
	}
}

func TestHandleGetStreamAcceptsPathStyleAndQueryStyle(t *testing.T) {
	origResolve := resolveAudioStreamFn
	origClient := upstreamHTTPClient
	defer func() {
		resolveAudioStreamFn = origResolve
		upstreamHTTPClient = origClient
	}()

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "audio/mp4")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("\x00\x00\x00\x20ftypM4A "))
	}))
	defer srv.Close()

	var resolvedID string
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		resolvedID = videoID
		return StreamCacheItem{URL: srv.URL, Itag: 140, StreamType: "aac", ExpiresAt: time.Now().Add(time.Hour)}, nil
	}
	upstreamHTTPClient = srv.Client()

	// Legacy path-style URL (e.g. /api/v1/music/stream/abc123.mp3) must NOT 400
	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/stream/abc123.mp3", nil)
	rec := httptest.NewRecorder()
	HandleGetStream(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("Expected 200 for path-style stream URL, got %d", rec.Code)
	}
	if resolvedID != "abc123" {
		t.Errorf("Expected stripped track ID 'abc123', got %q", resolvedID)
	}
}

func TestBridgeBackoffPreventsRepeatedStalls(t *testing.T) {
	origAlive := bridgeAliveFn
	origNow := bridgeNowFn
	defer func() {
		bridgeAliveFn = origAlive
		bridgeNowFn = origNow
		bridgeLaunchMu.Lock()
		resetBridgeFailureLocked()
		bridgeLaunchMu.Unlock()
	}()

	now := time.Unix(1_700_000_000, 0)
	bridgeAliveFn = func() bool { return false }
	bridgeNowFn = func() time.Time { return now }

	t.Setenv("NEWPIPE_BRIDGE_JAR", "")
	bridgeLaunchMu.Lock()
	resetBridgeFailureLocked()
	bridgeLaunchMu.Unlock()

	err1 := ensureNewPipeBridge()
	if err1 == nil {
		t.Fatalf("Expected error when bridge jar is missing")
	}

	// Immediate second call should hit negative cache/backoff immediately
	err2 := ensureNewPipeBridge()
	if err2 == nil || !strings.Contains(err2.Error(), "backoff active") {
		t.Fatalf("Expected immediate backoff error, got: %v", err2)
	}

	// Advancing past backoff clears the negative cache window
	now = now.Add(5 * time.Second)
	err3 := ensureNewPipeBridge()
	if err3 == nil || strings.Contains(err3.Error(), "backoff active") {
		t.Fatalf("Expected fresh attempt after backoff expired, got: %v", err3)
	}
}

func TestResolveAudioStreamWaterfallAndFallback(t *testing.T) {
	origT1, origT2 := tier1ResolveFn, tier2ResolveFn
	defer func() {
		tier1ResolveFn, tier2ResolveFn = origT1, origT2
		GlobalStreamCache.Delete("waterfall_vid")
	}()

	var t1Calls, t2Calls int32
	tier1ResolveFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		atomic.AddInt32(&t1Calls, 1)
		return StreamCacheItem{}, context.DeadlineExceeded
	}
	tier2ResolveFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		atomic.AddInt32(&t2Calls, 1)
		return StreamCacheItem{
			URL:        "https://googlevideo.com/videoplayback?itag=251",
			StreamType: "opus",
			Bitrate:    140000,
			Itag:       251,
			UserAgent:  defaultStreamUserAgent,
			ExpiresAt:  time.Now().Add(2 * time.Hour),
		}, nil
	}

	item, err := ResolveAudioStream(context.Background(), "waterfall_vid")
	if err != nil {
		t.Fatalf("Expected waterfall fallback to succeed, got error: %v", err)
	}
	if item.Itag != 251 || item.StreamType != "opus" {
		t.Errorf("Unexpected stream item: %+v", item)
	}
	if atomic.LoadInt32(&t1Calls) != 1 || atomic.LoadInt32(&t2Calls) != 1 {
		t.Errorf("Expected 1 call per tier, got t1=%d t2=%d", t1Calls, t2Calls)
	}

	// Second call must hit cache (no tier calls)
	item2, err := ResolveAudioStream(context.Background(), "waterfall_vid")
	if err != nil || item2.URL != item.URL {
		t.Fatalf("Expected cached result on second call, got %+v, err=%v", item2, err)
	}
	if atomic.LoadInt32(&t2Calls) != 1 {
		t.Errorf("Expected cache hit without re-invoking tier 2, got %d calls", t2Calls)
	}
}
