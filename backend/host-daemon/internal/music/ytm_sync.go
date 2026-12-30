package music

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	ytmSyncInterval       = 30 * time.Minute
	ytmOutboxInterval     = 20 * time.Second
	ytmMinRequestInterval = 400 * time.Millisecond
	ytmMaxOutboxAttempts  = 5
	ytmMaxPagesPerPull    = 12
)

// YtmSyncStats summarizes the most recent YouTube Music sync pass.
type YtmSyncStats struct {
	LikedSynced     int `json:"liked_synced"`
	PlaylistsSynced int `json:"playlists_synced"`
	HistorySynced   int `json:"history_synced"`
	ArtistsSynced   int `json:"artists_synced"`
	OutboxPushed    int `json:"outbox_pushed"`
	OutboxPending   int `json:"outbox_pending"`
}

// YtmSyncStatus is the masked status payload returned to clients (never exposes cookies).
type YtmSyncStatus struct {
	Connected          bool         `json:"connected"`
	AuthValid          bool         `json:"auth_valid"`
	AccountLabel       string       `json:"account_label"`
	SyncEnabled        bool         `json:"sync_enabled"`
	HistoryPushEnabled bool         `json:"history_push_enabled"`
	Syncing            bool         `json:"syncing"`
	LastSyncAt         int64        `json:"last_sync_at"`
	LastError          string       `json:"last_error"`
	Stats              YtmSyncStats `json:"stats"`
}

var (
	ytmSyncMu      sync.Mutex
	ytmSyncingFlag bool
	ytmWorkerOnce  sync.Once
	ytmRateMu      sync.Mutex
	ytmLastReqAt   time.Time

	// Injectable hooks for deterministic unit tests without hitting YouTube over the network.
	ytmPostFn        = innerTubePostAuth
	ytmTrackingGetFn = sendYtmTrackingPing
)

