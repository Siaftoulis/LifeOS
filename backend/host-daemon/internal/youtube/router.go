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
	mux.HandleFunc("/api/v1/youtube/session/start", handleSessionStart)
	mux.HandleFunc("/api/v1/youtube/session", handleSessionStatus)
	mux.HandleFunc("/api/v1/youtube/session/stop", handleSessionStop)
}

func handleVideos(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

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

// handleSearch proxies NewPipe search to the bridge, falling back to authenticated
// InnerTube WEB search when the JVM bridge is unavailable.
func handleSearch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	var payload struct {
		Query string `json:"query"`
	}
	if err := json.NewDecoder(r.Body).Decode(&payload); err != nil || strings.TrimSpace(payload.Query) == "" {
		http.Error(w, "Missing query", http.StatusBadRequest)
		return
	}
	q := strings.TrimSpace(payload.Query)
	results, err := bridgeSearch(q)
	if err != nil {
		log.Printf("youtube search bridge note: %v; falling back to InnerTube WEB", err)
		results, err = innerTubeWebSearch(r.Context(), q)
		if err != nil {
			log.Printf("youtube search InnerTube fallback failed: %v", err)
			http.Error(w, `{"error":"Search failed"}`, http.StatusBadGateway)
			return
		}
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

// handleStreams returns resolved stream metadata (mp4 + hls + signed stream_url).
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
	meta, err := resolveVideoStream(r.Context(), id, false)
	if err != nil {
		log.Printf("youtube streams %s: %v", id, err)
		writeJSONError(w, http.StatusBadGateway, "Stream resolution failed: "+err.Error())
		return
	}
	resp := *meta
	if resp.Mp4 != "" {
		rawStream := "/api/v1/youtube/stream?id=" + id
		if prov := getGoogleAuthProvider(); prov != nil && prov.SignStream != nil {
			resp.StreamURL = prov.SignStream(rawStream, id, 4*time.Hour)
		} else {
			resp.StreamURL = rawStream
		}
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(resp)
}

// handleStream reverse-proxies the resolved MP4 stream with HTTP Range (206) support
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
	meta, err := resolveVideoStream(r.Context(), id, false)
	if err != nil {
		log.Printf("youtube stream %s: %v", id, err)
		writeJSONError(w, http.StatusBadGateway, "Stream resolution failed: "+err.Error())
		return
	}
	if meta.Mp4 == "" {
		writeJSONError(w, http.StatusBadGateway, "No mp4 stream (live streams use /streams)")
		return
	}
	if !isAllowedVideoRedirectURL(meta.Mp4) {
		writeJSONError(w, http.StatusBadGateway, "Blocked untrusted stream host")
		return
	}
	if r.URL.Query().Get("redirect") == "true" {
		http.Redirect(w, r, meta.Mp4, http.StatusFound)
		return
	}

	targetURL := meta.Mp4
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
				if fresh, rErr := resolveVideoStream(r.Context(), id, true); rErr == nil && fresh.Mp4 != "" && isAllowedVideoRedirectURL(fresh.Mp4) {
					targetURL = fresh.Mp4
					continue
				}
			}
			log.Printf("youtube stream %s proxy error: %v", id, err)
			writeJSONError(w, http.StatusBadGateway, "Upstream video stream unavailable")
			return
		}

		if (res.StatusCode == http.StatusForbidden || res.StatusCode == http.StatusGone || res.StatusCode == http.StatusUnauthorized) && attempt == 0 {
			res.Body.Close()
			evictCachedVideoStream(id)
			if fresh, rErr := resolveVideoStream(r.Context(), id, true); rErr == nil && fresh.Mp4 != "" && isAllowedVideoRedirectURL(fresh.Mp4) {
				targetURL = fresh.Mp4
				continue
			}
			writeJSONError(w, http.StatusBadGateway, fmt.Sprintf("Upstream video stream rejected (HTTP %d)", res.StatusCode))
			return
		}

		defer res.Body.Close()
		ct := res.Header.Get("Content-Type")
		if ct == "" {
			ct = "video/mp4"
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
		ID string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&payload); err != nil || !isValidYouTubeID(payload.ID) {
		http.Error(w, `{"error":"Invalid video id"}`, http.StatusBadRequest)
		return
	}
	videoID := strings.TrimSpace(payload.ID)
	log.Printf("Starting YouTube download for video id: %s", videoID)

	go func(id string) {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		meta, err := resolveVideoStream(ctx, id, false)
		cancel()
		if err != nil || meta.Mp4 == "" || !isAllowedVideoRedirectURL(meta.Mp4) {
			log.Printf("youtube download %s: stream resolution failed: %v", id, err)
			return
		}
		_ = os.MkdirAll("./data/media", 0755)
		fname := filepath.Base(sanitize(meta.Title) + ".mp4")
		path := filepath.Join("./data/media", fname)
		req, err := http.NewRequest(http.MethodGet, meta.Mp4, nil)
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

		_, dbErr := DB.Exec(
			"INSERT INTO videos (id, title, size) VALUES (?, ?, ?) "+
				"ON CONFLICT(id) DO UPDATE SET title=excluded.title, size=excluded.size",
			id, meta.Title, humanSize(written))
		if dbErr != nil {
			log.Printf("youtube download %s: db update: %v", id, dbErr)
		} else {
			log.Printf("youtube download finished: %s (%s)", path, humanSize(written))
		}
	}(videoID)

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