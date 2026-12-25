package music

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestIsValidMediaID(t *testing.T) {
	valid := []string{
		"H9NJenpBV2I",
		"lib_01",
		"local-track_99",
		"phone_12345",
		strings.Repeat("a", 64),
	}
	for _, id := range valid {
		if !isValidMediaID(id) {
			t.Errorf("expected valid media id %q", id)
		}
	}

	invalid := []string{
		"",
		"../secret",
		"..\\secret",
		"abc/def",
		"abc%2fdef",
		"abc def",
		"abc;rm",
		"abc&x=1",
		"abc.mp4",
		strings.Repeat("a", 65),
	}
	for _, id := range invalid {
		if isValidMediaID(id) {
			t.Errorf("expected invalid media id %q", id)
		}
	}
}

func TestSafeCacheFilePath(t *testing.T) {
	dir := t.TempDir()
	got, err := safeCacheFilePath(dir, "H9NJenpBV2I")
	if err != nil {
		t.Fatalf("expected valid path, got error: %v", err)
	}
	want := filepath.Join(dir, "H9NJenpBV2I.mp4")
	if got != want {
		t.Fatalf("expected %q, got %q", want, got)
	}
	for _, bad := range []string{"../etc/passwd", "a/b", "a..b"} {
		if _, err := safeCacheFilePath(dir, bad); err == nil {
			t.Errorf("expected error for %q", bad)
		}
	}
}

func TestIsAllowedRedirectURL(t *testing.T) {
	allowed := []string{
		"https://googlevideo.com/videoplayback?id=1",
		"https://rr1---sn-abcd.googlevideo.com/videoplayback?id=1",
	}
	for _, u := range allowed {
		if !isAllowedRedirectURL(u) {
			t.Errorf("expected allowed redirect URL %q", u)
		}
	}

	blocked := []string{
		"",
		"http://rr1.googlevideo.com/videoplayback",
		"https://evil.com/videoplayback",
		"https://googlevideo.com.evil.com/videoplayback",
		"https://notgooglevideo.com/videoplayback",
		"javascript:alert(1)",
	}
	for _, u := range blocked {
		if isAllowedRedirectURL(u) {
			t.Errorf("expected blocked redirect URL %q", u)
		}
	}
}

func TestClientIPLoopbackTrust(t *testing.T) {
	// Loopback proxy (Tailscale Funnel) may supply X-Forwarded-For / X-Real-IP.
	reqProxy := httptest.NewRequest(http.MethodGet, "/", nil)
	reqProxy.RemoteAddr = "127.0.0.1:50052"
	reqProxy.Header.Set("X-Forwarded-For", "203.0.113.5, 198.51.100.7")
	if got := clientIP(reqProxy); got != "198.51.100.7" {
		t.Errorf("expected proxy XFF IP 198.51.100.7, got %q", got)
	}

	// Non-loopback caller cannot spoof X-Forwarded-For or X-Real-IP.
	reqDirect := httptest.NewRequest(http.MethodGet, "/", nil)
	reqDirect.RemoteAddr = "192.168.1.50:43210"
	reqDirect.Header.Set("X-Forwarded-For", "198.51.100.99")
	reqDirect.Header.Set("X-Real-IP", "198.51.100.88")
	if got := clientIP(reqDirect); got != "192.168.1.50" {
		t.Errorf("expected direct RemoteAddr 192.168.1.50, got %q", got)
	}
}

func TestIPRateLimiter(t *testing.T) {
	lim := newIPRateLimiter(2, 1.0)
	t0 := time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)

	if !lim.allowAt("1.2.3.4", t0) || !lim.allowAt("1.2.3.4", t0) {
		t.Fatalf("expected burst of 2 to pass")
	}
	if lim.allowAt("1.2.3.4", t0) {
		t.Fatalf("expected 3rd immediate request to be rejected")
	}
	if !lim.allowAt("5.6.7.8", t0) {
		t.Fatalf("expected independent IP bucket to pass")
	}
	if !lim.allowAt("1.2.3.4", t0.Add(time.Second)) {
		t.Fatalf("expected refill after 1s to allow request")
	}
}

