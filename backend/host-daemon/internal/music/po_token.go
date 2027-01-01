package music

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	defaultPotProviderURL  = "http://127.0.0.1:4416"
	defaultPotTTL          = 4 * time.Hour
	maxPotTTL              = 6 * time.Hour
	potSafetyMargin        = 10 * time.Minute
	maxPotCacheEntries     = 512
	visitorDataTTL         = 30 * time.Minute
	swDataEndpoint         = "https://www.youtube.com/sw.js_data"
	potProviderHTTPTimeout = 8 * time.Second
)

var (
	swVisitorRegex = regexp.MustCompile(`"(Cg[A-Za-z0-9%_\-]{20,})"`)

	// Injectable hooks for tests.
	potHTTPClient     = &http.Client{Timeout: potProviderHTTPTimeout}
	potProviderURLFn  = resolvePotProviderURL
	potVisitorFetchFn = fetchSwVisitorData
)

func resolvePotProviderURL() string {
	if raw := strings.TrimSpace(os.Getenv("POT_PROVIDER_URL")); raw != "" {
		return strings.TrimRight(raw, "/")
	}
	return defaultPotProviderURL
}

// PoTokenPayload is the JSON payload returned by GET /api/v1/music/po-token.
type PoTokenPayload struct {
	PoToken        string `json:"poToken"`
	VisitorData    string `json:"visitorData"`
	ExpiresAt      string `json:"expiresAt"`
	ClientType     string `json:"clientType"`
	BindingType    string `json:"bindingType"`
	ContentBinding string `json:"contentBinding"`
	Source         string `json:"source"`
}

// bgutilGetPotRequest matches jim60105/bgutil-ytdlp-pot-provider-rs v0.8.1 POST /get_pot.
// Deprecated fields (visitor_data, data_sync_id) must never be sent.
type bgutilGetPotRequest struct {
	ContentBinding string `json:"content_binding,omitempty"`
	BypassCache    bool   `json:"bypass_cache"`
}

// bgutilGetPotResponse matches jim60105/bgutil-ytdlp-pot-provider-rs v0.8.1 PotResponse.
type bgutilGetPotResponse struct {
	PoToken        string `json:"poToken"`
	ContentBinding string `json:"contentBinding"`
	ExpiresAt      string `json:"expiresAt"`
}

type potCacheEntry struct {
	payload   PoTokenPayload
	expiresAt time.Time
}

type potInFlightCall struct {
	done    chan struct{}
	payload PoTokenPayload
	err     error
}

type potVisitorCall struct {
	done chan struct{}
	val  string
}

type potTokenCache struct {
	mu                sync.RWMutex
	entries           map[string]potCacheEntry
	order             []string
	inFlight          map[string]*potInFlightCall
	providerDownUntil time.Time

	visitorMu       sync.Mutex
	visitorData     string
	visitorExpires  time.Time
	visitorInFlight *potVisitorCall
}

const potProviderDownBackoff = 15 * time.Second

var globalPotCache = &potTokenCache{
	entries:  make(map[string]potCacheEntry),
	inFlight: make(map[string]*potInFlightCall),
}

func (c *potTokenCache) resetForTest() {
	c.mu.Lock()
	c.entries = make(map[string]potCacheEntry)
	c.order = nil
	c.inFlight = make(map[string]*potInFlightCall)
	c.providerDownUntil = time.Time{}
	c.mu.Unlock()
	c.visitorMu.Lock()
	c.visitorData = ""
	c.visitorExpires = time.Time{}
	c.visitorInFlight = nil
	c.visitorMu.Unlock()
}

func (c *potTokenCache) isProviderBackedOff(now time.Time) bool {
	c.mu.RLock()
	until := c.providerDownUntil
	c.mu.RUnlock()
	return !until.IsZero() && now.Before(until)
}

func (c *potTokenCache) markProviderDown(now time.Time) {
	c.mu.Lock()
	c.providerDownUntil = now.Add(potProviderDownBackoff)
	c.mu.Unlock()
}

func (c *potTokenCache) clearProviderDown() {
	c.mu.Lock()
	c.providerDownUntil = time.Time{}
	c.mu.Unlock()
}

func (c *potTokenCache) get(key string, now time.Time) (PoTokenPayload, bool) {
	c.mu.RLock()
	entry, ok := c.entries[key]
	c.mu.RUnlock()
	if !ok {
		return PoTokenPayload{}, false
	}
	if !entry.expiresAt.After(now.Add(potSafetyMargin)) {
		c.mu.Lock()
		if cur, still := c.entries[key]; still && !cur.expiresAt.After(now.Add(potSafetyMargin)) {
			delete(c.entries, key)
		}
		c.mu.Unlock()
		return PoTokenPayload{}, false
	}
	return entry.payload, true
}

