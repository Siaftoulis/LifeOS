package youtube

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func RegisterRoutes(mux *http.ServeMux) {
	mux.HandleFunc("/api/v1/youtube/videos", handleVideos)
	mux.HandleFunc("/api/v1/youtube/search", handleSearch)
	mux.HandleFunc("/api/v1/youtube/streams", handleStreams)
	mux.HandleFunc("/api/v1/youtube/stream", handleStream)
	mux.HandleFunc("/api/v1/youtube/download", handleDownload)
	mux.HandleFunc("/api/v1/youtube/account-status", handleAccountStatus)
	mux.HandleFunc("/api/v1/youtube/feed", handleFeed)
	mux.HandleFunc("/api/v1/youtube/subscriptions", handleSubscriptions)
	mux.HandleFunc("/api/v1/youtube/watch", handleWatch)
	mux.HandleFunc("/api/v1/youtube/comments", handleComments)
	mux.HandleFunc("/api/v1/youtube/channel", handleChannel)
	mux.HandleFunc("/api/v1/youtube/sponsorblock", handleSponsorBlock)
	mux.HandleFunc("/api/v1/youtube/ryd", handleRYD)
	mux.HandleFunc("/api/v1/youtube/dearrow", handleDeArrow)
	mux.HandleFunc("/api/v1/youtube/suggest", handleSuggest)
	mux.HandleFunc("/api/v1/youtube/captions", handleCaptions)
	mux.HandleFunc("/api/v1/youtube/action", handleAction)
	mux.HandleFunc("/api/v1/youtube/session/start", handleSessionStart)
	mux.HandleFunc("/api/v1/youtube/session", handleSessionStatus)
	mux.HandleFunc("/api/v1/youtube/session/stop", handleSessionStop)
}

func handleVideos(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if DB == nil {
		_ = json.NewEncoder(w).Encode([]map[string]interface{}{})
		return
	}

	rows, err := DB.Query("SELECT id, title, size FROM videos")
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer rows.Close()

	videos := make([]map[string]interface{}, 0)
	for rows.Next() {
		var id, title, size string
		if err := rows.Scan(&id, &title, &size); err == nil {
			videos = append(videos, map[string]interface{}{
				"id":    id,
				"title": title,
				"size":  size,
			})
		}
	}
	json.NewEncoder(w).Encode(videos)
}

// handleSearch searches YouTube via InnerTube WEB first (richer metadata:
// views, publish date, channel ID/avatar, filter support) with NewPipe bridge fallback.
func handleSearch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var payload struct {
		Query  string `json:"query"`
		Filter string `json:"filter,omitempty"`
	}
	if err := json.NewDecoder(r.Body).Decode(&payload); err != nil || strings.TrimSpace(payload.Query) == "" {
		http.Error(w, "Missing query", http.StatusBadRequest)
		return
	}
	q := strings.TrimSpace(payload.Query)
	filter := strings.ToLower(strings.TrimSpace(payload.Filter))

	var results []searchResult
	var err error
	if filter != "" && filter != "all" {
		results, err = innerTubeWebSearchFiltered(r.Context(), q, filter)
	} else {
		results, err = innerTubeWebSearchFiltered(r.Context(), q, "")
		if err != nil || len(results) == 0 {
			if bRes, bErr := bridgeSearch(q); bErr == nil && len(bRes) > 0 {
				results = bRes
				err = nil
			}
		}
	}
	if err != nil {
		log.Printf("youtube search failed: %v", err)
		http.Error(w, `{"error":"Search failed"}`, http.StatusBadGateway)
		return
	}
	if results == nil {
		results = []searchResult{}
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(results)
}

