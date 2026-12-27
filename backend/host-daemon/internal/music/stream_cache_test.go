package music

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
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

func TestInferBridgeUserAgent(t *testing.T) {
	if got := inferBridgeUserAgent("https://rr1---sn-x.googlevideo.com/videoplayback?c=ANDROID&cver=19.28.35", ""); !strings.HasPrefix(got, "com.google.android.youtube/19.28.35 ") {
		t.Errorf("expected Android UA matching cver, got %q", got)
	}
	if got := inferBridgeUserAgent("https://rr1---sn-x.googlevideo.com/videoplayback?c=IOS&cver=19.28.1", ""); !strings.HasPrefix(got, "com.google.ios.youtube/19.28.1 ") {
		t.Errorf("expected iOS UA matching cver, got %q", got)
	}
	if got := inferBridgeUserAgent("https://rr1---sn-x.googlevideo.com/videoplayback?c=WEB", ""); got != defaultStreamUserAgent {
		t.Errorf("expected default browser UA for c=WEB, got %q", got)
	}
	if got := inferBridgeUserAgent("https://rr1---sn-x.googlevideo.com/videoplayback", "CustomBridgeUA/1.0"); got != "CustomBridgeUA/1.0" {
		t.Errorf("expected explicit bridge UA preserved, got %q", got)
	}
	if got := inferBridgeUserAgent("https://rr1---sn-x.googlevideo.com/videoplayback", ""); got == "" || strings.Contains(got, "Chrome/120.0") {
		t.Errorf("expected non-empty client UA without stale Chrome/120.0, got %q", got)
	}
}

func TestUpstreamHTTPClientDedicatedTransport(t *testing.T) {
	if upstreamHTTPClient == http.DefaultClient {
		t.Fatalf("upstreamHTTPClient must not be http.DefaultClient")
	}
	if upstreamHTTPClient.Timeout != 0 {
		t.Fatalf("upstreamHTTPClient must have no overall Timeout so long streams are not cut off, got %v", upstreamHTTPClient.Timeout)
	}
	tr, ok := upstreamHTTPClient.Transport.(*http.Transport)
	if !ok || tr == nil {
		t.Fatalf("expected dedicated *http.Transport on upstreamHTTPClient")
	}
	if tr.MaxIdleConnsPerHost != 16 || tr.IdleConnTimeout != 60*time.Second || tr.ResponseHeaderTimeout != 10*time.Second {
		t.Fatalf("unexpected transport tuning: MaxIdleConnsPerHost=%d IdleConnTimeout=%v ResponseHeaderTimeout=%v",
			tr.MaxIdleConnsPerHost, tr.IdleConnTimeout, tr.ResponseHeaderTimeout)
	}
}

