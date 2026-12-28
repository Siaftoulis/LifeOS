package music

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func resetPotTestGlobals(t *testing.T) {
	t.Helper()
	globalPotCache.resetForTest()
	origClient := potHTTPClient
	origURLFn := potProviderURLFn
	origVisitorFn := potVisitorFetchFn
	origResolve := resolveAudioStreamFn
	origReliable := resolveAudioStreamReliableFn
	t.Cleanup(func() {
		potHTTPClient = origClient
		potProviderURLFn = origURLFn
		potVisitorFetchFn = origVisitorFn
		resolveAudioStreamFn = origResolve
		resolveAudioStreamReliableFn = origReliable
		globalPotCache.resetForTest()
	})
}

func TestHandleGetPoToken_CacheHitRefreshAndSchema(t *testing.T) {
	resetPotTestGlobals(t)

	var calls atomic.Int32
	var mu sync.Mutex
	var lastReqBody map[string]any

	mockProvider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/get_pot" {
			t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
			http.Error(w, "not found", http.StatusNotFound)
			return
		}
		raw, _ := io.ReadAll(r.Body)
		var decoded map[string]any
		if err := json.Unmarshal(raw, &decoded); err != nil {
			t.Errorf("invalid request json: %v", err)
		}
		mu.Lock()
		lastReqBody = decoded
		mu.Unlock()

		n := calls.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"poToken":        "MnTestToken" + strings.Repeat("A", 10) + string(rune('0'+n)),
			"contentBinding": decoded["content_binding"],
			"expiresAt":      time.Now().UTC().Add(3 * time.Hour).Format(time.RFC3339),
		})
	}))
	defer mockProvider.Close()

	potProviderURLFn = func() string { return mockProvider.URL }
	potHTTPClient = mockProvider.Client()
	potVisitorFetchFn = func(ctx context.Context) (string, error) {
		return "CgsTestVisitorData1234567890", nil
	}

	// Invalid video_id returns 400 and omits wildcard CORS header.
	badRec := httptest.NewRecorder()
	HandleGetPoToken(badRec, httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=../bad", nil))
	if badRec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for invalid video_id, got %d", badRec.Code)
	}
	if got := badRec.Header().Get("Access-Control-Allow-Origin"); got != "" {
		t.Fatalf("unexpected CORS header: %q", got)
	}

	// First request fetches from provider using content_binding (no deprecated fields).
	rec1 := httptest.NewRecorder()
	HandleGetPoToken(rec1, httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=H9NJenpBV2I", nil))
	if rec1.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec1.Code, rec1.Body.String())
	}
	var p1 PoTokenPayload
	if err := json.Unmarshal(rec1.Body.Bytes(), &p1); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if p1.PoToken == "" || p1.VisitorData != "CgsTestVisitorData1234567890" || p1.BindingType != "video_id" || p1.ClientType != "WEB_REMIX" {
		t.Fatalf("unexpected payload: %+v", p1)
	}
	mu.Lock()
	if _, hasVisitor := lastReqBody["visitor_data"]; hasVisitor {
		t.Fatalf("sent deprecated visitor_data field: %+v", lastReqBody)
	}
	if _, hasSync := lastReqBody["data_sync_id"]; hasSync {
		t.Fatalf("sent deprecated data_sync_id field: %+v", lastReqBody)
	}
	if lastReqBody["content_binding"] != "H9NJenpBV2I" {
		t.Fatalf("unexpected content_binding: %+v", lastReqBody)
	}
	if lastReqBody["bypass_cache"] != false {
		t.Fatalf("expected bypass_cache=false, got %+v", lastReqBody["bypass_cache"])
	}
	mu.Unlock()

	// Second request hits in-memory cache.
	rec2 := httptest.NewRecorder()
	HandleGetPoToken(rec2, httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=H9NJenpBV2I", nil))
	if rec2.Code != http.StatusOK || calls.Load() != 1 {
		t.Fatalf("expected cache hit (calls=1), got code=%d calls=%d", rec2.Code, calls.Load())
	}

	// ?refresh=1 bypasses cache and forwards bypass_cache=true.
	rec3 := httptest.NewRecorder()
	HandleGetPoToken(rec3, httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=H9NJenpBV2I&refresh=1", nil))
	if rec3.Code != http.StatusOK || calls.Load() != 2 {
		t.Fatalf("expected refresh miss (calls=2), got code=%d calls=%d", rec3.Code, calls.Load())
	}
	mu.Lock()
	if lastReqBody["bypass_cache"] != true {
		t.Fatalf("expected bypass_cache=true on refresh, got %+v", lastReqBody["bypass_cache"])
	}
	mu.Unlock()
}

func TestHandleGetPoToken_Singleflight(t *testing.T) {
	resetPotTestGlobals(t)

	var calls atomic.Int32
	mockProvider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		time.Sleep(60 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"poToken":        "MnCoalescedToken",
			"contentBinding": "dQw4w9WgXcQ",
			"expiresAt":      time.Now().UTC().Add(4 * time.Hour).Format(time.RFC3339),
		})
	}))
	defer mockProvider.Close()

	potProviderURLFn = func() string { return mockProvider.URL }
	potHTTPClient = mockProvider.Client()
	potVisitorFetchFn = func(ctx context.Context) (string, error) { return "CgsVisitor123456789012345", nil }

	var wg sync.WaitGroup
	for i := 0; i < 10; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			rec := httptest.NewRecorder()
			HandleGetPoToken(rec, httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=dQw4w9WgXcQ", nil))
			if rec.Code != http.StatusOK {
				t.Errorf("expected 200, got %d", rec.Code)
			}
		}()
	}
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatalf("expected singleflight to make 1 upstream call, got %d", calls.Load())
	}
}