func (c *potTokenCache) set(key string, payload PoTokenPayload, expiresAt time.Time) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if _, exists := c.entries[key]; !exists {
		if len(c.order) >= maxPotCacheEntries {
			oldest := c.order[0]
			c.order = c.order[1:]
			delete(c.entries, oldest)
		}
		c.order = append(c.order, key)
	}
	c.entries[key] = potCacheEntry{
		payload:   payload,
		expiresAt: expiresAt,
	}
}

func (c *potTokenCache) getVisitorData(ctx context.Context) string {
	now := time.Now()
	c.visitorMu.Lock()
	if c.visitorData != "" && now.Before(c.visitorExpires) {
		v := c.visitorData
		c.visitorMu.Unlock()
		return v
	}
	if existing := c.visitorInFlight; existing != nil {
		c.visitorMu.Unlock()
		select {
		case <-existing.done:
			return existing.val
		case <-ctx.Done():
			return ""
		}
	}
	call := &potVisitorCall{done: make(chan struct{})}
	c.visitorInFlight = call
	fetchFn := potVisitorFetchFn
	c.visitorMu.Unlock()

	v, err := fetchFn(ctx)
	c.visitorMu.Lock()
	if err == nil && v != "" {
		c.visitorData = v
		c.visitorExpires = time.Now().Add(visitorDataTTL)
		call.val = v
	}
	if c.visitorInFlight == call {
		c.visitorInFlight = nil
	}
	c.visitorMu.Unlock()
	close(call.done)
	return call.val
}

