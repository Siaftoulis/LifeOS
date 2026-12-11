package music

import (
	"bytes"
	"container/list"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"
)

// StreamCacheItem holds direct audio stream URL and playback metadata.
type StreamCacheItem struct {
	URL        string    `json:"url"`
	StreamType string    `json:"stream_type"`
	Bitrate    int       `json:"bitrate"`
	Itag       int       `json:"itag"`
	UserAgent  string    `json:"user_agent,omitempty"`
	ExpiresAt  time.Time `json:"expires_at"`
}

func (s StreamCacheItem) IsExpired() bool {
	return time.Now().After(s.ExpiresAt)
}

// StreamCache implements an in-memory thread-safe LRU cache for audio streams.
type StreamCache struct {
	mu       sync.RWMutex
	capacity int
	items    map[string]*list.Element
	evictList *list.List
}

type lruEntry struct {
	key   string
	value StreamCacheItem
}

func NewStreamCache(capacity int) *StreamCache {
	if capacity <= 0 {
		capacity = 500
	}
	return &StreamCache{
		capacity:  capacity,
		items:     make(map[string]*list.Element),
		evictList: list.New(),
	}
}

var GlobalStreamCache = NewStreamCache(500)

func (c *StreamCache) Get(videoID string) (StreamCacheItem, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()

	elem, exists := c.items[videoID]
	if !exists {
		return StreamCacheItem{}, false
	}

	entry := elem.Value.(*lruEntry)
	if entry.value.IsExpired() {
		c.evictList.Remove(elem)
		delete(c.items, videoID)
		return StreamCacheItem{}, false
	}

	c.evictList.MoveToFront(elem)
	return entry.value, true
}

func (c *StreamCache) Set(videoID string, item StreamCacheItem) {
	c.mu.Lock()
	defer c.mu.Unlock()

	if elem, exists := c.items[videoID]; exists {
		c.evictList.MoveToFront(elem)
		entry := elem.Value.(*lruEntry)
		entry.value = item
		return
	}

	if c.evictList.Len() >= c.capacity {
		oldest := c.evictList.Back()
		if oldest != nil {
			c.evictList.Remove(oldest)
			kv := oldest.Value.(*lruEntry)
			delete(c.items, kv.key)
		}
	}

	entry := &lruEntry{key: videoID, value: item}
	elem := c.evictList.PushFront(entry)
	c.items[videoID] = elem
}

// Delete evicts a single entry from the cache (e.g. after upstream 401/403/410/429).
func (c *StreamCache) Delete(videoID string) {
	c.mu.Lock()
	defer c.mu.Unlock()

	if elem, exists := c.items[videoID]; exists {
		c.evictList.Remove(elem)
		delete(c.items, videoID)
	}
}

const bridgePort = "18785"
const bridgeURL = "http://127.0.0.1:" + bridgePort

const (
	bridgeBaseBackoff = 2 * time.Second
	bridgeMaxBackoff  = 30 * time.Second
	maxStreamCacheTTL = 4 * time.Hour
)

var (
	bridgeLaunchMu    sync.Mutex
	bridgeCmd         *exec.Cmd
	bridgeFailCount   int
	bridgeNextAttempt time.Time
	bridgeLastErr     error
	bridgeAliveFn     = defaultIsBridgeAlive
	bridgeNowFn       = time.Now
)

func defaultIsBridgeAlive() bool {
	client := &http.Client{Timeout: 600 * time.Millisecond}
	resp, err := client.Get(bridgeURL + "/health")
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode == http.StatusOK
}

func isBridgeAlive() bool {
	return bridgeAliveFn()
}

func recordBridgeFailureLocked(err error) {
	bridgeFailCount++
	shift := bridgeFailCount - 1
	if shift > 4 {
		shift = 4
	}
	backoff := bridgeBaseBackoff << shift
	if backoff > bridgeMaxBackoff {
		backoff = bridgeMaxBackoff
	}
	bridgeNextAttempt = bridgeNowFn().Add(backoff)
	bridgeLastErr = err
}

func resetBridgeFailureLocked() {
	bridgeFailCount = 0
	bridgeNextAttempt = time.Time{}
	bridgeLastErr = nil
}