func TestHandleGetPoToken_ProviderDownReturns503(t *testing.T) {
	resetPotTestGlobals(t)

	mockProvider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "boom", http.StatusInternalServerError)
	}))
	mockProvider.Close() // Force connection refused.

	potProviderURLFn = func() string { return mockProvider.URL }
	potHTTPClient = &http.Client{Timeout: 500 * time.Millisecond}
	potVisitorFetchFn = func(ctx context.Context) (string, error) { return "CgsVisitor123456789012345", nil }

	rec := httptest.NewRecorder()
	HandleGetPoToken(rec, httptest.NewRequest(http.MethodGet, "/api/v1/music/po-token?video_id=H9NJenpBV2I", nil))
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("expected 503 when provider is down, got %d: %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "pot_provider_unavailable") {
		t.Fatalf("expected pot_provider_unavailable body, got %s", rec.Body.String())
	}
}

func TestHandleGetDirectURL_ValidatesHostAndRefresh(t *testing.T) {
	resetPotTestGlobals(t)

	var normalCalls, refreshCalls atomic.Int32
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		normalCalls.Add(1)
		if videoID == "evilHost123" {
			return StreamCacheItem{URL: "https://evil.example/audio.webm", StreamType: "opus"}, nil
		}
		return StreamCacheItem{
			URL:        "https://rr1---sn-test.googlevideo.com/videoplayback?itag=251",
			StreamType: "opus",
			Bitrate:    140000,
			Itag:       251,
			UserAgent:  "TestUA/1.0",
			ExpiresAt:  time.Now().Add(2 * time.Hour),
		}, nil
	}
	resolveAudioStreamReliableFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		refreshCalls.Add(1)
		return StreamCacheItem{
			URL:        "https://rr2---sn-test.googlevideo.com/videoplayback?itag=251&fresh=1",
			StreamType: "opus",
			Bitrate:    140000,
			Itag:       251,
			ExpiresAt:  time.Now().Add(2 * time.Hour),
		}, nil
	}

	// Invalid ID -> 400
	rBad := httptest.NewRecorder()
	HandleGetDirectURL(rBad, httptest.NewRequest(http.MethodGet, "/api/v1/music/direct-url?id=../x", nil))
	if rBad.Code != http.StatusBadRequest {
		t.Fatalf("expected 400, got %d", rBad.Code)
	}

	// Non-googlevideo URL -> 502
	rEvil := httptest.NewRecorder()
	HandleGetDirectURL(rEvil, httptest.NewRequest(http.MethodGet, "/api/v1/music/direct-url?id=evilHost123", nil))
	if rEvil.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 for non-googlevideo host, got %d", rEvil.Code)
	}

	// Valid googlevideo URL -> 200
	rOK := httptest.NewRecorder()
	HandleGetDirectURL(rOK, httptest.NewRequest(http.MethodGet, "/api/v1/music/direct-url?id=H9NJenpBV2I", nil))
	if rOK.Code != http.StatusOK || normalCalls.Load() != 2 {
		t.Fatalf("expected 200 and 2 normal calls, got code=%d calls=%d body=%s", rOK.Code, normalCalls.Load(), rOK.Body.String())
	}

	// ?refresh=1 calls reliable resolver.
	rRef := httptest.NewRecorder()
	HandleGetDirectURL(rRef, httptest.NewRequest(http.MethodGet, "/api/v1/music/direct-url?id=H9NJenpBV2I&refresh=1", nil))
	if rRef.Code != http.StatusOK || refreshCalls.Load() != 1 {
		t.Fatalf("expected 200 and 1 refresh call, got code=%d calls=%d", rRef.Code, refreshCalls.Load())
	}
}

func TestPoTokenRoutesRequireAuth(t *testing.T) {
	for _, path := range []string{"/api/v1/music/po-token", "/api/v1/music/direct-url"} {
		req := httptest.NewRequest(http.MethodGet, path+"?id=H9NJenpBV2I", nil)
		if VerifySignedStreamRequest(req) {
			t.Fatalf("%s must not bypass auth via VerifySignedStreamRequest", path)
		}
	}
	mainSrc, err := os.ReadFile("../../main.go")
	if err != nil {
		t.Fatalf("read main.go: %v", err)
	}
	src := string(mainSrc)
	for _, path := range []string{"/api/v1/music/po-token", "/api/v1/music/direct-url"} {
		if strings.Contains(src, `"`+path+`"`) {
			t.Fatalf("%s must NOT appear in main.go public allowlist", path)
		}
	}
}
