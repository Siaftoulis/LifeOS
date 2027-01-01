package music

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

type LyricLine struct {
	Time float64 `json:"time"` // seconds; -1 = unsynced plain lyrics
	Text string  `json:"text"`
}

var lrcTimeRe = regexp.MustCompile(`\[(\d+):(\d+(?:\.\d+)?)\]`)

type lyricsCacheEntry struct {
	lines     []LyricLine
	expiresAt time.Time
}

type lyricsInFlightCall struct {
	done  chan struct{}
	lines []LyricLine
	err   error
}

const (
	lyricsCacheTTL     = 30 * time.Minute
	lyricsCacheMaxSize = 256
	lyricsHTTPTimeout  = 6 * time.Second
)

var (
	lyricsAPIBaseURL = "https://lrclib.net"
	lyricsHTTPClient = &http.Client{
		Timeout: lyricsHTTPTimeout,
		Transport: &http.Transport{
			MaxIdleConns:        16,
			MaxIdleConnsPerHost: 8,
			IdleConnTimeout:     60 * time.Second,
		},
	}
	lyricsMu       sync.Mutex
	lyricsCache    = make(map[string]lyricsCacheEntry)
	lyricsOrder    []string
	lyricsInFlight = make(map[string]*lyricsInFlightCall)
)

// parseLRC converts the standard [mm:ss.xx]text format into LyricLines,
// taking the first timestamp of multi-timestamp lines ([00:01][00:05]text).
func parseLRC(lrc string) []LyricLine {
	var lines []LyricLine
	for _, raw := range strings.Split(lrc, "\n") {
		raw = strings.TrimSpace(raw)
		m := lrcTimeRe.FindStringSubmatch(raw)
		if m == nil {
			continue
		}
		min, _ := strconv.Atoi(m[1])
		sec, _ := strconv.ParseFloat(m[2], 64)
		text := strings.TrimSpace(lrcTimeRe.ReplaceAllString(raw, ""))
		if text == "" {
			continue
		}
		lines = append(lines, LyricLine{Time: float64(min)*60 + sec, Text: text})
	}
	return lines
}

func resetLyricsCacheForTest() {
	lyricsMu.Lock()
	lyricsCache = make(map[string]lyricsCacheEntry)
	lyricsOrder = nil
	lyricsInFlight = make(map[string]*lyricsInFlightCall)
	lyricsMu.Unlock()
}

func fetchLyricsWithCache(ctx context.Context, title, artist string) ([]LyricLine, error) {
	key := strings.ToLower(strings.TrimSpace(artist)) + "|" + strings.ToLower(strings.TrimSpace(title))
	now := time.Now()

	lyricsMu.Lock()
	if entry, ok := lyricsCache[key]; ok {
		if now.Before(entry.expiresAt) {
			lyricsMu.Unlock()
			return entry.lines, nil
		}
		delete(lyricsCache, key)
	}
	if existing, ok := lyricsInFlight[key]; ok {
		lyricsMu.Unlock()
		select {
		case <-existing.done:
			return existing.lines, existing.err
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	call := &lyricsInFlightCall{done: make(chan struct{})}
	lyricsInFlight[key] = call
	lyricsMu.Unlock()

	defer func() {
		lyricsMu.Lock()
		delete(lyricsInFlight, key)
		lyricsMu.Unlock()
		close(call.done)
	}()

	q := url.Values{}
	q.Set("track_name", title)
	q.Set("synced", "true")
	if artist != "" {
		q.Set("artist_name", artist)
	}

	reqCtx, cancel := context.WithTimeout(ctx, lyricsHTTPTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, strings.TrimRight(lyricsAPIBaseURL, "/")+"/api/search?"+q.Encode(), nil)
	if err != nil {
		call.err = err
		return nil, err
	}
	res, err := lyricsHTTPClient.Do(req)
	if err != nil {
		call.err = err
		return nil, err
	}
	defer res.Body.Close()

	body, err := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if err != nil {
		call.err = err
		return nil, err
	}

	var hits []struct {
		Instrumental bool   `json:"instrumental"`
		SyncedLyrics string `json:"syncedLyrics"`
		PlainLyrics  string `json:"plainLyrics"`
		TrackName    string `json:"trackName"`
		ArtistName   string `json:"artistName"`
	}
	if err := json.Unmarshal(body, &hits); err != nil {
		call.err = err
		return nil, err
	}

	result := []LyricLine{}
	for _, h := range hits {
		if h.Instrumental {
			continue
		}
		if h.SyncedLyrics != "" {
			result = parseLRC(h.SyncedLyrics)
			break
		}
		if h.PlainLyrics != "" {
			lines := make([]LyricLine, 0)
			for _, l := range strings.Split(h.PlainLyrics, "\n") {
				if t := strings.TrimSpace(l); t != "" {
					lines = append(lines, LyricLine{Time: -1, Text: t})
				}
			}
			result = lines
			break
		}
	}

	lyricsMu.Lock()
	if _, exists := lyricsCache[key]; !exists {
		if len(lyricsOrder) >= lyricsCacheMaxSize {
			oldest := lyricsOrder[0]
			lyricsOrder = lyricsOrder[1:]
			delete(lyricsCache, oldest)
		}
		lyricsOrder = append(lyricsOrder, key)
	}
	lyricsCache[key] = lyricsCacheEntry{
		lines:     result,
		expiresAt: time.Now().Add(lyricsCacheTTL),
	}
	lyricsMu.Unlock()

	call.lines = result
	return result, nil
}

// HandleGetLyrics fetches synced lyrics from LRCLIB (free, no key) for the
// given title/artist and returns timed lines.
func HandleGetLyrics(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	title := strings.TrimSpace(r.URL.Query().Get("title"))
	artist := strings.TrimSpace(r.URL.Query().Get("artist"))
	if title == "" {
		http.Error(w, "Missing title", http.StatusBadRequest)
		return
	}

	lines, err := fetchLyricsWithCache(r.Context(), title, artist)
	if err != nil {
		http.Error(w, "Lyrics service unreachable", http.StatusBadGateway)
		return
	}
	if lines == nil {
		lines = []LyricLine{}
	}
	json.NewEncoder(w).Encode(lines)
}