// ensureNewPipeBridge verifies that the in-memory JVM bridge is listening on port 18785.
// Failed starts apply exponential backoff and a negative cache so repeated requests do not
// stall for 5s each. Spawned child processes are always reaped in a background goroutine.
func ensureNewPipeBridge() error {
	if isBridgeAlive() {
		bridgeLaunchMu.Lock()
		resetBridgeFailureLocked()
		bridgeLaunchMu.Unlock()
		return nil
	}
	bridgeLaunchMu.Lock()
	defer bridgeLaunchMu.Unlock()
	if isBridgeAlive() {
		resetBridgeFailureLocked()
		return nil
	}

	if !bridgeNextAttempt.IsZero() && bridgeNowFn().Before(bridgeNextAttempt) && bridgeLastErr != nil {
		return fmt.Errorf("newpipe-bridge backoff active: %w", bridgeLastErr)
	}

	jarPath := os.Getenv("NEWPIPE_BRIDGE_JAR")
	if jarPath == "" {
		candidates := []string{
			"backend/newpipe-bridge/build/libs/newpipe-bridge.jar",
			"../newpipe-bridge/build/libs/newpipe-bridge.jar",
			"newpipe-bridge.jar",
		}
		for _, c := range candidates {
			if _, err := os.Stat(c); err == nil {
				jarPath = c
				break
			}
		}
	}

	if jarPath == "" {
		err := fmt.Errorf("newpipe-bridge jar not found; set NEWPIPE_BRIDGE_JAR")
		recordBridgeFailureLocked(err)
		return err
	}

	javaBin := "java"
	for _, candidate := range []string{"/usr/lib/jvm/java-17-openjdk-amd64/bin/java", "/usr/bin/java", "java"} {
		if _, err := os.Stat(candidate); err == nil {
			javaBin = candidate
			break
		}
	}

	log.Printf("music: starting in-memory newpipe-bridge: %s -jar %s --port %s", javaBin, jarPath, bridgePort)
	cmd := exec.Command(javaBin, "-jar", jarPath, "--port", bridgePort)
	if err := cmd.Start(); err != nil {
		spawnErr := fmt.Errorf("spawn newpipe-bridge failed: %w", err)
		recordBridgeFailureLocked(spawnErr)
		return spawnErr
	}
	bridgeCmd = cmd

	// Always reap the child process so a crashed/killed JVM never becomes a zombie.
	doneCh := make(chan struct{})
	go func(c *exec.Cmd) {
		waitErr := c.Wait()
		close(doneCh)
		bridgeLaunchMu.Lock()
		if bridgeCmd == c {
			bridgeCmd = nil
		}
		bridgeLaunchMu.Unlock()
		if waitErr != nil {
			log.Printf("music: newpipe-bridge exited: %v", waitErr)
		} else {
			log.Printf("music: newpipe-bridge exited cleanly")
		}
	}(cmd)

	exitedEarly := false
	for i := 0; i < 35; i++ {
		select {
		case <-doneCh:
			exitedEarly = true
		case <-time.After(150 * time.Millisecond):
		}
		if exitedEarly {
			break
		}
		if isBridgeAlive() {
			resetBridgeFailureLocked()
			log.Printf("music: newpipe-bridge is online on port %s", bridgePort)
			return nil
		}
	}

	// Kill unresponsive bridge so it cannot linger on the port; the reaper goroutine will reap it.
	if !exitedEarly && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
	timeoutErr := fmt.Errorf("newpipe-bridge did not report healthy within 5s")
	recordBridgeFailureLocked(timeoutErr)
	return timeoutErr
}

// computeStreamExpiry returns a safe cache expiration capped at maxStreamCacheTTL (4h)
// and earlier than any signed `expire` query parameter embedded in the YouTube stream URL.
func computeStreamExpiry(rawURL string, now time.Time) time.Time {
	maxExp := now.Add(maxStreamCacheTTL)
	u, err := url.Parse(rawURL)
	if err != nil {
		return maxExp
	}
	if expStr := u.Query().Get("expire"); expStr != "" {
		if expSec, err := strconv.ParseInt(expStr, 10, 64); err == nil && expSec > 0 {
			safeURLTTL := time.Unix(expSec, 0).Add(-15 * time.Minute)
			if safeURLTTL.After(now) && safeURLTTL.Before(maxExp) {
				return safeURLTTL
			}
		}
	}
	return maxExp
}

