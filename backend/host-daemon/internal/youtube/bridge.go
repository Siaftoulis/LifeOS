package youtube

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"
)

// Bridge to the NewPipeExtractor JVM service (backend/newpipe-bridge). The
// daemon spawns it lazily on first YouTube call and proxies everything.
const bridgeBase = "http://127.0.0.1:18785"

const bridgeUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

type cachedStreamEntry struct {
	meta      streamMeta
	expiresAt time.Time
}

var (
	bridgeBaseURL  = bridgeBase
	bridgeMu       sync.Mutex
	bridgeCmd      *exec.Cmd
	bridgeFailedAt time.Time
	bridgeCooldown = 45 * time.Second

	ytStreamCacheMu sync.RWMutex
	ytStreamCache   = make(map[string]cachedStreamEntry)

	ytProxyHTTPClient = &http.Client{
		Timeout: 0, // streaming responses can last for the full video duration
		Transport: &http.Transport{
			ResponseHeaderTimeout: 15 * time.Second,
			MaxIdleConns:          32,
			IdleConnTimeout:       60 * time.Second,
		},
	}

	// Injectable hooks for deterministic unit tests.
	bridgeStreamsFn   = bridgeStreams
	innerTubeVideoFn  = resolveViaInnerTubeVideo
	ytDlpVodStreamFn  = ytDlpResolveStream
	liveHlsFallbackFn = liveHlsFallback
)

const ytStreamCacheTTL = 20 * time.Minute

type searchResult struct {
	ID            string `json:"id"`
	Title         string `json:"title"`
	Uploader      string `json:"uploader"`
	ChannelID     string `json:"channel_id,omitempty"`
	ChannelAvatar string `json:"channel_avatar,omitempty"`
	Duration      int64  `json:"duration"`
	Thumbnail     string `json:"thumbnail"`
	Views         string `json:"views,omitempty"`
	Published     string `json:"published,omitempty"`
	Live          bool   `json:"live"`
	IsShort       bool   `json:"is_short,omitempty"`
	IsMix         bool   `json:"is_mix,omitempty"`
	IsMembersOnly bool   `json:"is_members_only,omitempty"`
	IsPaid        bool   `json:"is_paid,omitempty"`
	IsPremium     bool   `json:"is_premium,omitempty"`
	IsUpcoming    bool   `json:"is_upcoming,omitempty"`
	IsWatched     bool   `json:"is_watched,omitempty"`
}

type streamQuality struct {
	Label     string `json:"label"`
	Height    int    `json:"height"`
	Itag      int    `json:"itag,omitempty"`
	MimeType  string `json:"mime_type,omitempty"`
	URL       string `json:"url"`
	StreamURL string `json:"stream_url,omitempty"`
	IsHls     bool   `json:"is_hls,omitempty"`
	AudioOnly bool   `json:"audio_only,omitempty"`
}

type captionTrack struct {
	LangCode string `json:"lang_code"`
	Name     string `json:"name"`
	BaseURL  string `json:"base_url"`
	Auto     bool   `json:"auto,omitempty"`
}

type streamMeta struct {
	ID        string          `json:"id"`
	Title     string          `json:"title"`
	Uploader  string          `json:"uploader"`
	Thumbnail string          `json:"thumbnail"`
	Duration  int64           `json:"duration"`
	Live      bool            `json:"live"`
	Hls       string          `json:"hls"`
	Mp4       string          `json:"mp4"`
	StreamURL string          `json:"stream_url,omitempty"`
	AudioURL  string          `json:"audio_url,omitempty"`
	Qualities []streamQuality `json:"qualities,omitempty"`
	Captions  []captionTrack  `json:"captions,omitempty"`
}

// ensureBridge starts the JVM bridge if it isn't answering /health yet.
func ensureBridge() error {
	if bridgeHealthy() {
		return nil
	}
	bridgeMu.Lock()
	defer bridgeMu.Unlock()
	if bridgeHealthy() {
		return nil
	}
	if !bridgeFailedAt.IsZero() && time.Since(bridgeFailedAt) < bridgeCooldown {
		return fmt.Errorf("newpipe-bridge: cooling down after previous failure")
	}
	jar := os.Getenv("NEWPIPE_BRIDGE_JAR")
	if jar == "" {
		jar = "newpipe-bridge.jar"
	}
	if _, err := os.Stat(jar); err != nil {
		bridgeFailedAt = time.Now()
		return fmt.Errorf("newpipe-bridge: jar not found at %s (set NEWPIPE_BRIDGE_JAR)", jar)
	}
	log.Printf("Starting newpipe-bridge: java -jar %s", jar)
	cmd := exec.Command("java", "-jar", jar)
	cmd.Stdout = log.Writer()
	cmd.Stderr = log.Writer()
	if err := cmd.Start(); err != nil {
		bridgeFailedAt = time.Now()
		return fmt.Errorf("newpipe-bridge: spawn failed: %v", err)
	}
	bridgeCmd = cmd
	for i := 0; i < 60; i++ {
		time.Sleep(500 * time.Millisecond)
		if bridgeHealthy() {
			bridgeFailedAt = time.Time{}
			return nil
		}
	}
	bridgeFailedAt = time.Now()
	return fmt.Errorf("newpipe-bridge: not healthy after 30s")
}