func TestProxyLiveAudioGoogleVideoBoundedRangeChunking(t *testing.T) {
	useTempDataDir(t)

	origResolve := resolveAudioStreamFn
	origReliable := resolveAudioStreamReliableFn
	origClient := upstreamHTTPClient
	origGV := isGoogleVideoURLFn
	origChunk := googleVideoChunkSize
	defer func() {
		resolveAudioStreamFn = origResolve
		resolveAudioStreamReliableFn = origReliable
		upstreamHTTPClient = origClient
		isGoogleVideoURLFn = origGV
		googleVideoChunkSize = origChunk
		GlobalStreamCache.Delete("gvChunkVid1")
		clearLiveSession("gvChunkVid1")
	}()

	payload := make([]byte, 3500)
	copy(payload[:4], []byte("\x1a\x45\xdf\xa3"))
	for i := 4; i < len(payload); i++ {
		payload[i] = byte((i * 7) % 251)
	}

	var mu sync.Mutex
	var seenRanges []string
	var sawRangeHeader bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		if r.Header.Get("Range") != "" {
			sawRangeHeader = true
		}
		rng := r.URL.Query().Get("range")
		seenRanges = append(seenRanges, rng)
		mu.Unlock()

		parts := strings.Split(rng, "-")
		if len(parts) != 2 {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		st, _ := strconv.Atoi(parts[0])
		en, _ := strconv.Atoi(parts[1])
		if st >= len(payload) {
			w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
			return
		}
		if en >= len(payload) {
			en = len(payload) - 1
		}
		slice := payload[st : en+1]
		w.Header().Set("Content-Type", "audio/webm")
		w.Header().Set("Content-Length", strconv.Itoa(len(slice)))
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(slice)
	}))
	defer srv.Close()

	streamURL := fmt.Sprintf("%s/videoplayback?itag=251&clen=%d&c=ANDROID", srv.URL, len(payload))
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		return StreamCacheItem{
			URL:        streamURL,
			StreamType: "opus",
			Itag:       251,
			UserAgent:  androidStreamUserAgent,
			ExpiresAt:  time.Now().Add(time.Hour),
		}, nil
	}
	resolveAudioStreamReliableFn = resolveAudioStreamFn
	upstreamHTTPClient = srv.Client()
	isGoogleVideoURLFn = func(raw string) bool { return strings.Contains(raw, "/videoplayback") }
	googleVideoChunkSize = 1024

	// 1. Open-ended mid-stream Range: bytes=1000-
	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=gvChunkVid1&proxy=true", nil)
	req.Header.Set("Range", "bytes=1000-")
	rec := httptest.NewRecorder()
	HandleYTStream(rec, req)

	if rec.Code != http.StatusPartialContent {
		t.Fatalf("expected 206 Partial Content, got %d (X-Stream-Error=%q body=%q)", rec.Code, rec.Header().Get("X-Stream-Error"), rec.Body.String())
	}
	if sawRangeHeader {
		t.Errorf("expected no HTTP Range header sent upstream to googlevideo, but upstream saw one")
	}
	wantRanges := []string{"1000-2023", "2024-3047", "3048-3499"}
	if strings.Join(seenRanges, ",") != strings.Join(wantRanges, ",") {
		t.Errorf("expected bounded upstream &range= windows %v, got %v", wantRanges, seenRanges)
	}
	if got := rec.Header().Get("Content-Range"); got != "bytes 1000-3499/3500" {
		t.Errorf("expected Content-Range bytes 1000-3499/3500, got %q", got)
	}
	if got := rec.Header().Get("Content-Length"); got != "2500" {
		t.Errorf("expected Content-Length 2500, got %q", got)
	}
	if got := rec.Header().Get("Cache-Control"); got != "private, max-age=3600" {
		t.Errorf("expected Cache-Control private, max-age=3600, got %q", got)
	}
	if !bytes.Equal(rec.Body.Bytes(), payload[1000:]) {
		t.Fatalf("streamed bytes mismatch: got %d bytes, want %d", rec.Body.Len(), len(payload[1000:]))
	}

	// 2. Open-ended from byte 0: Range: bytes=0-
	mu.Lock()
	seenRanges = nil
	mu.Unlock()
	req0 := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=gvChunkVid1&proxy=true", nil)
	req0.Header.Set("Range", "bytes=0-")
	rec0 := httptest.NewRecorder()
	HandleYTStream(rec0, req0)

	if rec0.Code != http.StatusPartialContent {
		t.Fatalf("expected 206 for bytes=0-, got %d", rec0.Code)
	}
	if got := rec0.Header().Get("Content-Range"); got != "bytes 0-3499/3500" {
		t.Errorf("expected Content-Range bytes 0-3499/3500, got %q", got)
	}
	if !bytes.Equal(rec0.Body.Bytes(), payload) {
		t.Fatalf("full byte-0 chunked payload mismatch: got %d bytes, want %d", rec0.Body.Len(), len(payload))
	}
}