func ytmThrottleWait(ctx context.Context) error {
	ytmRateMu.Lock()
	wait := ytmMinRequestInterval - time.Since(ytmLastReqAt)
	if wait < 0 {
		wait = 0
	}
	ytmLastReqAt = time.Now().Add(wait)
	ytmRateMu.Unlock()
	if wait <= 0 {
		return nil
	}
	select {
	case <-time.After(wait):
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// StartYtmSyncWorker launches the lightweight periodic Pull + Outbox flush loop.
func StartYtmSyncWorker() {
	ytmWorkerOnce.Do(func() {
		go func() {
			outboxTicker := time.NewTicker(ytmOutboxInterval)
			pullTicker := time.NewTicker(ytmSyncInterval)
			defer outboxTicker.Stop()
			defer pullTicker.Stop()

			// Run an initial pull shortly after startup if connected and never synced yet
			// (avoids waiting a full 30-minute interval after connecting or restarting).
			startupTimer := time.NewTimer(15 * time.Second)
			defer startupTimer.Stop()

			for {
				select {
				case <-startupTimer.C:
					if isYtmSyncActive() && GetMusicConfig(cfgYtmLastSyncAt) == "" {
						ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
						_, _ = RunYtmFullSync(ctx)
						cancel()
					}
					ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
					_ = backfillMissingTrackMetadata(ctx, 80)
					cancel()
				case <-outboxTicker.C:
					if isYtmSyncActive() {
						ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
						_, _ = FlushYtmOutbox(ctx)
						cancel()
					}
				case <-pullTicker.C:
					if isYtmSyncActive() {
						ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
						_, _ = RunYtmFullSync(ctx)
						cancel()
					}
				}
			}
		}()
	})
}

func getYtmSyncStatus() YtmSyncStatus {
	_, hasCreds := loadYtmCredentials()
	authState := GetMusicConfig(cfgYtmAuthState)
	lastSync, _ := strconv.ParseInt(GetMusicConfig(cfgYtmLastSyncAt), 10, 64)

	var stats YtmSyncStats
	if raw := GetMusicConfig(cfgYtmSyncStats); raw != "" {
		_ = json.Unmarshal([]byte(raw), &stats)
	}
	refreshYtmStatsFromDB(&stats)
	if DB != nil {
		_ = DB.QueryRow("SELECT COUNT(*) FROM ytm_sync_outbox WHERE attempts < ?", ytmMaxOutboxAttempts).Scan(&stats.OutboxPending)
	}

	ytmSyncMu.Lock()
	syncing := ytmSyncingFlag
	ytmSyncMu.Unlock()

	return YtmSyncStatus{
		Connected:          hasCreds,
		AuthValid:          hasCreds && authState != "expired",
		AccountLabel:       GetMusicConfig(cfgYtmAccountLabel),
		SyncEnabled:        GetMusicConfig(cfgYtmSyncEnabled) == "true",
		HistoryPushEnabled: GetMusicConfig(cfgYtmHistoryPushEnabled) != "false",
		Syncing:            syncing,
		LastSyncAt:         lastSync,
		LastError:          GetMusicConfig(cfgYtmLastError),
		Stats:              stats,
	}
}

// verifyYtmAccount validates cookies against `account/account_menu` and extracts
// the user's account display name/handle.
func verifyYtmAccount(ctx context.Context, creds YtmCredentials) (string, error) {
	root, err := ytmPostFn(ctx, "account/account_menu", map[string]any{}, &creds)
	if err != nil {
		return "", err
	}
	label := extractAccountMenuLabel(root)
	if label == "" {
		// Unauthenticated account_menu omits activeAccountHeaderRenderer.
		return "", fmt.Errorf("cookies were not accepted as a signed-in YouTube Music session")
	}
	return label, nil
}

func extractAccountMenuLabel(root map[string]any) string {
	var found string
	var walk func(v any)
	walk = func(v any) {
		if found != "" {
			return
		}
		switch node := v.(type) {
		case map[string]any:
			if hdr, ok := node["activeAccountHeaderRenderer"].(map[string]any); ok {
				name := extractYtmRunsText(hdr["accountName"])
				handle := extractYtmRunsText(hdr["channelHandle"])
				if name != "" && handle != "" && handle != name {
					found = fmt.Sprintf("%s (%s)", name, handle)
					return
				}
				if name != "" {
					found = name
					return
				}
				if handle != "" {
					found = handle
					return
				}
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return strings.TrimSpace(found)
}

func extractYtmRunsText(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	if s, ok := m["simpleText"].(string); ok && strings.TrimSpace(s) != "" {
		return strings.TrimSpace(s)
	}
	runs, ok := m["runs"].([]any)
	if !ok {
		return ""
	}
	var sb strings.Builder
	for _, r := range runs {
		if rm, ok := r.(map[string]any); ok {
			if txt, ok := rm["text"].(string); ok {
				sb.WriteString(txt)
			}
		}
	}
	return strings.TrimSpace(sb.String())
}

// ------------------------------------------------------------------ Pull Sync

type ytmTrackItem struct {
	VideoID       string
	SetVideoID    string
	Title         string
	Artist        string
	Album         string
	Thumbnail     string
	Duration      float64
	SectionBucket string
}

type ytmPlaylistSummary struct {
	BrowseID   string
	PlaylistID string
	Title      string
	Thumbnail  string
}

type ytmArtistSummary struct {
	ArtistID    string
	Name        string
	Thumbnail   string
	Subscribers string
}

// RunYtmFullSync executes one mutual-exclusion-guarded Outbox flush + Pull sync
// across Liked Songs, Playlists, Listening History, and Subscribed Artists.
func RunYtmFullSync(ctx context.Context) (YtmSyncStats, error) {
	var stats YtmSyncStats
	creds, ok := loadYtmCredentials()
	if !ok {
		return stats, fmt.Errorf("youtube music account not connected")
	}

	ytmSyncMu.Lock()
	if ytmSyncingFlag {
		ytmSyncMu.Unlock()
		return stats, fmt.Errorf("sync already in progress")
	}
	ytmSyncingFlag = true
	ytmSyncMu.Unlock()
	defer func() {
		ytmSyncMu.Lock()
		ytmSyncingFlag = false
		ytmSyncMu.Unlock()
	}()

	// 1. Flush pending local changes to YouTube Music first so Pull sees our edits.
	pushed, _ := FlushYtmOutbox(ctx)
	stats.OutboxPushed = pushed

	// 2. Pull Liked Songs
	if n, err := pullYtmLikedSongs(ctx, creds); err != nil {
		_ = SetMusicConfig(cfgYtmLastError, err.Error())
		return stats, err
	} else {
		stats.LikedSynced = n
	}

	// 3. Pull Playlists & their tracks
	if n, err := pullYtmPlaylists(ctx, creds); err != nil {
		_ = SetMusicConfig(cfgYtmLastError, err.Error())
		return stats, err
	} else {
		stats.PlaylistsSynced = n
	}

	// 4. Pull Listening History
	if n, err := pullYtmHistory(ctx, creds); err != nil {
		_ = SetMusicConfig(cfgYtmLastError, err.Error())
		return stats, err
	} else {
		stats.HistorySynced = n
	}

	// 5. Pull Subscribed / Library Artists (best-effort)
	if n, err := pullYtmLibraryArtists(ctx, creds); err == nil {
		stats.ArtistsSynced = n
	}

	refreshYtmStatsFromDB(&stats)
	if DB != nil {
		_ = DB.QueryRow("SELECT COUNT(*) FROM ytm_sync_outbox WHERE attempts < ?", ytmMaxOutboxAttempts).Scan(&stats.OutboxPending)
	}

	now := time.Now().UnixMilli()
	_ = SetMusicConfig(cfgYtmAuthState, "valid")
	_ = SetMusicConfig(cfgYtmLastSyncAt, strconv.FormatInt(now, 10))
	_ = SetMusicConfig(cfgYtmLastError, "")
	if raw, err := json.Marshal(stats); err == nil {
		_ = SetMusicConfig(cfgYtmSyncStats, string(raw))
	}
	invalidateYtmHomeCache()
	return stats, nil
}

// refreshYtmStatsFromDB replaces per-run deltas with durable database totals so
// re-syncs never reset History (or other counters) back to 0 after INSERT OR IGNORE.
func refreshYtmStatsFromDB(stats *YtmSyncStats) {
	if DB == nil || stats == nil {
		return
	}
	var liked, playlists, history, artists int
	if err := DB.QueryRow("SELECT COUNT(*) FROM liked_songs").Scan(&liked); err == nil {
		stats.LikedSynced = liked
	}
	if err := DB.QueryRow("SELECT COUNT(*) FROM playlists WHERE id IN (SELECT local_id FROM ytm_sync_map WHERE entity_type = 'playlist')").Scan(&playlists); err == nil {
		stats.PlaylistsSynced = playlists
	}
	if err := DB.QueryRow("SELECT COUNT(*) FROM listening_history WHERE source IN ('ytm_sync', 'ytm_takeout')").Scan(&history); err == nil {
		stats.HistorySynced = history
	}
	if err := DB.QueryRow("SELECT COUNT(*) FROM ytm_library_artists").Scan(&artists); err == nil {
		stats.ArtistsSynced = artists
	}
}

func upsertSyncedTrackMetadata(t ytmTrackItem, now int64) {
	if DB == nil || t.VideoID == "" || t.Title == "" {
		return
	}
	artist := t.Artist
	if artist == "" {
		artist = "Unknown Artist"
	}
	thumb := t.Thumbnail
	if thumb == "" && isYouTubeVideoID(t.VideoID) {
		thumb = "https://i.ytimg.com/vi/" + t.VideoID + "/hqdefault.jpg"
	}
	_, err := DB.Exec(`
		INSERT INTO music_tracks (id, title, artist, album, file_path, thumbnail, thumbnail_url, yt_dlp_id, duration, added_at, updated_at)
		VALUES (?, ?, ?, ?, '', ?, ?, ?, ?, ?, ?)
		ON CONFLICT(id) DO UPDATE SET
			title = CASE WHEN excluded.title != '' THEN excluded.title ELSE music_tracks.title END,
			artist = CASE WHEN excluded.artist != '' AND excluded.artist != 'Unknown Artist' THEN excluded.artist ELSE music_tracks.artist END,
			album = CASE WHEN excluded.album != '' AND music_tracks.album = '' THEN excluded.album ELSE music_tracks.album END,
			thumbnail = CASE WHEN excluded.thumbnail != '' AND (music_tracks.thumbnail = '' OR (music_tracks.thumbnail LIKE '%ytimg.com%' AND music_tracks.thumbnail NOT LIKE '%maxresdefault%')) THEN excluded.thumbnail ELSE music_tracks.thumbnail END,
			thumbnail_url = CASE WHEN excluded.thumbnail_url != '' AND (music_tracks.thumbnail_url = '' OR (music_tracks.thumbnail_url LIKE '%ytimg.com%' AND music_tracks.thumbnail_url NOT LIKE '%maxresdefault%')) THEN excluded.thumbnail_url ELSE music_tracks.thumbnail_url END,
			duration = CASE WHEN excluded.duration > 0 AND music_tracks.duration <= 0 THEN excluded.duration ELSE music_tracks.duration END,
			updated_at = excluded.updated_at`,
		t.VideoID, t.Title, artist, t.Album, thumb, thumb, t.VideoID, t.Duration, now, now,
	)
	if err != nil {
		log.Printf("music ytm sync: upsertSyncedTrackMetadata(%s) failed: %v", t.VideoID, err)
		_, fbErr := DB.Exec(`
			INSERT INTO music_tracks (id, title, artist, album, file_path, thumbnail, thumbnail_url, duration, added_at)
			VALUES (?, ?, ?, ?, '', ?, ?, ?, ?)
			ON CONFLICT(id) DO UPDATE SET
				title = CASE WHEN excluded.title != '' THEN excluded.title ELSE music_tracks.title END,
				artist = CASE WHEN excluded.artist != '' AND excluded.artist != 'Unknown Artist' THEN excluded.artist ELSE music_tracks.artist END,
				thumbnail = CASE WHEN excluded.thumbnail != '' THEN excluded.thumbnail ELSE music_tracks.thumbnail END,
				thumbnail_url = CASE WHEN excluded.thumbnail_url != '' THEN excluded.thumbnail_url ELSE music_tracks.thumbnail_url END`,
			t.VideoID, t.Title, artist, t.Album, thumb, thumb, t.Duration, now,
		)
		if fbErr != nil {
			log.Printf("music ytm sync: fallback upsert(%s) failed: %v", t.VideoID, fbErr)
		}
	}
}

// backfillMissingTrackMetadata heals orphan listening_history / liked_songs /
// playlist_tracks rows that lack a music_tracks title, artist, or thumbnail by
// fetching videoDetails via InnerTube /player.
func backfillMissingTrackMetadata(ctx context.Context, maxTracks int) int {
	if DB == nil || maxTracks <= 0 {
		return 0
	}
	rows, err := DB.Query(`
		SELECT DISTINCT ids.track_id
		FROM (
			SELECT track_id FROM listening_history
			UNION
			SELECT id AS track_id FROM liked_songs
			UNION
			SELECT track_id FROM playlist_tracks
		) ids
		LEFT JOIN music_tracks mt ON mt.id = ids.track_id
		WHERE length(ids.track_id) = 11
		  AND (
			mt.id IS NULL
			OR COALESCE(trim(mt.title), '') = ''
			OR mt.title LIKE 'Track %'
			OR COALESCE(trim(mt.artist), '') IN ('', 'Unknown', 'Unknown Artist')
			OR COALESCE(trim(NULLIF(mt.thumbnail, '')), trim(mt.thumbnail_url), '') = ''
		  )
		LIMIT ?`, maxTracks)
	if err != nil {
		log.Printf("music ytm backfill query failed: %v", err)
		return 0
	}
	var ids []string
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil && isYouTubeVideoID(id) {
			ids = append(ids, id)
		}
	}
	rows.Close()

	var credsPtr *YtmCredentials
	if creds, ok := loadYtmCredentials(); ok {
		credsPtr = &creds
	}

	healed := 0
	now := time.Now().UnixMilli()
	for _, vid := range ids {
		if ctx.Err() != nil {
			break
		}
		if err := ytmThrottleWait(ctx); err != nil {
			break
		}
		root, err := ytmPostFn(ctx, "player", map[string]any{"videoId": vid}, credsPtr)
		if err != nil {
			continue
		}
		vd, ok := root["videoDetails"].(map[string]any)
		if !ok {
			continue
		}
		title, _ := vd["title"].(string)
		title = strings.TrimSpace(title)
		if title == "" {
			continue
		}
		author, _ := vd["author"].(string)
		artist := cleanArtistToken(author)
		if artist == "" {
			artist = strings.TrimSpace(author)
		}
		var dur float64
		if ls, ok := vd["lengthSeconds"].(string); ok {
			if n, pErr := strconv.ParseFloat(strings.TrimSpace(ls), 64); pErr == nil {
				dur = n
			}
		}
		thumb := ""
		if thObj, ok := vd["thumbnail"].(map[string]any); ok {
			thumb = extractNestedThumbnail(thObj)
		}
		if thumb == "" {
			thumb = "https://i.ytimg.com/vi/" + vid + "/hqdefault.jpg"
		}
		upsertSyncedTrackMetadata(ytmTrackItem{
			VideoID:   vid,
			Title:     title,
			Artist:    artist,
			Thumbnail: thumb,
			Duration:  dur,
		}, now)
		healed++
	}
	if healed > 0 {
		log.Printf("music ytm backfill: healed metadata for %d/%d orphan tracks", healed, len(ids))
	}
	return healed
}

func pullYtmLikedSongs(ctx context.Context, creds YtmCredentials) (int, error) {
	// YouTube Music stores Liked Music under the VLLM playlist browseId;
	// FEmusic_liked_videos now returns an empty "No songs yet" library placeholder.
	items, truncated, err := fetchYtmBrowseTracksFull(ctx, creds, "VLLM", ytmMaxPagesPerPull)
	if err != nil || len(items) == 0 {
		legacyItems, legacyTrunc, legacyErr := fetchYtmBrowseTracksFull(ctx, creds, "FEmusic_liked_videos", ytmMaxPagesPerPull)
		if legacyErr == nil && len(legacyItems) > 0 {
			items, truncated, err = legacyItems, legacyTrunc, nil
		} else if err != nil && legacyErr == nil {
			items, truncated, err = legacyItems, legacyTrunc, nil
		}
	}
	if err != nil {
		return 0, fmt.Errorf("pull liked songs: %w", err)
	}
	now := time.Now().UnixMilli()
	count := 0
	remoteSet := make(map[string]bool, len(items))
	for i, it := range items {
		remoteSet[it.VideoID] = true
		upsertSyncedTrackMetadata(it, now)
		// Preserve newest-first ordering using descending timestamps.
		likedAt := now - int64(i)*1000
		_, _ = DB.Exec("INSERT OR IGNORE INTO liked_songs (id, liked_at) VALUES (?, ?)", it.VideoID, likedAt)
		_, _ = DB.Exec(`
			INSERT INTO ytm_sync_map (entity_type, local_id, ytm_id, last_synced_at)
			VALUES ('liked', ?, ?, ?)
			ON CONFLICT(entity_type, local_id) DO UPDATE SET last_synced_at = excluded.last_synced_at`,
			it.VideoID, it.VideoID, now,
		)
		count++
	}
	// Reconcile remote unlikes ONLY on a complete, non-truncated pull, and only
	// for tracks previously synced from YTM so local-only likes are preserved.
	if !truncated {
		rows, qErr := DB.Query("SELECT local_id FROM ytm_sync_map WHERE entity_type = 'liked'")
		if qErr == nil {
			var toRemove []string
			for rows.Next() {
				var id string
				if rows.Scan(&id) == nil && !remoteSet[id] {
					toRemove = append(toRemove, id)
				}
			}
			rows.Close()
			for _, id := range toRemove {
				_, _ = DB.Exec("DELETE FROM liked_songs WHERE id = ?", id)
				_, _ = DB.Exec("DELETE FROM ytm_sync_map WHERE entity_type = 'liked' AND local_id = ?", id)
			}
		}
	}
	return count, nil
}

func pullYtmPlaylists(ctx context.Context, creds YtmCredentials) (int, error) {
	summaries, err := fetchYtmPlaylistSummaries(ctx, creds, 6)
	if err != nil {
		return 0, fmt.Errorf("pull playlists: %w", err)
	}
	localUser := strings.TrimSpace(GetMusicConfig("ytm_local_user"))
	if localUser == "" {
		localUser = "panospds"
	}
	now := time.Now().UnixMilli()
	synced := 0

	for _, pl := range summaries {
		if pl.PlaylistID == "" || pl.PlaylistID == "LM" || pl.PlaylistID == "SE" || pl.PlaylistID == "RDPN" {
			continue
		}
		browseID := pl.BrowseID
		if browseID == "" {
			browseID = "VL" + pl.PlaylistID
		}
		tracks, truncated, tErr := fetchYtmBrowseTracksFull(ctx, creds, browseID, 6)
		if tErr != nil {
			log.Printf("music ytm sync: playlist %s (%s) tracks note: %v", pl.Title, pl.PlaylistID, tErr)
			continue
		}

		// Resolve existing local playlist via ytm_sync_map to prevent duplicates.
		var localID string
		_ = DB.QueryRow("SELECT local_id FROM ytm_sync_map WHERE entity_type = 'playlist' AND ytm_id = ?", pl.PlaylistID).Scan(&localID)
		if localID == "" {
			localID = "ytmpl-" + pl.PlaylistID
			_, _ = DB.Exec(`
				INSERT INTO playlists (id, user_id, name, description, cover_art_url, is_smart, track_count, created_at, updated_at)
				VALUES (?, ?, ?, 'Synced from YouTube Music', ?, 0, ?, ?, ?)
				ON CONFLICT(id) DO UPDATE SET
					name = excluded.name,
					cover_art_url = CASE WHEN excluded.cover_art_url != '' THEN excluded.cover_art_url ELSE playlists.cover_art_url END,
					updated_at = excluded.updated_at`,
				localID, localUser, pl.Title, pl.Thumbnail, len(tracks), now, now,
			)
			_, _ = DB.Exec(`
				INSERT INTO ytm_sync_map (entity_type, local_id, ytm_id, last_synced_at)
				VALUES ('playlist', ?, ?, ?)
				ON CONFLICT(entity_type, local_id) DO UPDATE SET ytm_id = excluded.ytm_id, last_synced_at = excluded.last_synced_at`,
				localID, pl.PlaylistID, now,
			)
		} else {
			_, _ = DB.Exec(`
				UPDATE playlists SET
					name = CASE WHEN ? != '' THEN ? ELSE name END,
					cover_art_url = CASE WHEN ? != '' THEN ? ELSE cover_art_url END,
					updated_at = ?
				WHERE id = ?`,
				pl.Title, pl.Title, pl.Thumbnail, pl.Thumbnail, now, localID,
			)
			_, _ = DB.Exec("UPDATE ytm_sync_map SET last_synced_at = ? WHERE entity_type = 'playlist' AND local_id = ?", now, localID)
		}

		remoteTrackIDs := make(map[string]bool, len(tracks))
		for pos, tr := range tracks {
			remoteTrackIDs[tr.VideoID] = true
			upsertSyncedTrackMetadata(tr, now)
			ptID := localID + "-" + tr.VideoID
			_, _ = DB.Exec(`
				INSERT INTO playlist_tracks (id, playlist_id, track_id, position, added_at, ytm_set_video_id)
				VALUES (?, ?, ?, ?, ?, ?)
				ON CONFLICT(id, playlist_id, track_id) DO UPDATE SET
					position = excluded.position,
					ytm_set_video_id = CASE WHEN excluded.ytm_set_video_id != '' THEN excluded.ytm_set_video_id ELSE playlist_tracks.ytm_set_video_id END`,
				ptID, localID, tr.VideoID, pos, now, tr.SetVideoID,
			)
		}
		// Reconcile tracks removed on YouTube Music when fetch was complete.
		if !truncated {
			rows, qErr := DB.Query("SELECT track_id FROM playlist_tracks WHERE playlist_id = ?", localID)
			if qErr == nil {
				var stale []string
				for rows.Next() {
					var tid string
					if rows.Scan(&tid) == nil && !remoteTrackIDs[tid] {
						stale = append(stale, tid)
					}
				}
				rows.Close()
				for _, tid := range stale {
					_, _ = DB.Exec("DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?", localID, tid)
				}
			}
		}
		_, _ = DB.Exec(`
			UPDATE playlists SET
				track_count = (SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = ?),
				total_duration = (SELECT COALESCE(SUM(COALESCE(mt.duration, 0)), 0) FROM playlist_tracks pt LEFT JOIN music_tracks mt ON mt.id = pt.track_id WHERE pt.playlist_id = ?),
				updated_at = ?
			WHERE id = ?`, localID, localID, now, localID)
		synced++
	}
	return synced, nil
}

func pullYtmHistory(ctx context.Context, creds YtmCredentials) (int, error) {
	items, _, err := fetchYtmBrowseTracksFull(ctx, creds, "FEmusic_history", 4)
	if err != nil {
		return 0, fmt.Errorf("pull history: %w", err)
	}
	now := time.Now().UnixMilli()
	fallbackBucket := time.Now().UTC().Format("2006-01-02")
	inserted := 0
	for i, it := range items {
		upsertSyncedTrackMetadata(it, now)
		// Use the YouTube Music shelf section header (e.g. "Today", "Last week",
		// "March 2026") so older listens aren't re-inserted every day as today.
		bucket := strings.ToLower(strings.TrimSpace(it.SectionBucket))
		if bucket == "" {
			bucket = fallbackBucket
		}
		sum := sha1.Sum([]byte(it.VideoID + ":" + bucket))
		lhID := "ytm-" + hex.EncodeToString(sum[:8])
		playedAt := now - int64(i)*60000
		durMs := int64(it.Duration * 1000)
		res, err := DB.Exec(`
			INSERT OR IGNORE INTO listening_history (id, track_id, played_at, position_ms, duration_ms, completion_rate, skipped, source)
			VALUES (?, ?, ?, ?, ?, 1.0, 0, 'ytm_sync')`,
			lhID, it.VideoID, playedAt, durMs, durMs,
		)
		if err == nil {
			if aff, _ := res.RowsAffected(); aff > 0 {
				inserted++
			}
		}
	}
	return inserted, nil
}

func pullYtmLibraryArtists(ctx context.Context, creds YtmCredentials) (int, error) {
	artists, err := fetchYtmLibraryArtists(ctx, creds, 8)
	if err != nil {
		return 0, err
	}
	now := time.Now().UnixMilli()
	for _, a := range artists {
		_, _ = DB.Exec(`
			INSERT INTO ytm_library_artists (artist_id, name, thumbnail_url, subscribers, synced_at)
			VALUES (?, ?, ?, ?, ?)
			ON CONFLICT(artist_id) DO UPDATE SET
				name = excluded.name,
				thumbnail_url = CASE WHEN excluded.thumbnail_url != '' THEN excluded.thumbnail_url ELSE ytm_library_artists.thumbnail_url END,
				subscribers = CASE WHEN excluded.subscribers != '' THEN excluded.subscribers ELSE ytm_library_artists.subscribers END,
				synced_at = excluded.synced_at`,
			a.ArtistID, a.Name, a.Thumbnail, a.Subscribers, now,
		)
	}
	return len(artists), nil
}

func fetchYtmPlaylistSummaries(ctx context.Context, creds YtmCredentials, maxPages int) ([]ytmPlaylistSummary, error) {
	var all []ytmPlaylistSummary
	seen := make(map[string]bool)
	continuation := ""

	for page := 0; page < maxPages; page++ {
		if err := ytmThrottleWait(ctx); err != nil {
			if page == 0 {
				return nil, err
			}
			break
		}
		body := map[string]any{}
		if continuation == "" {
			body["browseId"] = "FEmusic_liked_playlists"
		} else {
			body["continuation"] = continuation
		}
		root, err := ytmPostFn(ctx, "browse", body, &creds)
		if err != nil {
			if page == 0 {
				return nil, err
			}
			break
		}
		for _, pl := range extractYtmPlaylistSummaries(root) {
			if pl.PlaylistID == "" || seen[pl.PlaylistID] {
				continue
			}
			seen[pl.PlaylistID] = true
			all = append(all, pl)
		}
		nextCont := extractContinuationToken(root)
		if nextCont == "" || nextCont == continuation {
			break
		}
		continuation = nextCont
	}
	return all, nil
}

func fetchYtmLibraryArtists(ctx context.Context, creds YtmCredentials, maxPages int) ([]ytmArtistSummary, error) {
	var all []ytmArtistSummary
	seen := make(map[string]bool)
	continuation := ""

	for page := 0; page < maxPages; page++ {
		if err := ytmThrottleWait(ctx); err != nil {
			if page == 0 {
				return nil, err
			}
			break
		}
		body := map[string]any{}
		if continuation == "" {
			body["browseId"] = "FEmusic_library_corpus_track_artists"
		} else {
			body["continuation"] = continuation
		}
		root, err := ytmPostFn(ctx, "browse", body, &creds)
		if err != nil {
			if page == 0 {
				return nil, err
			}
			break
		}
		for _, a := range extractYtmArtists(root) {
			if a.ArtistID == "" || seen[a.ArtistID] {
				continue
			}
			seen[a.ArtistID] = true
			all = append(all, a)
		}
		nextCont := extractContinuationToken(root)
		if nextCont == "" || nextCont == continuation {
			break
		}
		continuation = nextCont
	}
	return all, nil
}

func fetchYtmBrowseTracks(ctx context.Context, creds YtmCredentials, browseID string, maxPages int) ([]ytmTrackItem, error) {
	all, _, err := fetchYtmBrowseTracksFull(ctx, creds, browseID, maxPages)
	return all, err
}

func fetchYtmBrowseTracksFull(ctx context.Context, creds YtmCredentials, browseID string, maxPages int) ([]ytmTrackItem, bool, error) {
	var all []ytmTrackItem
	seen := make(map[string]bool)
	continuation := ""
	truncated := false

	for page := 0; page < maxPages; page++ {
		if err := ytmThrottleWait(ctx); err != nil {
			return all, true, err
		}
		body := map[string]any{}
		if continuation == "" {
			body["browseId"] = browseID
		} else {
			body["continuation"] = continuation
		}
		root, err := ytmPostFn(ctx, "browse", body, &creds)
		if err != nil {
			if page == 0 {
				return nil, false, err
			}
			truncated = true
			break
		}
		pageItems := extractYtmTrackItems(root)
		for _, it := range pageItems {
			dedupKey := it.VideoID
			if it.SectionBucket != "" {
				dedupKey = it.SectionBucket + ":" + it.VideoID
			}
			if it.VideoID == "" || seen[dedupKey] {
				continue
			}
			seen[dedupKey] = true
			all = append(all, it)
		}
		nextCont := extractContinuationToken(root)
		if nextCont == "" || nextCont == continuation {
			break
		}
		if page == maxPages-1 {
			truncated = true
			break
		}
		continuation = nextCont
	}
	return all, truncated, nil
}

func extractYtmTrackItems(root map[string]any) []ytmTrackItem {
	var out []ytmTrackItem
	var walk func(v any, section string)
	walk = func(v any, section string) {
		switch node := v.(type) {
		case map[string]any:
			if shelf, ok := node["musicShelfRenderer"].(map[string]any); ok {
				shelfTitle := extractYtmRunsText(shelf["title"])
				nextSection := section
				if shelfTitle != "" {
					nextSection = shelfTitle
				}
				for _, child := range shelf {
					walk(child, nextSection)
				}
				return
			}
			if item, ok := node["musicResponsiveListItemRenderer"].(map[string]any); ok {
				if parsed, ok := parseYtmResponsiveTrack(item); ok {
					parsed.SectionBucket = section
					out = append(out, parsed)
				}
				return
			}
			for _, child := range node {
				walk(child, section)
			}
		case []any:
			for _, child := range node {
				walk(child, section)
			}
		}
	}
	walk(root, "")
	return out
}

func parseYtmResponsiveTrack(item map[string]any) (ytmTrackItem, bool) {
	var t ytmTrackItem
	// Extract videoId & setVideoId from playlistItemData first.
	if pid, ok := item["playlistItemData"].(map[string]any); ok {
		t.VideoID, _ = pid["videoId"].(string)
		t.SetVideoID, _ = pid["playlistSetVideoId"].(string)
	}

	// Reuse existing responsive list parser for title, artist, album, thumbnail, duration.
	sr := parseResponsiveListItem(item)
	if t.VideoID == "" {
		t.VideoID = sr.ID
	}
	if !isYouTubeVideoID(t.VideoID) {
		return ytmTrackItem{}, false
	}
	t.Title = strings.TrimSpace(sr.Title)
	t.Artist = strings.TrimSpace(sr.Artist)
	t.Album = strings.TrimSpace(sr.Album)
	t.Thumbnail = strings.TrimSpace(sr.Thumbnail)
	t.Duration = sr.Duration
	if t.Title == "" {
		return ytmTrackItem{}, false
	}
	return t, true
}

func extractYtmPlaylistSummaries(root map[string]any) []ytmPlaylistSummary {
	var out []ytmPlaylistSummary
	seen := make(map[string]bool)
	var walk func(v any)
	walk = func(v any) {
		switch node := v.(type) {
		case map[string]any:
			if card, ok := node["musicTwoRowItemRenderer"].(map[string]any); ok {
				title := extractYtmRunsText(card["title"])
				var browseID string
				if nav, ok := card["navigationEndpoint"].(map[string]any); ok {
					if be, ok := nav["browseEndpoint"].(map[string]any); ok {
						browseID, _ = be["browseId"].(string)
					}
				}
				if title != "" && strings.HasPrefix(browseID, "VL") {
					plID := strings.TrimPrefix(browseID, "VL")
					if plID != "" && !seen[plID] {
						seen[plID] = true
						out = append(out, ytmPlaylistSummary{
							BrowseID:   browseID,
							PlaylistID: plID,
							Title:      title,
							Thumbnail:  extractNestedThumbnail(card),
						})
					}
				}
				return
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return out
}

func extractYtmArtists(root map[string]any) []ytmArtistSummary {
	var out []ytmArtistSummary
	seen := make(map[string]bool)
	var walk func(v any)
	walk = func(v any) {
		switch node := v.(type) {
		case map[string]any:
			if item, ok := node["musicResponsiveListItemRenderer"].(map[string]any); ok {
				var browseID string
				if nav, ok := item["navigationEndpoint"].(map[string]any); ok {
					if be, ok := nav["browseEndpoint"].(map[string]any); ok {
						browseID, _ = be["browseId"].(string)
					}
				}
				if strings.HasPrefix(browseID, "MPLAUC") || strings.HasPrefix(browseID, "UC") {
					cleanID := strings.TrimPrefix(browseID, "MPLA")
					if !seen[cleanID] {
						sr := parseResponsiveListItem(item)
						name := strings.TrimSpace(sr.Title)
						if name == "" {
							name = strings.TrimSpace(sr.Artist)
						}
						if name != "" {
							seen[cleanID] = true
							out = append(out, ytmArtistSummary{
								ArtistID:  cleanID,
								Name:      name,
								Thumbnail: sr.Thumbnail,
							})
						}
					}
				}
				return
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return out
}

func extractNestedThumbnail(m map[string]any) string {
	var best string
	var walk func(v any)
	walk = func(v any) {
		switch node := v.(type) {
		case map[string]any:
			if thumbs, ok := node["thumbnails"].([]any); ok && len(thumbs) > 0 {
				if last, ok := thumbs[len(thumbs)-1].(map[string]any); ok {
					if u, ok := last["url"].(string); ok && u != "" {
						best = u
					}
				}
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(m)
	return best
}

func extractContinuationToken(root map[string]any) string {
	var token string
	var walk func(v any)
	walk = func(v any) {
		if token != "" {
			return
		}
		switch node := v.(type) {
		case map[string]any:
			if nc, ok := node["nextContinuationData"].(map[string]any); ok {
				if c, ok := nc["continuation"].(string); ok && c != "" {
					token = c
					return
				}
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return token
}

var ytVideoIDRe = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)

func isYouTubeVideoID(id string) bool {
	return ytVideoIDRe.MatchString(strings.TrimSpace(id))
}

// --------------------------------------------------------------- Push Outbox

type ytmOutboxOp struct {
	ID       int64
	OpType   string
	Payload  string
	Attempts int
}

func enqueueYtmOutbox(opType string, payload map[string]any, dedupKey string, dedupWindow time.Duration) {
	if DB == nil || !isYtmSyncActive() {
		return
	}
	now := time.Now().UnixMilli()
	if dedupKey != "" && dedupWindow > 0 {
		cutoff := now - dedupWindow.Milliseconds()
		var existing int
		if err := DB.QueryRow("SELECT COUNT(*) FROM ytm_sync_outbox WHERE dedup_key = ? AND created_at >= ?", dedupKey, cutoff).Scan(&existing); err == nil && existing > 0 {
			return
		}
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return
	}
	_, _ = DB.Exec(`
		INSERT INTO ytm_sync_outbox (op_type, payload_json, dedup_key, attempts, next_retry_at, created_at)
		VALUES (?, ?, ?, 0, ?, ?)`,
		opType, string(raw), dedupKey, now, now,
	)
}

// EnqueueYtmLikePush queues a like/unlike push to YouTube Music for a valid videoId.
func EnqueueYtmLikePush(trackID string, liked bool) {
	if !isYouTubeVideoID(trackID) {
		return
	}
	op := "unlike"
	if liked {
		op = "like"
	}
	enqueueYtmOutbox(op, map[string]any{"video_id": trackID}, op+":"+trackID, 5*time.Second)
}

// EnqueueYtmPlaylistCreatePush queues creation of a new playlist on YouTube Music.
func EnqueueYtmPlaylistCreatePush(localPlaylistID, name, description string) {
	if localPlaylistID == "" || strings.TrimSpace(name) == "" {
		return
	}
	enqueueYtmOutbox("playlist_create", map[string]any{
		"local_id":    localPlaylistID,
		"name":        name,
		"description": description,
	}, "plcreate:"+localPlaylistID, time.Minute)
}

// EnqueueYtmPlaylistRenamePush queues renaming or editing description of a mapped YTM playlist.
func EnqueueYtmPlaylistRenamePush(localPlaylistID, name, description string) {
	if localPlaylistID == "" || (strings.TrimSpace(name) == "" && strings.TrimSpace(description) == "") {
		return
	}
	enqueueYtmOutbox("playlist_rename", map[string]any{
		"local_playlist_id": localPlaylistID,
		"name":              name,
		"description":       description,
	}, "plrename:"+localPlaylistID, 3*time.Second)
}

// EnqueueYtmPlaylistDeletePush queues deletion of a mapped YTM playlist.
func EnqueueYtmPlaylistDeletePush(localPlaylistID, ytmPlaylistID string) {
	if strings.TrimSpace(ytmPlaylistID) == "" {
		return
	}
	enqueueYtmOutbox("playlist_delete", map[string]any{
		"local_playlist_id": localPlaylistID,
		"ytm_id":            ytmPlaylistID,
	}, "pldelete:"+ytmPlaylistID, 10*time.Second)
}

// EnqueueYtmPlaylistTrackPush queues adding or removing a track on a mapped YTM playlist.
func EnqueueYtmPlaylistTrackPush(localPlaylistID, trackID string, add bool, setVideoID string) {
	if localPlaylistID == "" || !isYouTubeVideoID(trackID) {
		return
	}
	op := "playlist_remove"
	if add {
		op = "playlist_add"
	}
	enqueueYtmOutbox(op, map[string]any{
		"local_playlist_id": localPlaylistID,
		"video_id":          trackID,
		"set_video_id":      setVideoID,
	}, op+":"+localPlaylistID+":"+trackID, 5*time.Second)
}

// EnqueueYtmHistoryPush queues a playback tracking ping back to YouTube Music
// for tracks listened >= 30s (or >= 50%) and not skipped.
func EnqueueYtmHistoryPush(trackID string, positionMs, durationMs int64, completionRate float64, skipped bool, source string) {
	if !isYtmHistoryPushActive() {
		return
	}
	if skipped || source == "ytm_sync" || source == "ytm_takeout" || !isYouTubeVideoID(trackID) {
		return
	}
	if positionMs < 30000 && completionRate < 0.50 {
		return
	}
	enqueueYtmOutbox("history_push", map[string]any{
		"video_id":    trackID,
		"position_ms": positionMs,
		"duration_ms": durationMs,
	}, "hist:"+trackID, 60*time.Second)
}

// FlushYtmOutbox drains due outbound sync operations with exponential backoff.
func FlushYtmOutbox(ctx context.Context) (int, error) {
	if DB == nil {
		return 0, nil
	}
	creds, ok := loadYtmCredentials()
	if !ok || GetMusicConfig(cfgYtmAuthState) == "expired" {
		return 0, nil
	}
	now := time.Now().UnixMilli()
	rows, err := DB.Query(`
		SELECT id, op_type, payload_json, attempts
		FROM ytm_sync_outbox
		WHERE attempts < ? AND next_retry_at <= ?
		ORDER BY id ASC
		LIMIT 25`, ytmMaxOutboxAttempts, now)
	if err != nil {
		return 0, err
	}
	var ops []ytmOutboxOp
	for rows.Next() {
		var op ytmOutboxOp
		if err := rows.Scan(&op.ID, &op.OpType, &op.Payload, &op.Attempts); err == nil {
			ops = append(ops, op)
		}
	}
	rows.Close()

	pushed := 0
	for _, op := range ops {
		if err := ytmThrottleWait(ctx); err != nil {
			return pushed, err
		}
		if err := executeYtmOutboxOp(ctx, creds, op); err != nil {
			nextAttempt := op.Attempts + 1
			backoff := time.Duration(1<<min(nextAttempt, 6)) * 15 * time.Second
			nextRetry := time.Now().Add(backoff).UnixMilli()
			_, _ = DB.Exec("UPDATE ytm_sync_outbox SET attempts = ?, next_retry_at = ?, last_error = ? WHERE id = ?",
				nextAttempt, nextRetry, err.Error(), op.ID)
			if strings.Contains(err.Error(), "auth expired") {
				return pushed, err
			}
			continue
		}
		_, _ = DB.Exec("DELETE FROM ytm_sync_outbox WHERE id = ?", op.ID)
		pushed++
	}
	return pushed, nil
}

func hasPendingPlaylistCreate(localID string) bool {
	if DB == nil || localID == "" {
		return false
	}
	var count int
	_ = DB.QueryRow(
		"SELECT COUNT(*) FROM ytm_sync_outbox WHERE op_type = 'playlist_create' AND dedup_key = ? AND attempts < ?",
		"plcreate:"+localID, ytmMaxOutboxAttempts,
	).Scan(&count)
	return count > 0
}

func executeYtmOutboxOp(ctx context.Context, creds YtmCredentials, op ytmOutboxOp) error {
	var payload map[string]any
	if err := json.Unmarshal([]byte(op.Payload), &payload); err != nil {
		return nil // drop malformed payload
	}

	switch op.OpType {
	case "like":
		vid, _ := payload["video_id"].(string)
		_, err := ytmPostFn(ctx, "like/like", map[string]any{"target": map[string]any{"videoId": vid}}, &creds)
		return err

	case "unlike":
		vid, _ := payload["video_id"].(string)
		_, err := ytmPostFn(ctx, "like/removelike", map[string]any{"target": map[string]any{"videoId": vid}}, &creds)
		return err

	case "playlist_create":
		localID, _ := payload["local_id"].(string)
		name, _ := payload["name"].(string)
		desc, _ := payload["description"].(string)
		root, err := ytmPostFn(ctx, "playlist/create", map[string]any{
			"title":         name,
			"description":   desc,
			"privacyStatus": "PRIVATE",
		}, &creds)
		if err != nil {
			return err
		}
		if plID, _ := root["playlistId"].(string); plID != "" {
			_, _ = DB.Exec(`
				INSERT INTO ytm_sync_map (entity_type, local_id, ytm_id, last_synced_at)
				VALUES ('playlist', ?, ?, ?)
				ON CONFLICT(entity_type, local_id) DO UPDATE SET ytm_id = excluded.ytm_id, last_synced_at = excluded.last_synced_at`,
				localID, plID, time.Now().UnixMilli(),
			)
		}
		return nil

	case "playlist_rename":
		localPl, _ := payload["local_playlist_id"].(string)
		name, _ := payload["name"].(string)
		desc, _ := payload["description"].(string)
		var ytmPl string
		_ = DB.QueryRow("SELECT ytm_id FROM ytm_sync_map WHERE entity_type = 'playlist' AND local_id = ?", localPl).Scan(&ytmPl)
		if ytmPl == "" {
			if hasPendingPlaylistCreate(localPl) {
				return fmt.Errorf("waiting for playlist_create for %s", localPl)
			}
			return nil
		}
		var actions []map[string]any
		if strings.TrimSpace(name) != "" {
			actions = append(actions, map[string]any{
				"action":       "ACTION_SET_PLAYLIST_NAME",
				"playlistName": strings.TrimSpace(name),
			})
		}
		if strings.TrimSpace(desc) != "" {
			actions = append(actions, map[string]any{
				"action":              "ACTION_SET_PLAYLIST_DESCRIPTION",
				"playlistDescription": strings.TrimSpace(desc),
			})
		}
		if len(actions) == 0 {
			return nil
		}
		_, err := ytmPostFn(ctx, "browse/edit_playlist", map[string]any{
			"playlistId": ytmPl,
			"actions":    actions,
		}, &creds)
		return err

	case "playlist_delete":
		ytmPl, _ := payload["ytm_id"].(string)
		if strings.TrimSpace(ytmPl) == "" {
			return nil
		}
		_, err := ytmPostFn(ctx, "playlist/delete", map[string]any{
			"playlistId": ytmPl,
		}, &creds)
		return err

	case "playlist_add":
		localPl, _ := payload["local_playlist_id"].(string)
		vid, _ := payload["video_id"].(string)
		var ytmPl string
		_ = DB.QueryRow("SELECT ytm_id FROM ytm_sync_map WHERE entity_type = 'playlist' AND local_id = ?", localPl).Scan(&ytmPl)
		if ytmPl == "" {
			if hasPendingPlaylistCreate(localPl) {
				return fmt.Errorf("waiting for playlist_create for %s", localPl)
			}
			return nil // local-only playlist not mapped to YTM
		}
		root, err := ytmPostFn(ctx, "browse/edit_playlist", map[string]any{
			"playlistId": ytmPl,
			"actions": []map[string]any{
				{"action": "ACTION_ADD_VIDEO", "addedVideoId": vid},
			},
		}, &creds)
		if err != nil {
			return err
		}
		// Persist returned setVideoId so future removals can sync cleanly.
		if setID := extractAddedSetVideoID(root); setID != "" {
			_, _ = DB.Exec("UPDATE playlist_tracks SET ytm_set_video_id = ? WHERE playlist_id = ? AND track_id = ?", setID, localPl, vid)
		}
		return nil

	case "playlist_remove":
		localPl, _ := payload["local_playlist_id"].(string)
		vid, _ := payload["video_id"].(string)
		setID, _ := payload["set_video_id"].(string)
		var ytmPl string
		_ = DB.QueryRow("SELECT ytm_id FROM ytm_sync_map WHERE entity_type = 'playlist' AND local_id = ?", localPl).Scan(&ytmPl)
		if ytmPl == "" || setID == "" {
			return nil
		}
		_, err := ytmPostFn(ctx, "browse/edit_playlist", map[string]any{
			"playlistId": ytmPl,
			"actions": []map[string]any{
				{"action": "ACTION_REMOVE_VIDEO", "removedVideoId": vid, "setVideoId": setID},
			},
		}, &creds)
		return err

	case "history_push":
		vid, _ := payload["video_id"].(string)
		posMs := int64(0)
		if v, ok := payload["position_ms"].(float64); ok {
			posMs = int64(v)
		}
		return pushYtmPlaybackHistory(ctx, creds, vid, posMs)
	}
	return nil
}

func extractAddedSetVideoID(root map[string]any) string {
	if arr, ok := root["playlistEditResults"].([]any); ok {
		for _, item := range arr {
			if m, ok := item.(map[string]any); ok {
				if r, ok := m["playlistEditVideoAddedResultData"].(map[string]any); ok {
					if sid, _ := r["setVideoId"].(string); sid != "" {
						return sid
					}
				}
			}
		}
	}
	return ""
}

// pushYtmPlaybackHistory fetches an authenticated `/player` tracking URL and
// fires the `videostatsPlaybackUrl` ping (SimpMusic pattern) so the song appears
// reliably in YouTube Music's real listening history and mixes.
func pushYtmPlaybackHistory(ctx context.Context, creds YtmCredentials, videoID string, posMs int64) error {
	root, err := ytmPostFn(ctx, "player", map[string]any{"videoId": videoID}, &creds)
	if err != nil {
		return err
	}
	tracking, ok := root["playbackTracking"].(map[string]any)
	if !ok {
		return fmt.Errorf("missing playbackTracking for %s", videoID)
	}
	playbackURLObj, ok := tracking["videostatsPlaybackUrl"].(map[string]any)
	if !ok {
		return fmt.Errorf("missing videostatsPlaybackUrl for %s", videoID)
	}
	baseURL, _ := playbackURLObj["baseUrl"].(string)
	if baseURL == "" {
		return fmt.Errorf("empty videostatsPlaybackUrl for %s", videoID)
	}

	u, err := url.Parse(baseURL)
	if err != nil {
		return err
	}
	q := u.Query()
	q.Set("ver", "2")
	q.Set("cpn", generateCPN())
	sec := float64(max(posMs, 30000)) / 1000.0
	q.Set("cmt", fmt.Sprintf("%.1f", sec))
	q.Set("et", fmt.Sprintf("%.1f", sec))
	u.RawQuery = q.Encode()

	return ytmTrackingGetFn(ctx, u.String(), creds)
}

func sendYtmTrackingPing(ctx context.Context, targetURL string, creds YtmCredentials) error {
	u, err := url.Parse(targetURL)
	if err != nil || u.Scheme != "https" {
		return fmt.Errorf("invalid tracking url")
	}
	host := strings.ToLower(u.Hostname())
	if !strings.HasSuffix(host, ".youtube.com") && host != "youtube.com" {
		return fmt.Errorf("blocked non-youtube tracking host %q", host)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, targetURL, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:134.0) Gecko/20100101 Firefox/134.0")
	req.Header.Set("Origin", ytmOrigin)
	req.Header.Set("Referer", ytmOrigin+"/")
	req.Header.Set("Cookie", creds.Cookie)
	req.Header.Set("Authorization", buildSAPISIDHash(creds.SAPISID, ytmOrigin, time.Now()))
	req.Header.Set("X-Goog-AuthUser", creds.AuthUser)

	resp, err := innerTubeHTTPClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	if resp.StatusCode >= 400 {
		return fmt.Errorf("tracking ping returned HTTP %d", resp.StatusCode)
	}
	return nil
}

func generateCPN() string {
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
	buf := make([]byte, 16)
	_, _ = rand.Read(buf)
	for i := range buf {
		buf[i] = alphabet[int(buf[i])%len(alphabet)]
	}
	return string(buf)
}

// ------------------------------------------------------------- HTTP Handlers

// HandleYtmStatus serves GET /api/v1/music/ytm/status (masked, never leaks cookies).
func HandleYtmStatus(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	_ = json.NewEncoder(w).Encode(getYtmSyncStatus())
}

// HandleYtmArtists serves GET /api/v1/music/ytm/artists from ytm_library_artists.
func HandleYtmArtists(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	type artistRow struct {
		ArtistID     string `json:"artist_id"`
		Name         string `json:"name"`
		ThumbnailURL string `json:"thumbnail_url"`
		Subscribers  string `json:"subscribers"`
		SyncedAt     int64  `json:"synced_at"`
	}
	out := make([]artistRow, 0)
	if DB != nil {
		rows, err := DB.Query("SELECT artist_id, name, COALESCE(thumbnail_url, ''), COALESCE(subscribers, ''), synced_at FROM ytm_library_artists ORDER BY LOWER(name) ASC")
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var a artistRow
				if rows.Scan(&a.ArtistID, &a.Name, &a.ThumbnailURL, &a.Subscribers, &a.SyncedAt) == nil {
					out = append(out, a)
				}
			}
		}
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"artists": out})
}

func writeYtmJSONError(w http.ResponseWriter, status int, msg, code string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	payload := map[string]any{"error": msg}
	if code != "" {
		payload["code"] = code
	}
	_ = json.NewEncoder(w).Encode(payload)
}

// HandleYtmConnect serves POST /api/v1/music/ytm/connect.
func HandleYtmConnect(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	var req struct {
		Cookies            string `json:"cookies"`
		AuthUser           string `json:"auth_user,omitempty"`
		SyncEnabled        *bool  `json:"sync_enabled,omitempty"`
		HistoryPushEnabled *bool  `json:"history_push_enabled,omitempty"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 128*1024)).Decode(&req); err != nil {
		writeYtmJSONError(w, http.StatusBadRequest, "invalid json payload", "")
		return
	}

	cookieHeader, parsedAuthUser, err := parseYtmCookieInput(req.Cookies)
	if err != nil {
		writeYtmJSONError(w, http.StatusBadRequest, err.Error(), "ytm_cookie_invalid")
		return
	}
	if strings.TrimSpace(req.AuthUser) != "" {
		parsedAuthUser = strings.TrimSpace(req.AuthUser)
	}

	creds := YtmCredentials{
		Cookie:   cookieHeader,
		SAPISID:  extractSAPISID(cookieHeader),
		AuthUser: parsedAuthUser,
	}

	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()

	label, err := verifyYtmAccount(ctx, creds)
	if err != nil {
		// Return 422 (not 401) so clients never mistake Google cookie rejection
		// for an expired LifeOS JWT session and consume the LifeOS refresh token.
		w.Header().Set("X-Auth-Scope", "upstream")
		writeYtmJSONError(w, http.StatusUnprocessableEntity, err.Error(), "ytm_auth_invalid")
		return
	}

	if err := saveYtmCredentials(cookieHeader, parsedAuthUser, label); err != nil {
		writeYtmJSONError(w, http.StatusInternalServerError, "failed to persist credentials", "")
		return
	}
	if req.SyncEnabled != nil {
		_ = SetMusicConfig(cfgYtmSyncEnabled, strconv.FormatBool(*req.SyncEnabled))
	}
	if req.HistoryPushEnabled != nil {
		_ = SetMusicConfig(cfgYtmHistoryPushEnabled, strconv.FormatBool(*req.HistoryPushEnabled))
	}
	// Reset stale outbox rows on reconnect so queued edits retry immediately.
	if DB != nil {
		now := time.Now().UnixMilli()
		_, _ = DB.Exec("UPDATE ytm_sync_outbox SET attempts = 0, next_retry_at = ?", now)
	}
	invalidateYtmHomeCache()

	_ = json.NewEncoder(w).Encode(getYtmSyncStatus())
}

// HandleYtmDisconnect serves POST /api/v1/music/ytm/disconnect.
func HandleYtmDisconnect(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	clearYtmCredentials()
	invalidateYtmHomeCache()
	_ = json.NewEncoder(w).Encode(getYtmSyncStatus())
}

// HandleYtmSaveSettings serves POST /api/v1/music/ytm/settings.
func HandleYtmSaveSettings(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	var req struct {
		SyncEnabled        *bool `json:"sync_enabled,omitempty"`
		HistoryPushEnabled *bool `json:"history_push_enabled,omitempty"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeYtmJSONError(w, http.StatusBadRequest, "invalid json", "")
		return
	}
	if req.SyncEnabled != nil {
		_ = SetMusicConfig(cfgYtmSyncEnabled, strconv.FormatBool(*req.SyncEnabled))
	}
	if req.HistoryPushEnabled != nil {
		_ = SetMusicConfig(cfgYtmHistoryPushEnabled, strconv.FormatBool(*req.HistoryPushEnabled))
	}
	_ = json.NewEncoder(w).Encode(getYtmSyncStatus())
}

// HandleYtmSyncNow serves POST /api/v1/music/ytm/sync.
func HandleYtmSyncNow(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
	defer cancel()

	stats, err := RunYtmFullSync(ctx)
	if err != nil {
		code := http.StatusBadGateway
		errCode := ""
		if strings.Contains(err.Error(), "not connected") {
			code = http.StatusBadRequest
		} else if strings.Contains(err.Error(), "already in progress") {
			code = http.StatusConflict
		} else if strings.Contains(err.Error(), "auth expired") {
			code = http.StatusUnprocessableEntity
			errCode = "ytm_auth_invalid"
			w.Header().Set("X-Auth-Scope", "upstream")
		}
		w.WriteHeader(code)
		resp := map[string]any{
			"error":  err.Error(),
			"status": getYtmSyncStatus(),
		}
		if errCode != "" {
			resp["code"] = errCode
		}
		_ = json.NewEncoder(w).Encode(resp)
		return
	}
	_ = json.NewEncoder(w).Encode(map[string]any{
		"stats":  stats,
		"status": getYtmSyncStatus(),
	})
}

// HandleYtmImportTakeout serves POST /api/v1/music/ytm/import-takeout for one-time
// bulk import of Google Takeout `watch-history.json` entries (stream-decoded, up to 64 MB).
func HandleYtmImportTakeout(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	if DB == nil {
		http.Error(w, `{"error":"database unavailable"}`, http.StatusServiceUnavailable)
		return
	}

	type takeoutItem struct {
		Header    string `json:"header"`
		Title     string `json:"title"`
		TitleURL  string `json:"titleUrl"`
		Time      string `json:"time"`
		Subtitles []struct {
			Name string `json:"name"`
		} `json:"subtitles"`
	}

	imported := 0
	skipped := 0
	now := time.Now().UnixMilli()

	processEntry := func(e takeoutItem) {
		// Only import YouTube Music entries when header is present.
		if e.Header != "" && !strings.EqualFold(strings.TrimSpace(e.Header), "YouTube Music") {
			skipped++
			return
		}
		u, err := url.Parse(strings.TrimSpace(e.TitleURL))
		if err != nil {
			skipped++
			return
		}
		vid := strings.TrimSpace(u.Query().Get("v"))
		if !isYouTubeVideoID(vid) {
			skipped++
			return
		}
		title := strings.TrimSpace(strings.TrimPrefix(e.Title, "Watched "))
		if title == "" {
			skipped++
			return
		}
		artist := ""
		if len(e.Subtitles) > 0 {
			artist = cleanArtistToken(e.Subtitles[0].Name)
		}
		playedAt := now
		if ts, err := time.Parse(time.RFC3339Nano, strings.TrimSpace(e.Time)); err == nil {
			playedAt = ts.UnixMilli()
		}

		upsertSyncedTrackMetadata(ytmTrackItem{
			VideoID: vid,
			Title:   title,
			Artist:  artist,
		}, now)

		sum := sha1.Sum([]byte(vid + ":" + strconv.FormatInt(playedAt/60000, 10)))
		lhID := "ytm-to-" + hex.EncodeToString(sum[:8])
		res, err := DB.Exec(`
			INSERT OR IGNORE INTO listening_history (id, track_id, played_at, position_ms, duration_ms, completion_rate, skipped, source)
			VALUES (?, ?, ?, 180000, 180000, 1.0, 0, 'ytm_takeout')`,
			lhID, vid, playedAt,
		)
		if err == nil {
			if aff, _ := res.RowsAffected(); aff > 0 {
				imported++
			}
		}
	}

	br := bufio.NewReader(io.LimitReader(r.Body, 64*1024*1024))
	var first byte
	for {
		b, err := br.Peek(1)
		if err != nil {
			http.Error(w, `{"error":"invalid Google Takeout watch-history.json format"}`, http.StatusBadRequest)
			return
		}
		if len(bytes.TrimSpace(b)) == 0 {
			_, _ = br.ReadByte()
			continue
		}
		first = b[0]
		break
	}

	dec := json.NewDecoder(br)
	if first == '[' {
		if _, err := dec.Token(); err != nil {
			http.Error(w, `{"error":"invalid Google Takeout watch-history.json format"}`, http.StatusBadRequest)
			return
		}
		for dec.More() {
			var e takeoutItem
			if err := dec.Decode(&e); err != nil {
				http.Error(w, `{"error":"invalid Google Takeout watch-history.json format"}`, http.StatusBadRequest)
				return
			}
			processEntry(e)
		}
		if _, err := dec.Token(); err != nil {
			http.Error(w, `{"error":"invalid Google Takeout watch-history.json format"}`, http.StatusBadRequest)
			return
		}
	} else if first == '{' {
		var wrapper struct {
			Entries []takeoutItem `json:"entries"`
		}
		if err := dec.Decode(&wrapper); err != nil {
			http.Error(w, `{"error":"invalid Google Takeout watch-history.json format"}`, http.StatusBadRequest)
			return
		}
		for _, e := range wrapper.Entries {
			processEntry(e)
		}
	} else {
		http.Error(w, `{"error":"invalid Google Takeout watch-history.json format"}`, http.StatusBadRequest)
		return
	}

	_ = json.NewEncoder(w).Encode(map[string]any{
		"status":   "ok",
		"imported": imported,
		"skipped":  skipped,
	})
}

// YtmHomeShelf represents one personalized recommendation shelf from YouTube Music FEmusic_home.
type YtmHomeShelf struct {
	Title  string  `json:"title"`
	Tracks []Track `json:"tracks"`
}

var (
	ytmHomeCacheMu      sync.RWMutex
	ytmHomeCacheShelves []YtmHomeShelf
	ytmHomeCacheAt      time.Time
	ytmHomeCacheTTL     = 15 * time.Minute
)

func invalidateYtmHomeCache() {
	ytmHomeCacheMu.Lock()
	ytmHomeCacheShelves = nil
	ytmHomeCacheAt = time.Time{}
	ytmHomeCacheMu.Unlock()
}

func parseTwoRowVideoTrack(card map[string]any) (Track, bool) {
	nav, ok := card["navigationEndpoint"].(map[string]any)
	if !ok {
		return Track{}, false
	}
	we, ok := nav["watchEndpoint"].(map[string]any)
	if !ok {
		return Track{}, false
	}
	vid, _ := we["videoId"].(string)
	if !isYouTubeVideoID(vid) {
		return Track{}, false
	}
	title := strings.TrimSpace(extractYtmRunsText(card["title"]))
	if title == "" {
		return Track{}, false
	}
	subtitle := strings.TrimSpace(extractYtmRunsText(card["subtitle"]))
	artist := ""
	if subtitle != "" {
		parts := strings.Split(subtitle, " • ")
		for _, p := range parts {
			cand := cleanArtistToken(p)
			if cand != "" && !strings.Contains(strings.ToLower(cand), "view") && !strings.Contains(strings.ToLower(cand), "play") {
				artist = cand
				break
			}
		}
		if artist == "" {
			artist = cleanArtistToken(parts[0])
		}
	}
	thumb := extractNestedThumbnail(card)
	if thumb == "" {
		thumb = "https://i.ytimg.com/vi/" + vid + "/hqdefault.jpg"
	}
	return Track{
		ID:           vid,
		Title:        title,
		Artist:       artist,
		Thumbnail:    thumb,
		ThumbnailURL: thumb,
	}, true
}

func extractYtmHomeShelves(root map[string]any) []YtmHomeShelf {
	var shelves []YtmHomeShelf
	var walk func(v any)
	walk = func(v any) {
		switch node := v.(type) {
		case map[string]any:
			var shelfTitle string
			var contents []any
			if cs, ok := node["musicCarouselShelfRenderer"].(map[string]any); ok {
				if hdr, ok := cs["header"].(map[string]any); ok {
					if bh, ok := hdr["musicCarouselShelfBasicHeaderRenderer"].(map[string]any); ok {
						shelfTitle = strings.TrimSpace(extractYtmRunsText(bh["title"]))
					}
				}
				contents, _ = cs["contents"].([]any)
			} else if ms, ok := node["musicShelfRenderer"].(map[string]any); ok {
				shelfTitle = strings.TrimSpace(extractYtmRunsText(ms["title"]))
				contents, _ = ms["contents"].([]any)
			}
			if len(contents) > 0 {
				var tracks []Track
				seen := make(map[string]bool)
				for _, c := range contents {
					cm, ok := c.(map[string]any)
					if !ok {
						continue
					}
					if li, ok := cm["musicResponsiveListItemRenderer"].(map[string]any); ok {
						if tr, ok := parseYtmResponsiveTrack(li); ok && !seen[tr.VideoID] {
							seen[tr.VideoID] = true
							thumb := tr.Thumbnail
							if thumb == "" {
								thumb = "https://i.ytimg.com/vi/" + tr.VideoID + "/hqdefault.jpg"
							}
							tracks = append(tracks, Track{
								ID:           tr.VideoID,
								Title:        tr.Title,
								Artist:       tr.Artist,
								Album:        tr.Album,
								Duration:     tr.Duration,
								Thumbnail:    thumb,
								ThumbnailURL: thumb,
							})
						}
					} else if card, ok := cm["musicTwoRowItemRenderer"].(map[string]any); ok {
						if tr, ok := parseTwoRowVideoTrack(card); ok && !seen[tr.ID] {
							seen[tr.ID] = true
							tracks = append(tracks, tr)
						}
					}
				}
				if len(tracks) > 0 {
					if shelfTitle == "" {
						shelfTitle = "Recommended for you"
					}
					shelves = append(shelves, YtmHomeShelf{
						Title:  shelfTitle,
						Tracks: tracks,
					})
				}
				return
			}
			for _, child := range node {
				walk(child)
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return shelves
}

// HandleYtmHome returns personalized YouTube Music home shelves from FEmusic_home
// using the user's connected Google session (cached 15 minutes).
func HandleYtmHome(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	creds, ok := loadYtmCredentials()
	if !ok {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"authenticated": false,
			"shelves":       []YtmHomeShelf{},
		})
		return
	}

	forceRefresh := r.URL.Query().Get("refresh") == "1"
	if !forceRefresh {
		ytmHomeCacheMu.RLock()
		fresh := len(ytmHomeCacheShelves) > 0 && time.Since(ytmHomeCacheAt) < ytmHomeCacheTTL
		cached := ytmHomeCacheShelves
		ytmHomeCacheMu.RUnlock()
		if fresh {
			_ = json.NewEncoder(w).Encode(map[string]any{
				"authenticated": true,
				"shelves":       cached,
			})
			return
		}
	}

	if err := ytmThrottleWait(r.Context()); err != nil {
		http.Error(w, `{"error":"request cancelled"}`, http.StatusRequestTimeout)
		return
	}
	root, err := ytmPostFn(r.Context(), "browse", map[string]any{"browseId": "FEmusic_home"}, &creds)
	if err != nil {
		log.Printf("music ytm home fetch failed: %v", err)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"authenticated": true,
			"error":         err.Error(),
			"shelves":       []YtmHomeShelf{},
		})
		return
	}

	shelves := extractYtmHomeShelves(root)
	if shelves == nil {
		shelves = []YtmHomeShelf{}
	}
	ytmHomeCacheMu.Lock()
	ytmHomeCacheShelves = shelves
	ytmHomeCacheAt = time.Now()
	ytmHomeCacheMu.Unlock()

	_ = json.NewEncoder(w).Encode(map[string]any{
		"authenticated": true,
		"shelves":       shelves,
	})
}