type bridgeStreamsResponse struct {
	ID           string `json:"id"`
	Title        string `json:"title"`
	AudioURL     string `json:"audio_url"`
	AudioCodec   string `json:"audio_codec"`
	AudioBitrate int    `json:"audio_bitrate"`
	AudioItag    int    `json:"audio_itag"`
	MP4          string `json:"mp4"`
}

const (
	visionOSUserAgent     = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
	visionOSClientVersion = "1.02"
	visionOSClientNameID  = "101"
	visitorDataTTL        = 30 * time.Minute
)

var (
	visitorDataMu        sync.Mutex
	cachedVisitorData    string
	cachedVisitorDataExp time.Time
	innerTubePlayerHTTP  = &http.Client{Timeout: 8 * time.Second}

	resolveInFlightMu sync.Mutex
	resolveInFlight   = make(map[string]*inFlightResolve)

	// Injectable tier resolvers for testing the 3-tier waterfall.
	tier1ResolveFn = resolveViaInnerTubeVisionOS
	tier2ResolveFn = resolveViaNewPipeBridge
	tier3ResolveFn = resolveViaYtDlp
)

type inFlightResolve struct {
	done chan struct{}
	item StreamCacheItem
	err  error
}

func getYouTubeVisitorData(ctx context.Context, forceRefresh bool) (string, error) {
	visitorDataMu.Lock()
	if !forceRefresh && cachedVisitorData != "" && time.Now().Before(cachedVisitorDataExp) {
		vd := cachedVisitorData
		visitorDataMu.Unlock()
		return vd, nil
	}
	visitorDataMu.Unlock()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://www.youtube.com/sw.js_data", nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", visionOSUserAgent)

	resp, err := innerTubePlayerHTTP.Do(req)
	if err != nil {
		return "", fmt.Errorf("fetch sw.js_data: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("sw.js_data returned HTTP %d", resp.StatusCode)
	}

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 512*1024))
	if err != nil {
		return "", fmt.Errorf("read sw.js_data: %w", err)
	}

	idx := bytes.IndexByte(raw, '[')
	if idx < 0 {
		return "", fmt.Errorf("unexpected sw.js_data format")
	}

	var root []any
	if err := json.Unmarshal(raw[idx:], &root); err != nil {
		return "", fmt.Errorf("parse sw.js_data: %w", err)
	}

	vd := extractVisitorDataFromSW(root)
	if vd == "" {
		return "", fmt.Errorf("visitorData not found in sw.js_data")
	}

	visitorDataMu.Lock()
	cachedVisitorData = vd
	cachedVisitorDataExp = time.Now().Add(visitorDataTTL)
	visitorDataMu.Unlock()
	return vd, nil
}

func extractVisitorDataFromSW(root []any) string {
	// Expected path: root[0][2][0][0][13]
	if len(root) == 0 {
		return ""
	}
	a0, ok := root[0].([]any)
	if !ok || len(a0) <= 2 {
		return ""
	}
	a2, ok := a0[2].([]any)
	if !ok || len(a2) == 0 {
		return ""
	}
	b0, ok := a2[0].([]any)
	if !ok || len(b0) == 0 {
		return ""
	}
	c0, ok := b0[0].([]any)
	if !ok || len(c0) <= 13 {
		return ""
	}
	if vd, ok := c0[13].(string); ok {
		return strings.TrimSpace(vd)
	}
	return ""
}

type innerTubePlayerResponse struct {
	PlayabilityStatus struct {
		Status string `json:"status"`
		Reason string `json:"reason"`
	} `json:"playabilityStatus"`
	StreamingData struct {
		Formats         []innerTubeFormat `json:"formats"`
		AdaptiveFormats []innerTubeFormat `json:"adaptiveFormats"`
	} `json:"streamingData"`
}