func bridgeHealthy() bool {
	c := &http.Client{Timeout: 800 * time.Millisecond}
	res, err := c.Get(bridgeBaseURL + "/health")
	if err != nil {
		return false
	}
	defer res.Body.Close()
	_, _ = io.Copy(io.Discard, res.Body)
	return res.StatusCode == http.StatusOK
}

func bridgeSearch(query string) ([]searchResult, error) {
	var buf bytes.Buffer
	if err := json.NewEncoder(&buf).Encode(map[string]string{"query": query}); err != nil {
		return nil, err
	}
	var out struct {
		Results []searchResult `json:"results"`
	}
	if err := bridgeCall("POST", "/search", &buf, &out); err != nil {
		return nil, err
	}
	return out.Results, nil
}

func bridgeStreams(id string) (*streamMeta, error) {
	var out streamMeta
	if err := bridgeCall("GET", "/streams?id="+id, nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func bridgeCall(method, path string, body *bytes.Buffer, out any) error {
	if err := ensureBridge(); err != nil {
		return err
	}
	// CRITICAL: never pass a typed (*bytes.Buffer)(nil) into http.NewRequest,
	// because Go wraps it as a non-nil io.Reader and net/http panics calling
	// v.Len() on the nil *bytes.Buffer!
	var reqBody io.Reader
	if body != nil {
		reqBody = body
	}
	req, err := http.NewRequest(method, bridgeBaseURL+path, reqBody)
	if err != nil {
		return err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	c := &http.Client{Timeout: 8 * time.Second}
	res, err := c.Do(req)
	if err != nil {
		return fmt.Errorf("bridge %s: %v", path, err)
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("bridge %s: %s", path, res.Status)
	}
	return json.NewDecoder(res.Body).Decode(out)
}

func getCachedVideoStream(id string) (*streamMeta, bool) {
	ytStreamCacheMu.RLock()
	e, ok := ytStreamCache[id]
	ytStreamCacheMu.RUnlock()
	if !ok || time.Now().After(e.expiresAt) {
		return nil, false
	}
	cp := e.meta
	return &cp, true
}

func setCachedVideoStream(id string, meta streamMeta) {
	ytStreamCacheMu.Lock()
	defer ytStreamCacheMu.Unlock()
	if len(ytStreamCache) > 200 {
		now := time.Now()
		for k, v := range ytStreamCache {
			if now.After(v.expiresAt) {
				delete(ytStreamCache, k)
			}
		}
	}
	ytStreamCache[id] = cachedStreamEntry{
		meta:      meta,
		expiresAt: time.Now().Add(ytStreamCacheTTL),
	}
}

func evictCachedVideoStream(id string) {
	ytStreamCacheMu.Lock()
	delete(ytStreamCache, id)
	ytStreamCacheMu.Unlock()
}

// resolveVideoStream resolves a YouTube video/live stream using an in-memory cache,
// NewPipe bridge first, then timeout-bounded yt-dlp VOD/HLS fallbacks.
func resolveVideoStream(ctx context.Context, id string, forceRefresh bool) (*streamMeta, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if !forceRefresh {
		if cached, ok := getCachedVideoStream(id); ok {
			return cached, nil
		}
	}

	var errs []string
	meta, err := bridgeStreamsFn(id)
	if err == nil && meta != nil && (meta.Mp4 != "" || meta.Hls != "") {
		if meta.ID == "" {
			meta.ID = id
		}
		setCachedVideoStream(id, *meta)
		return meta, nil
	}
	if err != nil {
		errs = append(errs, "bridge: "+err.Error())
	}

	// Fallback 1: pure-Go InnerTube VISIONOS / IOS / WEB_SAFARI / MWEB resolver (with Google session retry).
	itMeta, itErr := innerTubeVideoFn(ctx, id)
	if itErr == nil && itMeta != nil && (itMeta.Mp4 != "" || itMeta.Hls != "") {
		setCachedVideoStream(id, *itMeta)
		return itMeta, nil
	}
	var playabilityErr *innerTubePlayabilityError
	if itErr != nil {
		errors.As(itErr, &playabilityErr)
		errs = append(errs, "innertube: "+itErr.Error())
	}

	// Fallback 2: yt-dlp progressive MP4 / HLS / live stream resolver (18s timeout).
	ytMeta, yErr := ytDlpVodStreamFn(ctx, id)
	if yErr == nil && ytMeta != nil && (ytMeta.Mp4 != "" || ytMeta.Hls != "") {
		setCachedVideoStream(id, *ytMeta)
		return ytMeta, nil
	}
	if yErr != nil {
		errs = append(errs, "yt-dlp: "+yErr.Error())
	}

	// Skip live HLS fallback when InnerTube already gave a terminal VOD reason
	// (e.g. Members-only, private, unavailable, copyright) so errors return fast.
	if playabilityErr != nil && playabilityErr.isTerminal() {
		return nil, playabilityErr
	}

	// Fallback 3: yt-dlp HLS manifest specifically for live streams (18s timeout).
	hls, herr := liveHlsFallbackFn(ctx, id)
	if herr == nil && hls != "" {
		liveMeta := streamMeta{ID: id, Live: true, Hls: hls}
		setCachedVideoStream(id, liveMeta)
		return &liveMeta, nil
	}
	if herr != nil {
		errs = append(errs, "hls: "+herr.Error())
	}

	if playabilityErr != nil && strings.TrimSpace(playabilityErr.reason) != "" {
		return nil, playabilityErr
	}
	if len(errs) > 0 {
		return nil, fmt.Errorf("%s", strings.Join(errs, " | "))
	}
	return nil, fmt.Errorf("no playable stream found for %s", id)
}

func resolveYtDlpPath() string {
	if custom := strings.TrimSpace(os.Getenv("YTDLP_PATH")); custom != "" {
		return custom
	}
	if p, err := exec.LookPath("yt-dlp"); err == nil {
		return p
	}
	return "yt-dlp"
}

func summarizeStderr(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	lines := strings.Split(trimmed, "\n")
	last := strings.TrimSpace(lines[len(lines)-1])
	if len(last) > 140 {
		last = last[:140]
	}
	return last
}

// writeTempNetscapeCookies writes a Cookie HTTP header into a 0600 Netscape
// cookies.txt temp file suitable for yt-dlp --cookies. Callers must os.Remove
// the returned path.
func writeTempNetscapeCookies(cookieHeader string) (string, error) {
	cookieHeader = strings.TrimSpace(cookieHeader)
	if cookieHeader == "" {
		return "", fmt.Errorf("empty cookie header")
	}
	f, err := os.CreateTemp("", "lifeos-yt-cookies-*.txt")
	if err != nil {
		return "", err
	}
	path := f.Name()
	cleanup := true
	defer func() {
		if cleanup {
			_ = os.Remove(path)
		}
	}()
	if err := f.Chmod(0o600); err != nil {
		_ = f.Close()
		return "", err
	}

	var b strings.Builder
	b.WriteString("# Netscape HTTP Cookie File\n")
	expiry := time.Now().Add(365 * 24 * time.Hour).Unix()
	written := 0
	for _, part := range strings.Split(cookieHeader, ";") {
		part = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(part, "\r", ""), "\n", ""))
		if part == "" {
			continue
		}
		eq := strings.IndexByte(part, '=')
		if eq <= 0 {
			continue
		}
		name := strings.TrimSpace(part[:eq])
		val := strings.TrimSpace(part[eq+1:])
		if name == "" || strings.ContainsAny(name, " \t\r\n") || strings.ContainsAny(val, "\t\r\n") {
			continue
		}
		secure := "TRUE"
		b.WriteString(fmt.Sprintf(".youtube.com\tTRUE\t/\t%s\t%d\t%s\t%s\n", secure, expiry, name, val))
		written++
	}
	if written == 0 {
		_ = f.Close()
		return "", fmt.Errorf("no valid cookie pairs found")
	}
	if _, err := f.WriteString(b.String()); err != nil {
		_ = f.Close()
		return "", err
	}
	if err := f.Close(); err != nil {
		return "", err
	}
	cleanup = false
	return path, nil
}

func activeGoogleCookiePath() (string, func()) {
	prov := getGoogleAuthProvider()
	if prov == nil || prov.GetSession == nil {
		return "", func() {}
	}
	cookie, _, _, _, authValid, ok := prov.GetSession()
	if !ok || !authValid || strings.TrimSpace(cookie) == "" {
		return "", func() {}
	}
	path, err := writeTempNetscapeCookies(cookie)
	if err != nil {
		log.Printf("youtube yt-dlp: failed to prepare temp cookies file: %v", err)
		return "", func() {}
	}
	return path, func() { _ = os.Remove(path) }
}

func runYtDlpResolveStream(ctx context.Context, id, cookiePath string) (*streamMeta, error) {
	runCtx, cancel := context.WithTimeout(ctx, 11*time.Second)
	defer cancel()

	args := []string{
		"--no-playlist",
		"--no-warnings",
	}
	if cookiePath != "" {
		args = append(args, "--cookies", cookiePath)
	}
	// Prefer HLS master manifest or H.264/AAC progressive MP4 so ExoPlayer, Web, and Windows decode reliably.
	args = append(args,
		"-f", "best[protocol^=m3u8]/best[ext=mp4][vcodec^=avc1][acodec!=none]/best[ext=mp4][vcodec!=none][acodec!=none]/best[ext=mp4]/best",
		"--print", "%(is_live)s\t%(title)s\t%(url)s",
		"https://www.youtube.com/watch?v="+id,
	)

	var stdout, stderr bytes.Buffer
	cmd := exec.CommandContext(runCtx, resolveYtDlpPath(), args...)
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		if msg := summarizeStderr(stderr.String()); msg != "" {
			return nil, fmt.Errorf("%v (%s)", err, msg)
		}
		return nil, err
	}
	line := strings.TrimSpace(stdout.String())
	if idx := strings.IndexByte(line, '\n'); idx >= 0 {
		line = strings.TrimSpace(line[:idx])
	}
	parts := strings.SplitN(line, "\t", 3)
	if len(parts) < 3 {
		return nil, fmt.Errorf("unexpected yt-dlp output")
	}
	isLive := strings.EqualFold(strings.TrimSpace(parts[0]), "true")
	title := strings.TrimSpace(parts[1])
	streamURL := strings.TrimSpace(parts[2])
	if !isAllowedVideoRedirectURL(streamURL) {
		return nil, fmt.Errorf("yt-dlp returned untrusted stream host")
	}
	m := &streamMeta{ID: id, Title: title, Live: isLive}
	if isLive || strings.Contains(strings.ToLower(streamURL), ".m3u8") {
		m.Hls = streamURL
	} else {
		m.Mp4 = streamURL
	}
	return m, nil
}

