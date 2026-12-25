package music

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"lifeos/host-daemon/internal/bus"
	"lifeos/host-daemon/internal/points"
)

var (
	runningDownloadsMu sync.Mutex
	runningDownloads   = make(map[string]context.CancelFunc)

	queuedUsersMu sync.Mutex
	queuedUsers   = make(map[string]string)

	queueNotify    = make(chan struct{}, 1)
	workerStopChan chan struct{}
	workerOnce     sync.Once
)

func getCacheDir() string {
	base := DataDir
	if base == "" {
		base = "./data"
	}
	return filepath.Join(base, "music_cache")
}

func getLibraryDir() string {
	base := DataDir
	if base == "" {
		base = "./data"
	}
	return filepath.Join(base, "media", "music")
}

func notifyQueue() {
	select {
	case queueNotify <- struct{}{}:
	default:
	}
}

// StartQueueWorker launches the background download worker loop if not already running.
func StartQueueWorker() {
	workerOnce.Do(func() {
		workerStopChan = make(chan struct{})
		if DB != nil {
			// Reset any downloads left hanging in "downloading" from a previous daemon run.
			_, _ = DB.Exec("UPDATE download_queue SET status = 'pending' WHERE status = 'downloading'")
		}
		go queueWorkerLoop()
	})
}

// StopQueueWorker stops the background worker (used primarily in tests).
func StopQueueWorker() {
	if workerStopChan != nil {
		select {
		case <-workerStopChan:
		default:
			close(workerStopChan)
		}
	}
}

// EnqueueDownload registers a track into the download_queue table and notifies the worker.
func EnqueueDownload(videoID string, thumbnail string, priority int, user string, qualityMode ...string) (string, error) {
	if DB == nil {
		return "", fmt.Errorf("database not initialized")
	}

	rawURL := strings.TrimSpace(videoID)
	if !strings.HasPrefix(rawURL, "http://") && !strings.HasPrefix(rawURL, "https://") {
		rawURL = "https://www.youtube.com/watch?v=" + rawURL
	}

	qMode := "best"
	if len(qualityMode) > 0 && strings.TrimSpace(qualityMode[0]) != "" {
		qMode = strings.TrimSpace(qualityMode[0])
	}

	id := "dl-" + strconv.FormatInt(time.Now().UnixNano(), 36)
	now := time.Now().UnixMilli()

	_, err := DB.Exec(`INSERT INTO download_queue (id, track_id, url, status, priority, wifi_only, charging_only, quality_mode, stage, created_at)
		VALUES (?, ?, ?, 'pending', ?, 0, 0, ?, 'pending', ?)`,
		id, videoID, rawURL, priority, qMode, now)
	if err != nil {
		return "", fmt.Errorf("enqueue failed: %w", err)
	}

	if user != "" {
		queuedUsersMu.Lock()
		queuedUsers[id] = user
		queuedUsersMu.Unlock()
	}

	notifyQueue()
	return id, nil
}

// CancelDownload cancels a pending or currently active download.
func CancelDownload(id string) error {
	if DB == nil {
		return fmt.Errorf("database not initialized")
	}

	runningDownloadsMu.Lock()
	cancel, running := runningDownloads[id]
	runningDownloadsMu.Unlock()

	if running && cancel != nil {
		cancel()
	}

	now := time.Now().UnixMilli()
	_, err := DB.Exec("UPDATE download_queue SET status = 'cancelled', stage = 'cancelled', completed_at = ?, error_message = 'Cancelled by user' WHERE id = ?", now, id)
	return err
}

func queueWorkerLoop() {
	for {
		select {
		case <-workerStopChan:
			return
		case <-queueNotify:
		case <-time.After(5 * time.Second):
		}

		for {
			if DB == nil {
				break
			}
			worked, _ := processNextDownload(context.Background())
			if !worked {
				break
			}
		}
	}
}

