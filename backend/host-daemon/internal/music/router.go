package music

import (
	"encoding/json"
	"net/http"
	"os"
	"strings"

	"lifeos/host-daemon/internal/bus"
)

func RegisterRoutes(mux *http.ServeMux) {
	mux.HandleFunc("GET /api/v1/music/tracks", HandleGetTracks)
	mux.HandleFunc("GET /api/v1/music/tracks/{id}", HandleGetTrack)
	mux.HandleFunc("DELETE /api/v1/music/tracks/{id}", HandleDeleteTrack)
	mux.HandleFunc("DELETE /api/v1/music/tracks", HandleDeleteTrack)
	mux.HandleFunc("/api/v1/music/stream/", HandleGetStream)
	mux.HandleFunc("/api/v1/music/lyrics", HandleGetLyrics)
	mux.HandleFunc("/api/v1/music/search", HandleSearch)
	mux.HandleFunc("GET /api/v1/music/search/rich", HandleSearchRich)
	mux.HandleFunc("GET /api/v1/music/artist", HandleGetArtist)
	mux.HandleFunc("GET /api/v1/music/artist/{id}", HandleGetArtist)
	mux.HandleFunc("GET /api/v1/music/album", HandleGetAlbum)
	mux.HandleFunc("GET /api/v1/music/album/{id}", HandleGetAlbum)
	mux.HandleFunc("/api/v1/music/download", HandleDownload)
	mux.HandleFunc("/api/v1/music/resolve", HandleResolveStreamURL)
	mux.HandleFunc("/api/v1/music/ytstream/", HandleYTStream)
	mux.HandleFunc("GET /api/v1/music/po-token", HandleGetPoToken)
	mux.HandleFunc("GET /api/v1/music/direct-url", HandleGetDirectURL)

	// Liked Songs
	mux.HandleFunc("GET /api/v1/music/liked", HandleGetLiked)
	mux.HandleFunc("POST /api/v1/music/liked", HandleToggleLiked)
	mux.HandleFunc("DELETE /api/v1/music/liked/{id}", HandleRemoveLiked)

	// Playlists
	mux.HandleFunc("GET /api/v1/music/playlists", HandleGetPlaylists)
	mux.HandleFunc("POST /api/v1/music/playlists", HandleCreatePlaylist)
	mux.HandleFunc("GET /api/v1/music/playlists/{id}", HandleGetPlaylist)
	mux.HandleFunc("PATCH /api/v1/music/playlists/{id}", HandleUpdatePlaylist)
	mux.HandleFunc("DELETE /api/v1/music/playlists/{id}", HandleDeletePlaylist)
	mux.HandleFunc("GET /api/v1/music/playlists/{id}/tracks", HandleGetPlaylistTracks)
	mux.HandleFunc("POST /api/v1/music/playlists/{id}/tracks", HandleAddPlaylistTrack)
	mux.HandleFunc("DELETE /api/v1/music/playlists/{id}/tracks/{trackId}", HandleRemovePlaylistTrack)
	mux.HandleFunc("PATCH /api/v1/music/playlists/{id}/tracks/reorder", HandleReorderPlaylistTracks)

	// Download Queue
	mux.HandleFunc("GET /api/v1/music/downloads", HandleGetDownloadQueue)
	mux.HandleFunc("POST /api/v1/music/downloads", HandleEnqueueDownload)
	mux.HandleFunc("PATCH /api/v1/music/downloads/{id}", HandleUpdateDownload)
	mux.HandleFunc("DELETE /api/v1/music/downloads/{id}", HandleCancelDownload)
	mux.HandleFunc("DELETE /api/v1/music/downloads", HandleClearCompletedDownloads)

	// Listening History
	mux.HandleFunc("POST /api/v1/music/history", HandleRecordHistory)
	mux.HandleFunc("GET /api/v1/music/history", HandleGetHistory)
	mux.HandleFunc("GET /api/v1/music/stats", HandleGetStats)

	// Smart Playlists & Algorithmic Recommendations
	mux.HandleFunc("GET /api/v1/music/smart/discovery-weekly", HandleDiscoveryWeekly)
	mux.HandleFunc("GET /api/v1/music/smart/daily-mix", HandleDailyMix)
	mux.HandleFunc("GET /api/v1/music/smart/release-radar", HandleReleaseRadar)
	mux.HandleFunc("GET /api/v1/music/smart/recommendations", HandleRecommendations)
	mux.HandleFunc("GET /api/v1/music/recommendations", HandleRecommendations)

	// Library metadata repair (re-runs the title/artist match on old rows)
	mux.HandleFunc("GET /api/v1/music/maintenance/repair-metadata", HandleRepairMetadata)
	mux.HandleFunc("POST /api/v1/music/maintenance/repair-metadata", HandleRepairMetadata)

	// Hybrid Automix DSP Audio Analysis
	mux.HandleFunc("GET /api/v1/music/analysis/{id}", HandleGetTrackAnalysis)
	mux.HandleFunc("POST /api/v1/music/analysis/batch", HandleBatchTrackAnalysis)

	// YouTube Music Bidirectional Account Sync
	mux.HandleFunc("GET /api/v1/music/ytm/status", HandleYtmStatus)
	mux.HandleFunc("GET /api/v1/music/ytm/artists", HandleYtmArtists)
	mux.HandleFunc("GET /api/v1/music/ytm/home", HandleYtmHome)
	mux.HandleFunc("POST /api/v1/music/ytm/connect", HandleYtmConnect)
	mux.HandleFunc("POST /api/v1/music/ytm/disconnect", HandleYtmDisconnect)
	mux.HandleFunc("POST /api/v1/music/ytm/sync", HandleYtmSyncNow)
	mux.HandleFunc("POST /api/v1/music/ytm/settings", HandleYtmSaveSettings)
	mux.HandleFunc("POST /api/v1/music/ytm/import-takeout", HandleYtmImportTakeout)

	// Lossless & Engine Settings
	mux.HandleFunc("GET /api/v1/music/config", HandleGetConfig)
	mux.HandleFunc("POST /api/v1/music/config", HandleSaveConfig)
	mux.HandleFunc("POST /api/v1/music/config/test-slskd", HandleTestSlskd)

	StartQueueWorker()
	StartMetadataRepairWorker()
	StartYtmSyncWorker()
}