func TestProxyLiveAudioRejects200Byte0OnNonZeroRange(t *testing.T) {
	useTempDataDir(t)

	fullPayload := make([]byte, 4096)
	copy(fullPayload[:4], []byte("\x1a\x45\xdf\xa3"))
	for i := 4; i < len(fullPayload); i++ {
		fullPayload[i] = byte(i % 239)
	}

	t.Run("direct upstream returns 200 OK byte-0 for Range: bytes=1000-", func(t *testing.T) {
		origResolve := resolveAudioStreamFn
		origReliable := resolveAudioStreamReliableFn
		origClient := upstreamHTTPClient
		defer func() {
			resolveAudioStreamFn = origResolve
			resolveAudioStreamReliableFn = origReliable
			upstreamHTTPClient = origClient
			GlobalStreamCache.Delete("byte0Direct")
			clearLiveSession("byte0Direct")
		}()

		var reliableCalls int32
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			// Buggy upstream ignores Range header and returns 200 OK from byte 0.
			w.Header().Set("Content-Type", "audio/webm")
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write(fullPayload)
		}))
		defer srv.Close()

		resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
			return StreamCacheItem{URL: srv.URL + "/audio", Itag: 251, StreamType: "opus", ExpiresAt: time.Now().Add(time.Hour)}, nil
		}
		resolveAudioStreamReliableFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
			atomic.AddInt32(&reliableCalls, 1)
			return StreamCacheItem{URL: srv.URL + "/audio", Itag: 251, StreamType: "opus", ExpiresAt: time.Now().Add(time.Hour)}, nil
		}
		upstreamHTTPClient = srv.Client()

		req := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=byte0Direct&proxy=true", nil)
		req.Header.Set("Range", "bytes=1000-")
		rec := httptest.NewRecorder()
		HandleYTStream(rec, req)

		if rec.Code != http.StatusBadGateway {
			t.Fatalf("expected 502 Bad Gateway when upstream returns 200 OK for Range bytes=1000-, got %d", rec.Code)
		}
		if got := rec.Header().Get("X-Stream-Error"); got != "upstream-range-ignored" {
			t.Errorf("expected X-Stream-Error=upstream-range-ignored, got %q", got)
		}
		if atomic.LoadInt32(&reliableCalls) != 1 {
			t.Errorf("expected 1 re-resolve attempt before returning 502, got %d", reliableCalls)
		}
	})

	t.Run("googlevideo upstream ignores &range= and returns full 200 OK byte-0", func(t *testing.T) {
		origResolve := resolveAudioStreamFn
		origReliable := resolveAudioStreamReliableFn
		origClient := upstreamHTTPClient
		origGV := isGoogleVideoURLFn
		origChunk := googleVideoChunkSize
		defer func() {
			resolveAudioStreamFn = origResolve
			resolveAudioStreamReliableFn = origReliable
			upstreamHTTPClient = origClient
			isGoogleVideoURLFn = origGV
			googleVideoChunkSize = origChunk
			GlobalStreamCache.Delete("byte0GV0001")
			clearLiveSession("byte0GV0001")
		}()

		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			// Buggy upstream ignores &range=1000-2023 and returns full 4096 bytes from byte 0.
			w.Header().Set("Content-Type", "audio/webm")
			w.Header().Set("Content-Length", strconv.Itoa(len(fullPayload)))
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write(fullPayload)
		}))
		defer srv.Close()

		streamURL := fmt.Sprintf("%s/videoplayback?itag=251&clen=%d", srv.URL, len(fullPayload))
		resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
			return StreamCacheItem{URL: streamURL, Itag: 251, StreamType: "opus", ExpiresAt: time.Now().Add(time.Hour)}, nil
		}
		resolveAudioStreamReliableFn = resolveAudioStreamFn
		upstreamHTTPClient = srv.Client()
		isGoogleVideoURLFn = func(raw string) bool { return strings.Contains(raw, "/videoplayback") }
		googleVideoChunkSize = 1024

		req := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=byte0GV0001&proxy=true", nil)
		req.Header.Set("Range", "bytes=1000-")
		rec := httptest.NewRecorder()
		HandleYTStream(rec, req)

		if rec.Code != http.StatusBadGateway {
			t.Fatalf("expected 502 Bad Gateway when googlevideo upstream ignores &range=, got %d", rec.Code)
		}
		if got := rec.Header().Get("X-Stream-Error"); got != "upstream-range-ignored" {
			t.Errorf("expected X-Stream-Error=upstream-range-ignored, got %q", got)
		}
	})
}

