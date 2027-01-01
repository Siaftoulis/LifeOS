package music

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"lifeos/host-daemon/internal/auth/middleware"
)

var validMediaIDRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)

// isValidMediaID ensures track/video IDs contain only safe identifier characters,
// blocking path traversal, query injection, control characters, and shell metacharacters.
func isValidMediaID(id string) bool {
	return validMediaIDRe.MatchString(id)
}

// safeCacheFilePath resolves "<cacheDir>/<id>.mp4" and guarantees it stays strictly
// inside cacheDir.
func safeCacheFilePath(cacheDir, id string) (string, error) {
	if !isValidMediaID(id) {
		return "", fmt.Errorf("invalid media id")
	}
	absDir, err := filepath.Abs(cacheDir)
	if err != nil {
		return "", err
	}
	absTarget, err := filepath.Abs(filepath.Join(absDir, id+".mp4"))
	if err != nil {
		return "", err
	}
	rel, err := filepath.Rel(absDir, absTarget)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", fmt.Errorf("cache path escapes cache directory")
	}
	return absTarget, nil
}

// isAllowedRedirectURL restricts optional ?redirect=true targets to HTTPS
// GoogleVideo hosts so the daemon cannot be abused as an open redirect.
func isAllowedRedirectURL(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" {
		return false
	}
	host := strings.ToLower(u.Hostname())
	return host == "googlevideo.com" || strings.HasSuffix(host, ".googlevideo.com")
}

// clientIP extracts the caller IP, honoring proxy headers only when RemoteAddr
// is a loopback reverse proxy (e.g. Tailscale Funnel on 127.0.0.1:50052).
func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(strings.TrimSpace(r.RemoteAddr))
	if err != nil {
		host = strings.TrimSpace(r.RemoteAddr)
	}
	parsed := net.ParseIP(host)
	if parsed != nil && parsed.IsLoopback() {
		if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
			parts := strings.Split(xff, ",")
			if candidate := strings.TrimSpace(parts[len(parts)-1]); net.ParseIP(candidate) != nil {
				return candidate
			}
			if candidate := strings.TrimSpace(parts[0]); net.ParseIP(candidate) != nil {
				return candidate
			}
		}
		if xri := strings.TrimSpace(r.Header.Get("X-Real-IP")); net.ParseIP(xri) != nil {
			return xri
		}
	}
	if host == "" {
		return "unknown"
	}
	return host
}

type rateBucket struct {
	tokens   float64
	lastSeen time.Time
}

type ipRateLimiter struct {
	mu      sync.Mutex
	burst   float64
	refill  float64 // tokens per second
	buckets map[string]*rateBucket
}

func newIPRateLimiter(burst, refillPerSec float64) *ipRateLimiter {
	return &ipRateLimiter{
		burst:   burst,
		refill:  refillPerSec,
		buckets: make(map[string]*rateBucket),
	}
}

func (l *ipRateLimiter) allow(ip string) bool {
	return l.allowAt(ip, time.Now())
}

func (l *ipRateLimiter) allowAt(ip string, now time.Time) bool {
	l.mu.Lock()
	defer l.mu.Unlock()

	if len(l.buckets) > 1024 {
		cutoff := now.Add(-10 * time.Minute)
		for k, b := range l.buckets {
			if b.lastSeen.Before(cutoff) {
				delete(l.buckets, k)
			}
		}
	}

	b, ok := l.buckets[ip]
	if !ok {
		l.buckets[ip] = &rateBucket{tokens: l.burst - 1, lastSeen: now}
		return true
	}

	elapsed := now.Sub(b.lastSeen).Seconds()
	if elapsed > 0 {
		b.tokens += elapsed * l.refill
		if b.tokens > l.burst {
			b.tokens = l.burst
		}
	}
	b.lastSeen = now
	if b.tokens < 1 {
		return false
	}
	b.tokens--
	return true
}

var (
	fastMetaRateLimiter = newIPRateLimiter(120, 20.0)
	resolveRateLimiter  = newIPRateLimiter(40, 5.0)
	streamRateLimiter   = newIPRateLimiter(90, 12.0)
)

const maxSignedStreamTTL = 6 * time.Hour

func computeStreamSignature(id string, exp int64) string {
	mac := hmac.New(sha256.New, middleware.JwtSecret)
	_, _ = mac.Write([]byte("lifeos-music-stream:" + id + ":" + strconv.FormatInt(exp, 10)))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// SignStreamURL attaches a short-lived HMAC signature scoped to a single track ID.
func SignStreamURL(rawURL, id string, ttl time.Duration) string {
	if !isValidMediaID(id) || rawURL == "" {
		return rawURL
	}
	if ttl <= 0 || ttl > maxSignedStreamTTL {
		ttl = 4 * time.Hour
	}
	exp := time.Now().Add(ttl).Unix()
	sig := computeStreamSignature(id, exp)
	sep := "?"
	if strings.Contains(rawURL, "?") {
		sep = "&"
	}
	return fmt.Sprintf("%s%sexp=%d&sig=%s", rawURL, sep, exp, sig)
}

func verifyStreamSignature(id, expStr, sig string, now time.Time) bool {
	if !isValidMediaID(id) || expStr == "" || sig == "" {
		return false
	}
	exp, err := strconv.ParseInt(expStr, 10, 64)
	if err != nil {
		return false
	}
	if now.Unix() > exp || exp-now.Unix() > int64(maxSignedStreamTTL.Seconds())+60 {
		return false
	}
	expected := computeStreamSignature(id, exp)
	return hmac.Equal([]byte(sig), []byte(expected))
}

// extractStreamTrackID extracts the target track ID from /api/v1/music/stream/ or /api/v1/music/ytstream/.
func extractStreamTrackID(r *http.Request) string {
	if id := strings.TrimSpace(r.URL.Query().Get("id")); id != "" {
		return id
	}
	if strings.HasPrefix(r.URL.Path, "/api/v1/music/stream/") {
		pathID := strings.Trim(strings.TrimPrefix(r.URL.Path, "/api/v1/music/stream/"), "/")
		for _, ext := range []string{".mp3", ".m4a", ".webm", ".opus", ".ogg", ".flac", ".wav", ".mp4"} {
			if strings.HasSuffix(strings.ToLower(pathID), ext) {
				pathID = pathID[:len(pathID)-len(ext)]
				break
			}
		}
		return strings.TrimSpace(pathID)
	}
	return ""
}

// VerifySignedStreamRequest reports whether r carries a valid short-lived HMAC
// stream signature matching the requested track/video ID on stream routes.
func VerifySignedStreamRequest(r *http.Request) bool {
	if !strings.HasPrefix(r.URL.Path, "/api/v1/music/stream/") &&
		!strings.HasPrefix(r.URL.Path, "/api/v1/music/ytstream/") &&
		r.URL.Path != "/api/v1/youtube/stream" {
		return false
	}
	id := extractStreamTrackID(r)
	exp := strings.TrimSpace(r.URL.Query().Get("exp"))
	sig := strings.TrimSpace(r.URL.Query().Get("sig"))
	return verifyStreamSignature(id, exp, sig, time.Now())
}