type Track struct {
	ID           string  `json:"id"`
	Title        string  `json:"title"`
	Artist       string  `json:"artist"`
	Album        string  `json:"album"`
	FilePath     string  `json:"file_path"`
	Duration     float64 `json:"duration"`
	Thumbnail    string  `json:"thumbnail"`
	ThumbnailURL string  `json:"thumbnail_url,omitempty"`
}

func HandleGetTracks(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	includeRemote := r.URL.Query().Get("include_remote") == "1"
	query := "SELECT id, title, artist, album, file_path, duration, COALESCE(NULLIF(thumbnail, ''), thumbnail_url, '') FROM music_tracks WHERE 1=1"
	var args []any
	if !includeRemote {
		query += " AND file_path != ''"
	}
	if q := strings.TrimSpace(r.URL.Query().Get("q")); q != "" {
		query += " AND (title LIKE ? OR artist LIKE ? OR album LIKE ?)"
		args = append(args, "%"+q+"%", "%"+q+"%", "%"+q+"%")
	}
	query += " ORDER BY artist, title"

	rows, err := DB.Query(query, args...)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer rows.Close()

	var tracks []Track
	for rows.Next() {
		var t Track
		var thumb string
		if err := rows.Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.FilePath, &t.Duration, &thumb); err == nil {
			t.Thumbnail = thumb
			t.ThumbnailURL = thumb
			tracks = append(tracks, t)
		}
	}

	if tracks == nil {
		tracks = []Track{}
	}

	json.NewEncoder(w).Encode(tracks)
}

// HandleGetTrack serves a single track by id (embed card render).
func HandleGetTrack(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	id := r.PathValue("id")

	var t Track
	var thumb string
	if err := DB.QueryRow("SELECT id, title, artist, album, file_path, duration, COALESCE(NULLIF(thumbnail, ''), thumbnail_url, '') FROM music_tracks WHERE id = ?", id).
		Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.FilePath, &t.Duration, &thumb); err != nil {
		http.Error(w, "Track not found", http.StatusNotFound)
		return
	}
	t.Thumbnail = thumb
	t.ThumbnailURL = thumb
	json.NewEncoder(w).Encode(t)
}

func HandleGetStream(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type")
	w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
	w.Header().Set("Pragma", "no-cache")
	w.Header().Set("Expires", "0")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	if !streamRateLimiter.allow(clientIP(r)) {
		w.Header().Set("Retry-After", "2")
		http.Error(w, "Too many requests", http.StatusTooManyRequests)
		return
	}

	trackID := extractStreamTrackID(r)
	if trackID == "" {
		http.Error(w, "Missing track ID", http.StatusBadRequest)
		return
	}
	if !isValidMediaID(trackID) {
		http.Error(w, "Invalid track ID", http.StatusBadRequest)
		return
	}

	if serveLocalLibraryTrack(w, r, trackID) {
		return
	}

	// If not available locally on disk, stream live via YouTube
	serveYTStreamByID(w, r, trackID)
}

func HandleDeleteTrack(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	id := r.PathValue("id")
	if id == "" {
		id = r.URL.Query().Get("id")
	}
	if id == "" {
		http.Error(w, "Missing track id", http.StatusBadRequest)
		return
	}

	var filePath string
	_ = DB.QueryRow("SELECT file_path FROM music_tracks WHERE id = ?", id).Scan(&filePath)
	if filePath != "" {
		_ = os.Remove(filePath)
	}

	// Also remove cache file if any (guarded against traversal).
	if cachePath, err := safeCacheFilePath(getCacheDir(), id); err == nil {
		_ = os.Remove(cachePath)
	}

	_, err := DB.Exec("DELETE FROM music_tracks WHERE id = ?", id)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	// Keep playlist memberships, cached track counts, and DSP analysis clean on delete
	_, _ = DB.Exec("DELETE FROM playlist_tracks WHERE track_id = ?", id)
	_, _ = DB.Exec("DELETE FROM track_audio_features WHERE track_id = ?", id)
	_, _ = DB.Exec(`UPDATE playlists SET
		track_count = (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = playlists.id),
		total_duration = (SELECT COALESCE(SUM(COALESCE(mt.duration, 0)), 0) FROM playlist_tracks pt LEFT JOIN music_tracks mt ON mt.id = pt.track_id WHERE pt.playlist_id = playlists.id)
		WHERE is_smart = 0`)

	bus.Publish(bus.Event{
		Topic: "music:deleted",
		Payload: map[string]any{
			"track_id": id,
		},
	})

	json.NewEncoder(w).Encode(map[string]any{"status": "deleted", "id": id})
}

// HandleMusicOptions satisfies preflight requests for music endpoints.
// Origin allowlisting is enforced by the outer withCORS middleware.
func HandleMusicOptions(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type")
	w.WriteHeader(http.StatusNoContent)
}