func writeJSONError(w http.ResponseWriter, status int, msg string) {
	trimmed := strings.TrimSpace(msg)
	if len(trimmed) > 200 {
		trimmed = trimmed[:200] + "..."
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": trimmed})
}

func signYouTubeStreamPath(rawPath, id string) string {
	if prov := getGoogleAuthProvider(); prov != nil && prov.SignStream != nil {
		return prov.SignStream(rawPath, id, 4*time.Hour)
	}
	return rawPath
}

// handleStreams returns resolved stream metadata (mp4 + hls + qualities + captions + signed stream_url).
func handleStreams(w http.ResponseWriter, r *http.Request) {
	defer func() {
		if rec := recover(); rec != nil {
			log.Printf("youtube streams panic recovered: %v", rec)
			writeJSONError(w, http.StatusInternalServerError, "Internal stream resolver error")
		}
	}()
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id")
		return
	}
	force := r.URL.Query().Get("refresh") == "1" || r.URL.Query().Get("refresh") == "true"
	meta, err := resolveVideoStream(r.Context(), id, force)
	if err != nil {
		log.Printf("youtube streams %s: %v", id, err)
		writeJSONError(w, http.StatusBadGateway, "Stream resolution failed: "+err.Error())
		return
	}
	resp := *meta
	if resp.Mp4 != "" {
		resp.StreamURL = signYouTubeStreamPath("/api/v1/youtube/stream?id="+id, id)
	}
	if resp.AudioURL != "" {
		resp.AudioURL = signYouTubeStreamPath("/api/v1/youtube/stream?id="+id+"&audio=1", id)
	}
	if len(resp.Qualities) > 0 {
		signedQuals := make([]streamQuality, len(resp.Qualities))
		copy(signedQuals, resp.Qualities)
		for i := range signedQuals {
			q := &signedQuals[i]
			if q.IsHls {
				continue
			}
			if q.AudioOnly {
				q.StreamURL = signYouTubeStreamPath("/api/v1/youtube/stream?id="+id+"&audio=1", id)
			} else if q.Itag > 0 {
				q.StreamURL = signYouTubeStreamPath(fmt.Sprintf("/api/v1/youtube/stream?id=%s&itag=%d", id, q.Itag), id)
			} else if resp.Mp4 != "" {
				q.StreamURL = resp.StreamURL
			}
		}
		resp.Qualities = signedQuals
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(resp)
}

func selectStreamTargetURL(meta *streamMeta, itagStr string, audioOnly bool) string {
	if meta == nil {
		return ""
	}
	if audioOnly {
		for _, q := range meta.Qualities {
			if q.AudioOnly && q.URL != "" {
				return q.URL
			}
		}
		if meta.AudioURL != "" && isAllowedVideoRedirectURL(meta.AudioURL) {
			return meta.AudioURL
		}
	}
	if itagStr != "" {
		for _, q := range meta.Qualities {
			if fmt.Sprintf("%d", q.Itag) == itagStr && q.URL != "" && !q.IsHls {
				return q.URL
			}
		}
	}
	return meta.Mp4
}

// handleStream reverse-proxies the resolved MP4 / audio / itag stream with HTTP Range (206) support
// so mobile/Tailscale clients never hit GoogleVideo IP-binding 403s.
// Only redirects when ?redirect=true is explicitly passed and host-allowlisted.
func handleStream(w http.ResponseWriter, r *http.Request) {
	defer func() {
		if rec := recover(); rec != nil {
			log.Printf("youtube stream panic recovered: %v", rec)
			writeJSONError(w, http.StatusInternalServerError, "Internal stream proxy error")
		}
	}()
	w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id")
		return
	}
	itagStr := strings.TrimSpace(r.URL.Query().Get("itag"))
	audioOnly := r.URL.Query().Get("audio") == "1" || r.URL.Query().Get("audio") == "true"

	meta, err := resolveVideoStream(r.Context(), id, false)
	if err != nil {
		log.Printf("youtube stream %s: %v", id, err)
		writeJSONError(w, http.StatusBadGateway, "Stream resolution failed: "+err.Error())
		return
	}
	targetURL := selectStreamTargetURL(meta, itagStr, audioOnly)
	if targetURL == "" {
		writeJSONError(w, http.StatusBadGateway, "No mp4 stream (live streams use /streams)")
		return
	}
	if !isAllowedVideoRedirectURL(targetURL) {
		writeJSONError(w, http.StatusBadGateway, "Blocked untrusted stream host")
		return
	}
	if r.URL.Query().Get("redirect") == "true" {
		http.Redirect(w, r, targetURL, http.StatusFound)
		return
	}

	for attempt := 0; attempt < 2; attempt++ {
		upReq, err := http.NewRequestWithContext(r.Context(), r.Method, targetURL, nil)
		if err != nil {
			writeJSONError(w, http.StatusInternalServerError, "Stream request failed")
			return
		}
		upReq.Header.Set("User-Agent", bridgeUA)
		if rng := r.Header.Get("Range"); rng != "" {
			upReq.Header.Set("Range", rng)
		}

		res, err := ytProxyHTTPClient.Do(upReq)
		if err != nil {
			evictCachedVideoStream(id)
			if attempt == 0 && r.Context().Err() == nil {
				if fresh, rErr := resolveVideoStream(r.Context(), id, true); rErr == nil {
					if next := selectStreamTargetURL(fresh, itagStr, audioOnly); next != "" && isAllowedVideoRedirectURL(next) {
						targetURL = next
						continue
					}
				}
			}
			log.Printf("youtube stream %s proxy error: %v", id, err)
			writeJSONError(w, http.StatusBadGateway, "Upstream video stream unavailable")
			return
		}

		if (res.StatusCode == http.StatusForbidden || res.StatusCode == http.StatusGone || res.StatusCode == http.StatusUnauthorized) && attempt == 0 {
			res.Body.Close()
			evictCachedVideoStream(id)
			if fresh, rErr := resolveVideoStream(r.Context(), id, true); rErr == nil {
				if next := selectStreamTargetURL(fresh, itagStr, audioOnly); next != "" && isAllowedVideoRedirectURL(next) {
					targetURL = next
					continue
				}
			}
			writeJSONError(w, http.StatusBadGateway, fmt.Sprintf("Upstream video stream rejected (HTTP %d)", res.StatusCode))
			return
		}

		defer res.Body.Close()
		ct := res.Header.Get("Content-Type")
		if ct == "" {
			if audioOnly {
				ct = "audio/mp4"
			} else {
				ct = "video/mp4"
			}
		}
		w.Header().Set("Content-Type", ct)
		w.Header().Set("Accept-Ranges", "bytes")
		if cl := res.Header.Get("Content-Length"); cl != "" {
			w.Header().Set("Content-Length", cl)
		}
		if cr := res.Header.Get("Content-Range"); cr != "" {
			w.Header().Set("Content-Range", cr)
		}
		w.WriteHeader(res.StatusCode)
		if r.Method != http.MethodHead {
			_, _ = io.Copy(w, res.Body)
		}
		return
	}
}

