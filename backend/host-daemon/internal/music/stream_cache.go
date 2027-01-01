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
	bridgeHealthHTTP  = &http.Client{
		Timeout: 600 * time.Millisecond,
		Transport: &http.Transport{
			MaxIdleConns:        8,
			MaxIdleConnsPerHost: 4,
			IdleConnTimeout:     30 * time.Second,
		},
	}
	bridgeQueryHTTP = &http.Client{
		Timeout: 8 * time.Second,
		Transport: &http.Transport{
			MaxIdleConns:        16,
			MaxIdleConnsPerHost: 8,
			IdleConnTimeout:     60 * time.Second,
		},
	}
)

func defaultIsBridgeAlive() bool {
	resp, err := bridgeHealthHTTP.Get(bridgeURL + "/health")
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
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
// Failed starts apply exponential backoff and a negative cache checked BEFORE any health
// probe so repeated rapid skips never stall waiting on a dead loopback port.
func ensureNewPipeBridge() error {
	bridgeLaunchMu.Lock()
	if !bridgeNextAttempt.IsZero() && bridgeNowFn().Before(bridgeNextAttempt) && bridgeLastErr != nil {
		err := fmt.Errorf("newpipe-bridge backoff active: %w", bridgeLastErr)
		bridgeLaunchMu.Unlock()
		return err
	}
	bridgeLaunchMu.Unlock()

	if isBridgeAlive() {
		bridgeLaunchMu.Lock()
		resetBridgeFailureLocked()
		bridgeLaunchMu.Unlock()
		return nil
	}

	bridgeLaunchMu.Lock()
	defer bridgeLaunchMu.Unlock()
	if !bridgeNextAttempt.IsZero() && bridgeNowFn().Before(bridgeNextAttempt) && bridgeLastErr != nil {
		return fmt.Errorf("newpipe-bridge backoff active: %w", bridgeLastErr)
	}
	if isBridgeAlive() {
		resetBridgeFailureLocked()
		return nil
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
	UserAgent    string `json:"user_agent,omitempty"`
}

const (
	defaultStreamUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/151.0.0.0 Safari/537.36"
	androidStreamUserAgent = "com.google.android.youtube/19.29.37 (Linux; U; Android 14) gzip"
	iosStreamUserAgent     = "com.google.ios.youtube/19.29.1 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)"
)

// inferBridgeUserAgent preserves an explicit User-Agent returned by newpipe-bridge
// or derives one matching the YouTube client parameter (`c`/`cver`) embedded in
// the signed googlevideo URL so mid-stream range/seek requests do not trigger 403.
func inferBridgeUserAgent(rawURL, bridgeUA string) string {
	if ua := strings.TrimSpace(bridgeUA); ua != "" {
		return ua
	}
	if u, err := url.Parse(rawURL); err == nil {
		q := u.Query()
		client := strings.ToUpper(strings.TrimSpace(q.Get("c")))
		cver := strings.TrimSpace(q.Get("cver"))
		switch {
		case strings.HasPrefix(client, "ANDROID"):
			if cver != "" {
				return fmt.Sprintf("com.google.android.youtube/%s (Linux; U; Android 14) gzip", cver)
			}
			return androidStreamUserAgent
		case strings.HasPrefix(client, "IOS"):
			if cver != "" {
				return fmt.Sprintf("com.google.ios.youtube/%s (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)", cver)
			}
			return iosStreamUserAgent
		case client == "WEB", client == "MWEB", client == "WEB_REMIX", client == "WEB_EMBEDDED_PLAYER",
			client == "TVHTML5", client == "TVHTML5_SIMPLY_EMBEDDED_PLAYER":
			return defaultStreamUserAgent
		}
	}
	return androidStreamUserAgent
}

var (
	resolveInFlightMu sync.Mutex
	resolveInFlight   = make(map[string]*inFlightResolve)

	// Injectable tier resolvers for testing the 2-tier waterfall (newpipe-bridge -> yt-dlp).
	tier1ResolveFn = resolveViaNewPipeBridge
	tier2ResolveFn = resolveViaYtDlp
)

type inFlightResolve struct {
	done          chan struct{}
	item          StreamCacheItem
	err           error
	waiters       int
	resolveCancel context.CancelFunc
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

// resolveViaNewPipeBridge queries the local JVM newpipe-bridge on port 18785.
func resolveViaNewPipeBridge(ctx context.Context, videoID string) (StreamCacheItem, error) {
	if err := ensureNewPipeBridge(); err != nil {
		return StreamCacheItem{}, fmt.Errorf("bridge unavailable: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, bridgeURL+"/streams?id="+url.QueryEscape(videoID), nil)
	if err != nil {
		return StreamCacheItem{}, err
	}

	resp, err := bridgeQueryHTTP.Do(req)
	if err != nil {
		return StreamCacheItem{}, fmt.Errorf("bridge query failed: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return StreamCacheItem{}, fmt.Errorf("bridge returned HTTP %d", resp.StatusCode)
	}

	data, err := io.ReadAll(io.LimitReader(resp.Body, 2*1024*1024))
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
		UserAgent:  inferBridgeUserAgent(targetURL, bResp.UserAgent),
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

// resolveViaYtDlp resolves a fully playable signed audio URL via yt-dlp (with deno/EJS
// signature & challenge solving), guaranteeing full HTTP 200/206 playback across the entire track.
func resolveViaYtDlp(ctx context.Context, videoID string) (StreamCacheItem, error) {
	ytCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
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

	ua := info.HTTPHeaders["User-Agent"]
	if ua == "" {
		ua = defaultStreamUserAgent
	}

	return StreamCacheItem{
		URL:        info.URL,
		StreamType: streamType,
		Bitrate:    bitrate,
		Itag:       itag,
		UserAgent:  ua,
		ExpiresAt:  computeStreamExpiry(info.URL, time.Now()),
	}, nil
}

// ResolveAudioStream resolves a direct signed audio stream URL using the LRU cache,
// singleflight deduplication, and a 2-tier waterfall:
// Tier 1: Local JVM newpipe-bridge (sub-second when available)
// Tier 2: yt-dlp (solves JS/PO-token challenges and guarantees full-track HTTP 200/206)
func ResolveAudioStream(ctx context.Context, videoID string) (StreamCacheItem, error) {
	return resolveAudioStreamInternal(ctx, videoID, false)
}

// ResolveAudioStreamReliable bypasses the fast bridge tier and resolves directly via yt-dlp.
// Called automatically by proxyLiveAudio when an upstream URL returns HTTP 401/403/410/429.
func ResolveAudioStreamReliable(ctx context.Context, videoID string) (StreamCacheItem, error) {
	GlobalStreamCache.Delete(videoID)
	return resolveAudioStreamInternal(ctx, videoID, true)
}

func resolveAudioStreamInternal(ctx context.Context, videoID string, forceReliable bool) (StreamCacheItem, error) {
	if err := ctx.Err(); err != nil {
		return StreamCacheItem{}, err
	}
	if !forceReliable {
		if cached, ok := GlobalStreamCache.Get(videoID); ok {
			return cached, nil
		}
	}

	flightKey := videoID
	if forceReliable {
		flightKey = "reliable:" + videoID
	}

	// Waiter-counted singleflight deduplication:
	// - Concurrent callers share one resolve.
	// - If one caller cancels while others still wait, the resolve continues.
	// - If ALL callers cancel (e.g. rapid track skipping), resolveCancel() fires
	//   immediately to kill any orphaned yt-dlp subprocess and free ytDlpSlots.
	resolveInFlightMu.Lock()
	call, exists := resolveInFlight[flightKey]
	if !exists {
		resolveCtx, resolveCancel := context.WithTimeout(context.Background(), 25*time.Second)
		call = &inFlightResolve{
			done:          make(chan struct{}),
			waiters:       1,
			resolveCancel: resolveCancel,
		}
		resolveInFlight[flightKey] = call
		t1 := tier1ResolveFn
		t2 := tier2ResolveFn
		go func() {
			defer func() {
				resolveCancel()
				resolveInFlightMu.Lock()
				if resolveInFlight[flightKey] == call {
					delete(resolveInFlight, flightKey)
				}
				resolveInFlightMu.Unlock()
				close(call.done)
			}()

			if !forceReliable {
				if cached, ok := GlobalStreamCache.Get(videoID); ok {
					call.item = cached
					return
				}
			}

			var errs []string
			if !forceReliable {
				if item, err := t1(resolveCtx, videoID); err == nil && item.URL != "" {
					GlobalStreamCache.Set(videoID, item)
					call.item = item
					return
				} else if err != nil {
					errs = append(errs, "bridge: "+err.Error())
				}
			}

			if resolveCtx.Err() != nil {
				call.err = resolveCtx.Err()
				return
			}

			if item, err := t2(resolveCtx, videoID); err == nil && item.URL != "" {
				log.Printf("music: resolved %s via yt-dlp (itag=%d, codec=%s)", videoID, item.Itag, item.StreamType)
				GlobalStreamCache.Set(videoID, item)
				call.item = item
				return
			} else if err != nil {
				errs = append(errs, "yt-dlp: "+err.Error())
			}

			call.err = fmt.Errorf("all stream resolvers failed for %s (%s)", videoID, strings.Join(errs, "; "))
		}()
	} else {
		call.waiters++
	}
	resolveInFlightMu.Unlock()

	select {
	case <-call.done:
		return call.item, call.err
	case <-ctx.Done():
		resolveInFlightMu.Lock()
		call.waiters--
		shouldCancel := call.waiters <= 0
		cancelFn := call.resolveCancel
		resolveInFlightMu.Unlock()
		if shouldCancel && cancelFn != nil {
			cancelFn()
		}
		return StreamCacheItem{}, ctx.Err()
	}
}