// ytDlpResolveStream resolves a direct progressive MP4 or live HLS URL with bounded timeouts.
// When a valid Google session is connected, it tries authenticated yt-dlp first and falls back once cookieless.
func ytDlpResolveStream(ctx context.Context, id string) (*streamMeta, error) {
	cookiePath, cleanup := activeGoogleCookiePath()
	defer cleanup()

	if cookiePath != "" {
		meta, err := runYtDlpResolveStream(ctx, id, cookiePath)
		if err == nil {
			return meta, nil
		}
		// Fallback once without cookies (e.g., if session cookies trigger web client challenges).
		fbMeta, fbErr := runYtDlpResolveStream(ctx, id, "")
		if fbErr == nil {
			return fbMeta, nil
		}
		return nil, fmt.Errorf("auth: %v; anon: %v", err, fbErr)
	}
	return runYtDlpResolveStream(ctx, id, "")
}

func runYtDlpLiveHls(ctx context.Context, id, cookiePath string) (string, error) {
	runCtx, cancel := context.WithTimeout(ctx, 11*time.Second)
	defer cancel()

	args := []string{
		"-f", "hls/live/best",
		"-g",
		"--no-playlist",
		"--no-warnings",
	}
	if cookiePath != "" {
		args = append(args, "--cookies", cookiePath)
	}
	args = append(args, "https://www.youtube.com/watch?v="+id)

	var stdout, stderr bytes.Buffer
	cmd := exec.CommandContext(runCtx, resolveYtDlpPath(), args...)
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		if msg := summarizeStderr(stderr.String()); msg != "" {
			return "", fmt.Errorf("%v (%s)", err, msg)
		}
		return "", err
	}
	hls := strings.TrimSpace(stdout.String())
	if idx := strings.IndexByte(hls, '\n'); idx >= 0 {
		hls = strings.TrimSpace(hls[:idx])
	}
	if !isAllowedVideoRedirectURL(hls) {
		return "", fmt.Errorf("untrusted hls url")
	}
	return hls, nil
}

// liveHlsFallback resolves the HLS manifest for live streams with bounded timeouts.
func liveHlsFallback(ctx context.Context, id string) (string, error) {
	cookiePath, cleanup := activeGoogleCookiePath()
	defer cleanup()

	if cookiePath != "" {
		hls, err := runYtDlpLiveHls(ctx, id, cookiePath)
		if err == nil {
			return hls, nil
		}
		fbHls, fbErr := runYtDlpLiveHls(ctx, id, "")
		if fbErr == nil {
			return fbHls, nil
		}
		return "", fmt.Errorf("auth: %v; anon: %v", err, fbErr)
	}
	return runYtDlpLiveHls(ctx, id, "")
}