func TestSignedStreamURLVerification(t *testing.T) {
	signed := SignStreamURL("/api/v1/music/ytstream/stream?id=H9NJenpBV2I&proxy=true", "H9NJenpBV2I", time.Hour)
	req := httptest.NewRequest(http.MethodGet, signed, nil)
	if !VerifySignedStreamRequest(req) {
		t.Fatalf("expected signed URL to verify: %q", signed)
	}

	// Tampering with track ID must invalidate the signature.
	tampered := strings.Replace(signed, "id=H9NJenpBV2I", "id=otherTrack1", 1)
	if VerifySignedStreamRequest(httptest.NewRequest(http.MethodGet, tampered, nil)) {
		t.Fatalf("tampered track ID must fail signature check")
	}

	// Wrong endpoint prefix must fail signature check.
	wrongPath := strings.Replace(signed, "/api/v1/music/ytstream/stream", "/api/v1/music/resolve", 1)
	if VerifySignedStreamRequest(httptest.NewRequest(http.MethodGet, wrongPath, nil)) {
		t.Fatalf("non-stream path must fail signature check")
	}

	// Expired signature must fail.
	pastExp := strconv.FormatInt(time.Now().Add(-time.Minute).Unix(), 10)
	pastSig := computeStreamSignature("H9NJenpBV2I", time.Now().Add(-time.Minute).Unix())
	if verifyStreamSignature("H9NJenpBV2I", pastExp, pastSig, time.Now()) {
		t.Fatalf("expired signature must fail")
	}

	// Signed YouTube video stream URL must verify for exact ID only.
	ytSigned := SignStreamURL("/api/v1/youtube/stream?id=H9NJenpBV2I", "H9NJenpBV2I", time.Hour)
	if !VerifySignedStreamRequest(httptest.NewRequest(http.MethodGet, ytSigned, nil)) {
		t.Fatalf("expected signed YouTube stream URL to verify: %q", ytSigned)
	}
	ytTampered := strings.Replace(ytSigned, "id=H9NJenpBV2I", "id=otherVideo1", 1)
	if VerifySignedStreamRequest(httptest.NewRequest(http.MethodGet, ytTampered, nil)) {
		t.Fatalf("tampered YouTube stream ID must fail signature check")
	}
}

func TestMusicHandlersRejectInvalidIDAndNoOpenRedirectOrWildcardCORS(t *testing.T) {
	cleanupDB, _ := setupLocalLibraryTestDB(t)
	defer cleanupDB()

	origResolve := resolveAudioStreamFn
	defer func() { resolveAudioStreamFn = origResolve }()
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		return StreamCacheItem{
			URL:        "https://evil.example/payload",
			StreamType: "opus",
			ExpiresAt:  time.Now().Add(time.Hour),
		}, nil
	}

	// Invalid IDs rejected with 400 and no wildcard CORS header.
	for name, fn := range map[string]struct {
		url     string
		handler http.HandlerFunc
	}{
		"resolve":  {"/api/v1/music/resolve?id=../secret", HandleResolveStreamURL},
		"ytstream": {"/api/v1/music/ytstream/stream?id=../secret&proxy=true", HandleYTStream},
		"stream":   {"/api/v1/music/stream/?id=../secret", HandleGetStream},
	} {
		rec := httptest.NewRecorder()
		fn.handler(rec, httptest.NewRequest(http.MethodGet, fn.url, nil))
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s expected 400 for invalid id, got %d", name, rec.Code)
		}
		if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "" {
			t.Errorf("%s leaked wildcard CORS header %q", name, got)
		}
	}

	// HandleResolveStreamURL must omit direct_url.
	rec := httptest.NewRecorder()
	HandleResolveStreamURL(rec, httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?id=H9NJenpBV2I", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("resolve expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var body map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if _, leaked := body["direct_url"]; leaked {
		t.Fatalf("resolve leaked direct_url: %+v", body)
	}
	if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "" {
		t.Fatalf("resolve leaked Access-Control-Allow-Origin: %q", got)
	}

	// ?redirect=true with non-googlevideo.com URL must NOT return 307 redirect.
	origClient := upstreamHTTPClient
	defer func() { upstreamHTTPClient = origClient }()
	upstreamHTTPClient = &http.Client{
		Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			return &http.Response{
				StatusCode: http.StatusBadGateway,
				Header:     make(http.Header),
				Body:       http.NoBody,
			}, nil
		}),
	}
	recRedir := httptest.NewRecorder()
	HandleYTStream(recRedir, httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=H9NJenpBV2I&redirect=true", nil))
	if recRedir.Code == http.StatusTemporaryRedirect || recRedir.Code == http.StatusFound {
		t.Fatalf("unexpected open redirect to %q (status %d)", recRedir.Header().Get("Location"), recRedir.Code)
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