// processNextDownload selects and executes the next pending download item with multi-source waterfall resolution.
func processNextDownload(baseCtx context.Context) (bool, error) {
	if DB == nil {
		return false, nil
	}

	var id, trackID, rawURL, qualityMode string
	var priority int
	err := DB.QueryRow(`
		SELECT id, track_id, url, priority, COALESCE(quality_mode, 'best') FROM download_queue
		WHERE status = 'pending'
		ORDER BY priority DESC, created_at ASC
		LIMIT 1
	`).Scan(&id, &trackID, &rawURL, &priority, &qualityMode)

	if err == sql.ErrNoRows {
		return false, nil
	}
	if err != nil {
		return false, err
	}

	now := time.Now().UnixMilli()
	res, err := DB.Exec("UPDATE download_queue SET status = 'downloading', stage = 'resolving', started_at = ? WHERE id = ? AND status = 'pending'", now, id)
	if err != nil {
		return false, err
	}
	rowsAffected, _ := res.RowsAffected()
	if rowsAffected == 0 {
		return true, nil // Picked up by another worker or cancelled
	}

	// Prepare execution context with timeout and cancellation handle
	ctx, cancel := context.WithTimeout(baseCtx, defaultDownloadTimeout)
	defer cancel()

	runningDownloadsMu.Lock()
	runningDownloads[id] = cancel
	runningDownloadsMu.Unlock()

	defer func() {
		runningDownloadsMu.Lock()
		delete(runningDownloads, id)
		runningDownloadsMu.Unlock()
	}()

	// Ensure target directory exists
	outDir := getLibraryDir()
	if mkErr := os.MkdirAll(outDir, 0755); mkErr != nil {
		log.Printf("music download %s: mkdir failed: %v", trackID, mkErr)
	}

	// Phase 1: Metadata Enrichment
	var knownTitle, knownArtist string
	_ = DB.QueryRow("SELECT title, artist FROM music_tracks WHERE id = ?", trackID).Scan(&knownTitle, &knownArtist)
	enriched := EnrichMetadata(ctx, knownTitle, knownArtist)

	// Phase 2: Multi-Source Waterfall Discovery
	source := ResolveWaterfall(ctx, enriched, rawURL, qualityMode)
	log.Printf("music download %s: waterfall resolved tier=%s, format=%s, lossless=%v", trackID, source.Tier, source.Format, source.IsLossless)

	// Phase 3: Extraction
	_, _ = DB.Exec("UPDATE download_queue SET stage = 'downloading' WHERE id = ?", id)

	var audioFormatArgs []string
	if source.IsLossless || qualityMode == "best" {
		audioFormatArgs = []string{"-x", "--audio-format", "flac", "--audio-quality", "0"}
	} else {
		// Native container copy to prevent lossy re-encoding quality degradation
		audioFormatArgs = []string{"-f", "bestaudio/best", "-x", "--audio-format", "copy"}
	}

	args := []string{
		"--js-runtimes", jsRuntimesArg(),
		"--no-warnings",
		"--no-check-certificates",
		"--match-filter", "!is_live & !is_live_stream & !live_status & duration <= 1800",
		"--max-filesize", "150M",
		"--no-live-chat",
	}
	args = append(args, audioFormatArgs...)
	args = append(args,
		"--embed-metadata", "--embed-thumbnail", "--add-metadata",
		"--parse-metadata", "title:%(title)s",
		"--print", "after_move:filepath",
		"--print", "after_move:title",
		"--print", "after_move:artist",
		"--print", "after_move:album",
		"--print", "after_move:duration",
		"--print", "after_move:uploader",
		"--print", "after_move:thumbnail",
		"-o", filepath.Join(outDir, "%(artist,uploader)s", "%(title)s [%(id)s].%(ext)s"),
		source.ResolvedURL,
	)

	out, err := ExecYtDlp(ctx, "download", trackID, args)
	completedAt := time.Now().UnixMilli()

	if errors.Is(ctx.Err(), context.Canceled) {
		log.Printf("music download %s: cancelled", trackID)
		_, _ = DB.Exec("UPDATE download_queue SET status = 'cancelled', stage = 'cancelled', completed_at = ?, error_message = 'Download cancelled' WHERE id = ?", completedAt, id)
		return true, nil
	}

	if err != nil {
		errMsg := err.Error()
		log.Printf("music download %s failed: %s", trackID, errMsg)
		_, _ = DB.Exec("UPDATE download_queue SET status = 'failed', stage = 'failed', completed_at = ?, error_message = ? WHERE id = ?", completedAt, errMsg, id)
		return true, err
	}

	lines := strings.Split(strings.TrimSpace(string(out)), "\n")
	if len(lines) < 6 || lines[0] == "" {
		errMsg := fmt.Sprintf("unexpected yt-dlp output format (%d lines)", len(lines))
		log.Printf("music download %s: %s", trackID, errMsg)
		_, _ = DB.Exec("UPDATE download_queue SET status = 'failed', stage = 'failed', completed_at = ?, error_message = ? WHERE id = ?", completedAt, errMsg, id)
		return true, fmt.Errorf("%s", errMsg)
	}

	// Phase 4: Full Metadata & Asset Injection
	_, _ = DB.Exec("UPDATE download_queue SET stage = 'tagging' WHERE id = ?", id)

	clean := func(s string) string {
		s = strings.TrimSpace(s)
		if s == "NA" {
			return ""
		}
		return s
	}

	savedPath := clean(lines[0])
	title := clean(lines[1])
	if enriched.Title != "" {
		title = enriched.Title
	}
	artist := clean(lines[2])
	if enriched.Artist != "" {
		artist = enriched.Artist
	}
	album := clean(lines[3])
	if enriched.Album != "" {
		album = enriched.Album
	}
	duration := 0.0
	if d, parseErr := strconv.ParseFloat(strings.TrimSpace(lines[4]), 64); parseErr == nil {
		duration = d
	}
	uploader := clean(lines[5])
	if artist == "" {
		artist = uploader
	}
	if enriched.CoverArtURL == "" && (title != "" || artist != "") {
		postEnrich := EnrichMetadata(ctx, title, artist)
		if postEnrich.CoverArtURL != "" {
			enriched.CoverArtURL = postEnrich.CoverArtURL
		}
		if enriched.Album == "" && postEnrich.Album != "" {
			album = postEnrich.Album
		}
		if enriched.Genre == "" && postEnrich.Genre != "" {
			enriched.Genre = postEnrich.Genre
		}
	}

	thumb := ""
	if enriched.CoverArtURL != "" {
		thumb = upgradeThumbnailQuality(enriched.CoverArtURL)
	} else if len(lines) >= 7 {
		thumb = upgradeThumbnailQuality(clean(lines[6]))
	}
	if thumb == "" {
		thumb = "https://i.ytimg.com/vi/" + trackID + "/maxresdefault.jpg"
	}

	// Update music_tracks table with canonical thumbnail and metadata
	_, dbErr := DB.Exec(`INSERT INTO music_tracks (id, title, artist, album, album_artist, genre, year, file_path, duration, thumbnail, thumbnail_url)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(id) DO UPDATE SET title=excluded.title, artist=excluded.artist,
		album=excluded.album, album_artist=excluded.album_artist, genre=excluded.genre,
		year=excluded.year, file_path=excluded.file_path, duration=excluded.duration,
		thumbnail=excluded.thumbnail, thumbnail_url=excluded.thumbnail_url`,
		trackID, title, artist, album, enriched.AlbumArtist, enriched.Genre, enriched.Year, savedPath, duration, thumb, thumb)
	if dbErr != nil {
		log.Printf("music download %s: db insert failed: %v", trackID, dbErr)
		_, _ = DB.Exec("UPDATE download_queue SET status = 'failed', stage = 'failed', completed_at = ?, error_message = ? WHERE id = ?", completedAt, dbErr.Error(), id)
		return true, dbErr
	}

	// Update queue status to completed
	_, _ = DB.Exec("UPDATE download_queue SET status = 'completed', stage = 'completed', completed_at = ?, destination_path = ? WHERE id = ?", completedAt, savedPath, id)

	queuedUsersMu.Lock()
	user := queuedUsers[id]
	delete(queuedUsers, id)
	queuedUsersMu.Unlock()

	if user != "" {
		points.AddPointsWithEvent(user, 5, "Music: Track Downloaded: "+title)
	}

	bus.Publish(bus.Event{
		Topic:  "music:downloaded",
		UserID: user,
		Payload: map[string]any{
			"track_id":  trackID,
			"title":     title,
			"artist":    artist,
			"album":     album,
			"duration":  duration,
			"file_path": savedPath,
		},
	})

	log.Printf("music download done: %s - %s -> %s", artist, title, savedPath)
	EnqueueTrackAnalysis(trackID, savedPath)
	return true, nil
}