type innerTubeFormat struct {
	Itag           int    `json:"itag"`
	URL            string `json:"url"`
	MimeType       string `json:"mimeType"`
	Bitrate        int    `json:"bitrate"`
	AverageBitrate int    `json:"averageBitrate"`
}

func codecFromMimeType(mimeType string, itag int) string {
	lower := strings.ToLower(mimeType)
	switch {
	case strings.Contains(lower, "opus") || itag == 251 || itag == 250 || itag == 249:
		return "opus"
	case strings.Contains(lower, "mp4a") || strings.Contains(lower, "audio/mp4") || itag == 140 || itag == 139 || itag == 141:
		return "mp4a"
	case strings.Contains(lower, "webm"):
		return "opus"
	default:
		return "mp4a"
	}
}

func pickBestInnerTubeAudio(adaptive []innerTubeFormat, progressive []innerTubeFormat) (innerTubeFormat, bool) {
	var opus251, aac140, highestAudio innerTubeFormat
	hasOpus251, hasAAC140, hasAudio := false, false, false

	for _, f := range adaptive {
		if f.URL == "" || !strings.HasPrefix(strings.ToLower(f.MimeType), "audio/") {
			continue
		}
		br := f.AverageBitrate
		if br <= 0 {
			br = f.Bitrate
		}
		if f.Itag == 251 {
			opus251 = f
			hasOpus251 = true
		} else if f.Itag == 140 {
			aac140 = f
			hasAAC140 = true
		}
		bestBr := highestAudio.AverageBitrate
		if bestBr <= 0 {
			bestBr = highestAudio.Bitrate
		}
		if !hasAudio || br > bestBr {
			highestAudio = f
			hasAudio = true
		}
	}

	if hasOpus251 {
		return opus251, true
	}
	if hasAAC140 {
		return aac140, true
	}
	if hasAudio {
		return highestAudio, true
	}

	for _, f := range progressive {
		if f.URL != "" {
			return f, true
		}
	}
	return innerTubeFormat{}, false
}