func TestYTStreamPreventsMidPlaybackFormatSwap(t *testing.T) {
	useTempDataDir(t)
	// Disable tee caching so we can simulate an external background prefetch writing a different format/size.
	t.Setenv("MUSIC_CACHE_FILL", "0")

	origResolve := resolveAudioStreamFn
	origReliable := resolveAudioStreamReliableFn
	origClient := upstreamHTTPClient
	defer func() {
		resolveAudioStreamFn = origResolve
		resolveAudioStreamReliableFn = origReliable
		upstreamHTTPClient = origClient
		GlobalStreamCache.Delete("swapVid1234")
		clearLiveSession("swapVid1234")
	}()

	// Live stream is WebM/Opus (60000 bytes, filled with 'W' after magic).
	livePayload := make([]byte, 60000)
	copy(livePayload[:4], []byte("\x1a\x45\xdf\xa3"))
	for i := 4; i < len(livePayload); i++ {
		livePayload[i] = 'W'
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "live.webm", time.Unix(1700000000, 0), bytes.NewReader(livePayload))
	}))
	defer srv.Close()

	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		return StreamCacheItem{URL: srv.URL + "/live", Itag: 251, StreamType: "opus", ExpiresAt: time.Now().Add(time.Hour)}, nil
	}
	resolveAudioStreamReliableFn = resolveAudioStreamFn
	upstreamHTTPClient = srv.Client()

	// 1. Playback starts at byte 0 via live stream.
	reqStart := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=swapVid1234&proxy=true", nil)
	reqStart.Header.Set("Range", "bytes=0-1023")
	recStart := httptest.NewRecorder()
	HandleYTStream(recStart, reqStart)
	if recStart.Code != http.StatusPartialContent {
		t.Fatalf("expected 206 on initial live play, got %d", recStart.Code)
	}

	// 2. Background prefetch commits a DIFFERENT format/size MP4 file (70000 bytes, filled with 'M').
	cacheDir := getCacheDir()
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		t.Fatalf("mkdir cacheDir: %v", err)
	}
	cachedMP4 := make([]byte, 70000)
	copy(cachedMP4[4:8], []byte("ftyp"))
	for i := 8; i < len(cachedMP4); i++ {
		cachedMP4[i] = 'M'
	}
	if err := os.WriteFile(filepath.Join(cacheDir, "swapVid1234.mp4"), cachedMP4, 0644); err != nil {
		t.Fatalf("write cached file: %v", err)
	}

	// 3. Mid-playback seek (start > 0) MUST NOT swap to the mismatched cached MP4 file.
	reqSeek := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=swapVid1234&proxy=true", nil)
	reqSeek.Header.Set("Range", "bytes=2000-2099")
	recSeek := httptest.NewRecorder()
	HandleYTStream(recSeek, reqSeek)
	if recSeek.Code != http.StatusPartialContent {
		t.Fatalf("expected 206 on mid-stream seek, got %d", recSeek.Code)
	}
	if !bytes.Equal(recSeek.Body.Bytes(), bytes.Repeat([]byte{'W'}, 100)) {
		t.Fatalf("mid-stream seek swapped to mismatched cached MP4 bytes instead of continuing live WebM stream")
	}

	// 4. Fresh playback from byte 0 (start == 0) CAN safely serve the cached MP4 file.
	reqReplay := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=swapVid1234&proxy=true", nil)
	reqReplay.Header.Set("Range", "bytes=0-99")
	recReplay := httptest.NewRecorder()
	HandleYTStream(recReplay, reqReplay)
	if recReplay.Code != http.StatusPartialContent {
		t.Fatalf("expected 206 on replay from byte 0, got %d", recReplay.Code)
	}
	if got := recReplay.Header().Get("Content-Type"); got != "audio/mp4" {
		t.Errorf("expected cached audio/mp4 on fresh start==0 replay, got %q", got)
	}
	if got := recReplay.Header().Get("Cache-Control"); got != "private, max-age=3600" {
		t.Errorf("expected Cache-Control private, max-age=3600 on cached file, got %q", got)
	}
}