func handleDownload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var payload struct {
		ID        string `json:"id"`
		AudioOnly bool   `json:"audio_only,omitempty"`
	}
	if err := json.NewDecoder(r.Body).Decode(&payload); err != nil || !isValidYouTubeID(payload.ID) {
		http.Error(w, `{"error":"Invalid video id"}`, http.StatusBadRequest)
		return
	}
	videoID := strings.TrimSpace(payload.ID)
	log.Printf("Starting YouTube download for video id: %s (audio_only=%v)", videoID, payload.AudioOnly)

	go func(id string, audioOnly bool) {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		meta, err := resolveVideoStream(ctx, id, false)
		cancel()
		target := selectStreamTargetURL(meta, "", audioOnly)
		if err != nil || target == "" || !isAllowedVideoRedirectURL(target) {
			log.Printf("youtube download %s: stream resolution failed: %v", id, err)
			return
		}
		_ = os.MkdirAll("./data/media", 0755)
		ext := ".mp4"
		if audioOnly {
			ext = ".m4a"
		}
		fname := filepath.Base(sanitize(meta.Title) + ext)
		path := filepath.Join("./data/media", fname)
		req, err := http.NewRequest(http.MethodGet, target, nil)
		if err != nil {
			log.Printf("youtube download %s: %v", id, err)
			return
		}
		req.Header.Set("User-Agent", bridgeUA)
		res, err := ytProxyHTTPClient.Do(req)
		if err != nil {
			log.Printf("youtube download %s: %v", id, err)
			return
		}
		defer res.Body.Close()
		if res.StatusCode != http.StatusOK {
			log.Printf("youtube download %s: http %s", id, res.Status)
			return
		}
		out, err := os.Create(path)
		if err != nil {
			log.Printf("youtube download %s: %v", id, err)
			return
		}
		written, err := io.Copy(out, res.Body)
		out.Close()
		if err != nil {
			log.Printf("youtube download %s: %v", id, err)
			return
		}

		if DB != nil {
			_, dbErr := DB.Exec(
				"INSERT INTO videos (id, title, size) VALUES (?, ?, ?) "+
					"ON CONFLICT(id) DO UPDATE SET title=excluded.title, size=excluded.size",
				id, meta.Title, humanSize(written))
			if dbErr != nil {
				log.Printf("youtube download %s: db update: %v", id, dbErr)
			} else {
				log.Printf("youtube download finished: %s (%s)", path, humanSize(written))
			}
		}
	}(videoID, payload.AudioOnly)

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	json.NewEncoder(w).Encode(map[string]string{"status": "download_started"})
}

func sanitize(name string) string {
	repl := strings.NewReplacer(`\`, "_", "/", "_", ":", "_", "*", "_", "?", "_", `"`, "_", "<", "_", ">", "_", "|", "_")
	s := strings.TrimSpace(repl.Replace(name))
	if s == "" {
		return "video"
	}
	return s
}

func humanSize(bytes int64) string {
	if bytes >= 1<<30 {
		return fmt.Sprintf("%.1f GB", float64(bytes)/(1<<30))
	}
	return fmt.Sprintf("%.1f MB", float64(bytes)/(1<<20))
}