// resolveViaInnerTubeVisionOS resolves a direct signed YouTube audio stream via
// pure HTTP InnerTube VISIONOS + visitorData (sub-second, zero subprocesses).
func resolveViaInnerTubeVisionOS(ctx context.Context, videoID string) (StreamCacheItem, error) {
	for attempt := 0; attempt < 2; attempt++ {
		vd, err := getYouTubeVisitorData(ctx, attempt > 0)
		if err != nil {
			return StreamCacheItem{}, fmt.Errorf("visionos visitorData: %w", err)
		}

		payload := map[string]any{
			"videoId": videoID,
			"context": map[string]any{
				"client": map[string]any{
					"clientName":    "VISIONOS",
					"clientVersion": visionOSClientVersion,
					"deviceMake":    "Apple",
					"deviceModel":   "RealityDevice17,1",
					"userAgent":     visionOSUserAgent,
					"osName":        "visionOS",
					"osVersion":     "26.5.23O471",
					"hl":            "en",
					"visitorData":   vd,
				},
			},
			"contentCheckOk": true,
			"racyCheckOk":    true,
		}

		bodyBytes, err := json.Marshal(payload)
		if err != nil {
			return StreamCacheItem{}, err
		}

		req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://www.youtube.com/youtubei/v1/player?prettyPrint=false", bytes.NewReader(bodyBytes))
		if err != nil {
			return StreamCacheItem{}, err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("User-Agent", visionOSUserAgent)
		req.Header.Set("X-YouTube-Client-Name", visionOSClientNameID)
		req.Header.Set("X-YouTube-Client-Version", visionOSClientVersion)
		req.Header.Set("X-Goog-Visitor-Id", vd)

		resp, err := innerTubePlayerHTTP.Do(req)
		if err != nil {
			return StreamCacheItem{}, fmt.Errorf("visionos player request: %w", err)
		}
		data, readErr := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
		resp.Body.Close()
		if readErr != nil {
			return StreamCacheItem{}, fmt.Errorf("visionos read response: %w", readErr)
		}
		if resp.StatusCode != http.StatusOK {
			return StreamCacheItem{}, fmt.Errorf("visionos player HTTP %d", resp.StatusCode)
		}

		var pResp innerTubePlayerResponse
		if err := json.Unmarshal(data, &pResp); err != nil {
			return StreamCacheItem{}, fmt.Errorf("visionos unmarshal: %w", err)
		}

		if pResp.PlayabilityStatus.Status != "OK" {
			if attempt == 0 && (pResp.PlayabilityStatus.Status == "LOGIN_REQUIRED" || pResp.PlayabilityStatus.Status == "UNPLAYABLE") {
				continue
			}
			return StreamCacheItem{}, fmt.Errorf("visionos status %s: %s", pResp.PlayabilityStatus.Status, pResp.PlayabilityStatus.Reason)
		}

		best, ok := pickBestInnerTubeAudio(pResp.StreamingData.AdaptiveFormats, pResp.StreamingData.Formats)
		if !ok {
			return StreamCacheItem{}, fmt.Errorf("visionos returned no playable audio URL for %s", videoID)
		}

		br := best.AverageBitrate
		if br <= 0 {
			br = best.Bitrate
		}
		if br <= 0 {
			br = 160000
		}
		itag := best.Itag
		if itag <= 0 {
			itag = 251
		}

		return StreamCacheItem{
			URL:        best.URL,
			StreamType: codecFromMimeType(best.MimeType, itag),
			Bitrate:    br,
			Itag:       itag,
			UserAgent:  visionOSUserAgent,
			ExpiresAt:  computeStreamExpiry(best.URL, time.Now()),
		}, nil
	}

	return StreamCacheItem{}, fmt.Errorf("visionos failed after visitorData refresh for %s", videoID)
}

// resolveViaNewPipeBridge queries the local JVM newpipe-bridge on port 18785.
func resolveViaNewPipeBridge(ctx context.Context, videoID string) (StreamCacheItem, error) {
	if err := ensureNewPipeBridge(); err != nil {
		return StreamCacheItem{}, fmt.Errorf("bridge unavailable: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, bridgeURL+"/streams?id="+videoID, nil)
	if err != nil {
		return StreamCacheItem{}, err
	}

	client := &http.Client{Timeout: 8 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return StreamCacheItem{}, fmt.Errorf("bridge query failed: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return StreamCacheItem{}, fmt.Errorf("bridge returned HTTP %d", resp.StatusCode)
	}

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return StreamCacheItem{}, fmt.Errorf("read bridge response: %w", err)
	}

	var bResp bridgeStreamsResponse
	if err := json.Unmarshal(data, &bResp); err != nil {
		return StreamCacheItem{}, fmt.Errorf("unmarshal bridge response: %w", err)
	}

	targetURL := bResp.AudioURL
	if targetURL == "" {
		targetURL = bResp.MP4
	}
	if targetURL == "" {
		return StreamCacheItem{}, fmt.Errorf("no valid audio or progressive stream found for video %s", videoID)
	}

	streamType := bResp.AudioCodec
	if streamType == "" {
		streamType = "opus"
	}
	bitrate := bResp.AudioBitrate
	if bitrate <= 0 {
		bitrate = 160000
	}
	itag := bResp.AudioItag
	if itag <= 0 {
		itag = 251
	}

	return StreamCacheItem{
		URL:        targetURL,
		StreamType: streamType,
		Bitrate:    bitrate,
		Itag:       itag,
		ExpiresAt:  computeStreamExpiry(targetURL, time.Now()),
	}, nil
}

type ytDlpStreamJSON struct {
	URL         string            `json:"url"`
	FormatID    string            `json:"format_id"`
	ACodec      string            `json:"acodec"`
	ABR         float64           `json:"abr"`
	HTTPHeaders map[string]string `json:"http_headers"`
}

// resolveViaYtDlp is the resilient Tier-3 fallback using yt-dlp (with deno/EJS challenge solver)
// whenever both direct InnerTube VISIONOS and newpipe-bridge fail.
func resolveViaYtDlp(ctx context.Context, videoID string) (StreamCacheItem, error) {
	ytCtx, cancel := context.WithTimeout(ctx, 18*time.Second)
	defer cancel()

	out, err := ExecYtDlp(ytCtx, "stream-resolve", videoID, []string{
		"--no-warnings",
		"--no-playlist",
		"-f", "bestaudio/best",
		"-j",
		"https://www.youtube.com/watch?v=" + videoID,
	})
	if err != nil {
		return StreamCacheItem{}, err
	}

	var info ytDlpStreamJSON
	if err := json.Unmarshal(bytes.TrimSpace(out), &info); err != nil {
		return StreamCacheItem{}, fmt.Errorf("parse yt-dlp stream json: %w", err)
	}
	if info.URL == "" {
		return StreamCacheItem{}, fmt.Errorf("yt-dlp returned empty stream URL for %s", videoID)
	}

	itag, _ := strconv.Atoi(strings.TrimSpace(info.FormatID))
	streamType := strings.TrimSpace(info.ACodec)
	if streamType == "" || strings.EqualFold(streamType, "none") {
		streamType = codecFromMimeType("", itag)
	}
	bitrate := int(info.ABR * 1000)
	if bitrate <= 0 {
		bitrate = 160000
	}
	if itag <= 0 {
		if strings.Contains(strings.ToLower(streamType), "opus") {
			itag = 251
		} else {
			itag = 140
		}
	}

	return StreamCacheItem{
		URL:        info.URL,
		StreamType: streamType,
		Bitrate:    bitrate,
		Itag:       itag,
		UserAgent:  info.HTTPHeaders["User-Agent"],
		ExpiresAt:  computeStreamExpiry(info.URL, time.Now()),
	}, nil
}

// ResolveAudioStream resolves a direct signed audio stream URL using the LRU cache,
// singleflight deduplication, and a 3-tier resilient waterfall:
// Tier 1: Direct InnerTube VISIONOS (sub-second, zero subprocesses)
// Tier 2: Local JVM newpipe-bridge
// Tier 3: yt-dlp CLI fallback (handles JS challenges / signature updates)
func ResolveAudioStream(ctx context.Context, videoID string) (StreamCacheItem, error) {
	if cached, ok := GlobalStreamCache.Get(videoID); ok {
		return cached, nil
	}

	// Singleflight deduplication so concurrent client/precache requests share one resolve.
	resolveInFlightMu.Lock()
	if existing, ok := resolveInFlight[videoID]; ok {
		resolveInFlightMu.Unlock()
		select {
		case <-existing.done:
			return existing.item, existing.err
		case <-ctx.Done():
			return StreamCacheItem{}, ctx.Err()
		}
	}
	call := &inFlightResolve{done: make(chan struct{})}
	resolveInFlight[videoID] = call
	resolveInFlightMu.Unlock()

	defer func() {
		resolveInFlightMu.Lock()
		delete(resolveInFlight, videoID)
		resolveInFlightMu.Unlock()
		close(call.done)
	}()

	// Re-check cache after winning singleflight slot.
	if cached, ok := GlobalStreamCache.Get(videoID); ok {
		call.item = cached
		return cached, nil
	}

	// Use a detached background deadline so a single caller cancelling does not poison shared callers.
	resolveCtx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()

	var errs []string

	if item, err := tier1ResolveFn(resolveCtx, videoID); err == nil && item.URL != "" {
		GlobalStreamCache.Set(videoID, item)
		call.item = item
		return item, nil
	} else if err != nil {
		errs = append(errs, "visionos: "+err.Error())
	}

	if item, err := tier2ResolveFn(resolveCtx, videoID); err == nil && item.URL != "" {
		GlobalStreamCache.Set(videoID, item)
		call.item = item
		return item, nil
	} else if err != nil {
		errs = append(errs, "bridge: "+err.Error())
	}

	if item, err := tier3ResolveFn(resolveCtx, videoID); err == nil && item.URL != "" {
		log.Printf("music: resolved %s via yt-dlp fallback (itag=%d, codec=%s)", videoID, item.Itag, item.StreamType)
		GlobalStreamCache.Set(videoID, item)
		call.item = item
		return item, nil
	} else if err != nil {
		errs = append(errs, "yt-dlp: "+err.Error())
	}

	call.err = fmt.Errorf("all stream resolvers failed for %s (%s)", videoID, strings.Join(errs, "; "))
	return StreamCacheItem{}, call.err
}