func fetchSwVisitorData(ctx context.Context) (string, error) {
	reqCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, swDataEndpoint, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", defaultStreamUserAgent)
	resp, err := potHTTPClient.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("sw.js_data HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 512*1024))
	if err != nil {
		return "", err
	}
	m := swVisitorRegex.FindSubmatch(body)
	if len(m) < 2 {
		return "", fmt.Errorf("visitorData not found")
	}
	return string(m[1]), nil
}

func parsePotExpiry(raw string, now time.Time) time.Time {
	fallback := now.Add(defaultPotTTL)
	if strings.TrimSpace(raw) == "" {
		return fallback
	}
	parsed, err := time.Parse(time.RFC3339Nano, strings.TrimSpace(raw))
	if err != nil {
		parsed, err = time.Parse(time.RFC3339, strings.TrimSpace(raw))
		if err != nil {
			return fallback
		}
	}
	parsed = parsed.UTC()
	if parsed.After(now.Add(maxPotTTL)) {
		return now.Add(maxPotTTL).UTC()
	}
	return parsed
}

func requestBgutilPot(ctx context.Context, contentBinding string, bypassCache bool) (PoTokenPayload, time.Time, error) {
	baseURL := potProviderURLFn()
	reqBody, err := json.Marshal(bgutilGetPotRequest{
		ContentBinding: contentBinding,
		BypassCache:    bypassCache,
	})
	if err != nil {
		return PoTokenPayload{}, time.Time{}, err
	}
	reqCtx, cancel := context.WithTimeout(ctx, potProviderHTTPTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, baseURL+"/get_pot", bytes.NewReader(reqBody))
	if err != nil {
		return PoTokenPayload{}, time.Time{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := potHTTPClient.Do(req)
	if err != nil {
		return PoTokenPayload{}, time.Time{}, err
	}
	defer resp.Body.Close()

	respBytes, err := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
	if err != nil {
		return PoTokenPayload{}, time.Time{}, err
	}
	if resp.StatusCode != http.StatusOK {
		return PoTokenPayload{}, time.Time{}, fmt.Errorf("pot provider HTTP %d", resp.StatusCode)
	}

	var parsed bgutilGetPotResponse
	if err := json.Unmarshal(respBytes, &parsed); err != nil {
		return PoTokenPayload{}, time.Time{}, fmt.Errorf("decode pot response: %w", err)
	}
	if strings.TrimSpace(parsed.PoToken) == "" {
		return PoTokenPayload{}, time.Time{}, fmt.Errorf("pot provider returned empty poToken")
	}

	now := time.Now().UTC()
	exp := parsePotExpiry(parsed.ExpiresAt, now)
	binding := strings.TrimSpace(parsed.ContentBinding)
	if binding == "" {
		binding = contentBinding
	}
	payload := PoTokenPayload{
		PoToken:        strings.TrimSpace(parsed.PoToken),
		ExpiresAt:      exp.Format(time.RFC3339),
		ClientType:     "WEB_REMIX",
		ContentBinding: binding,
		Source:         "bgutil-http",
	}
	return payload, exp, nil
}

var (
	poTokenRateLimiter   = newIPRateLimiter(30, 5)
	directURLRateLimiter = newIPRateLimiter(20, 2)
)

// HandleGetPoToken returns a cached or freshly minted YouTube BotGuard GVS PO Token
// from the loopback bgutil-pot provider. JWT-protected via the global auth gate.
func HandleGetPoToken(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	if !poTokenRateLimiter.allow(clientIP(r)) {
		w.Header().Set("Retry-After", "2")
		http.Error(w, `{"error":"Too many requests"}`, http.StatusTooManyRequests)
		return
	}

	videoID := strings.TrimSpace(r.URL.Query().Get("video_id"))
	if videoID == "" {
		videoID = strings.TrimSpace(r.URL.Query().Get("id"))
	}
	if videoID != "" && !isValidMediaID(videoID) {
		http.Error(w, `{"error":"Invalid video_id"}`, http.StatusBadRequest)
		return
	}
	forceRefresh := r.URL.Query().Get("refresh") == "1"

	cacheKey := "session"
	bindingType := "visitor_data"
	if videoID != "" {
		cacheKey = "video:" + videoID
		bindingType = "video_id"
	}

	now := time.Now().UTC()
	if !forceRefresh {
		if cached, ok := globalPotCache.get(cacheKey, now); ok {
			_ = json.NewEncoder(w).Encode(cached)
			return
		}
		if globalPotCache.isProviderBackedOff(now) {
			w.WriteHeader(http.StatusServiceUnavailable)
			_ = json.NewEncoder(w).Encode(map[string]any{"error": "pot_provider_unavailable"})
			return
		}
	}

	// Singleflight deduplication per key (bypassed keys still coalesce concurrent refreshes).
	flightKey := cacheKey
	if forceRefresh {
		flightKey = "refresh:" + cacheKey
	}
	globalPotCache.mu.Lock()
	if existing, ok := globalPotCache.inFlight[flightKey]; ok {
		globalPotCache.mu.Unlock()
		select {
		case <-existing.done:
			if existing.err != nil {
				w.WriteHeader(http.StatusServiceUnavailable)
				_ = json.NewEncoder(w).Encode(map[string]any{"error": "pot_provider_unavailable"})
				return
			}
			_ = json.NewEncoder(w).Encode(existing.payload)
			return
		case <-r.Context().Done():
			http.Error(w, `{"error":"request_cancelled"}`, http.StatusRequestTimeout)
			return
		}
	}
	call := &potInFlightCall{done: make(chan struct{})}
	globalPotCache.inFlight[flightKey] = call
	globalPotCache.mu.Unlock()

	defer func() {
		globalPotCache.mu.Lock()
		delete(globalPotCache.inFlight, flightKey)
		globalPotCache.mu.Unlock()
		close(call.done)
	}()

	visitorData := globalPotCache.getVisitorData(r.Context())
	contentBinding := videoID
	if contentBinding == "" {
		contentBinding = visitorData
	}

	payload, exp, err := requestBgutilPot(r.Context(), contentBinding, forceRefresh)
	if err != nil {
		log.Printf("music: po-token provider unavailable (binding=%s): %v", bindingType, err)
		globalPotCache.markProviderDown(time.Now().UTC())
		call.err = err
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "pot_provider_unavailable"})
		return
	}
	globalPotCache.clearProviderDown()
	payload.VisitorData = visitorData
	payload.BindingType = bindingType

	globalPotCache.set(cacheKey, payload, exp)
	call.payload = payload
	_ = json.NewEncoder(w).Encode(payload)
}

// HandleGetDirectURL returns a JWT-authenticated direct googlevideo.com audio URL
// resolved by the existing backend waterfall (newpipe-bridge / yt-dlp) so clients
// never proxy audio bytes through the server when YouTube requires signature/n solving.
// HandleResolveStreamURL remains unchanged and continues omitting direct_url.
func HandleGetDirectURL(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	if !directURLRateLimiter.allow(clientIP(r)) {
		w.Header().Set("Retry-After", "2")
		http.Error(w, `{"error":"Too many requests"}`, http.StatusTooManyRequests)
		return
	}

	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if id == "" || !isValidMediaID(id) {
		http.Error(w, `{"error":"Invalid video id"}`, http.StatusBadRequest)
		return
	}
	forceRefresh := r.URL.Query().Get("refresh") == "1"

	var (
		item StreamCacheItem
		err  error
	)
	if forceRefresh {
		item, err = resolveAudioStreamReliableFn(r.Context(), id)
	} else {
		item, err = resolveAudioStreamFn(r.Context(), id)
	}
	if err != nil || item.URL == "" {
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "direct_url_unavailable"})
		return
	}
	if !isAllowedRedirectURL(item.URL) {
		w.WriteHeader(http.StatusBadGateway)
		_ = json.NewEncoder(w).Encode(map[string]any{"error": "invalid_upstream_host"})
		return
	}

	exp := item.ExpiresAt.UTC()
	if exp.IsZero() {
		exp = time.Now().UTC().Add(3 * time.Hour)
	}
	ua := item.UserAgent
	if ua == "" {
		ua = defaultStreamUserAgent
	}
	st := strings.ToUpper(strings.TrimSpace(item.StreamType))
	if st == "" {
		st = "OPUS"
	}

	_ = json.NewEncoder(w).Encode(map[string]any{
		"url":         item.URL,
		"stream_type": st,
		"bitrate":     item.Bitrate,
		"itag":        item.Itag,
		"user_agent":  ua,
		"expires_at":  exp.Format(time.RFC3339),
	})
}
