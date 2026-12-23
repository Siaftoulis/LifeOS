package music

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// This file re-checks tracks that are already in the database with the same
// title/artist matching used for new downloads. A public database answer may
// change a track only when it is the same song. A third-party cover that could
// not be confirmed is replaced with the track's own YouTube thumbnail, which
// always shows the right video.
//
// Nothing correct is thrown away: fields without a confirmed answer keep their
// value, and a wrong cover falls back to the track's own picture.

const (
	// metadataRepairVersion marks the matching rules. Raising it makes the
	// daemon scan the library once more on the next start.
	metadataRepairVersion = "matching-2026-12"

	metadataRepairWorkers = 3
	metadataRepairStartup = 15 * time.Second
	metadataRepairMaxList = 200
)

// RepairOptions controls one library scan.
type RepairOptions struct {
	// DryRun reports the changes and writes nothing.
	DryRun bool
	// Limit caps how many tracks are scanned. 0 means all.
	Limit int
}

// RepairChange is the before and after of one track.
type RepairChange struct {
	ID       string        `json:"id"`
	Before   metadataRow   `json:"before"`
	After    metadataRow   `json:"after"`
	Reasons  []string      `json:"reasons"`
	Matched  bool          `json:"matched"`
	Metadata EnrichedMetaS `json:"metadata,omitempty"`
}

// EnrichedMetaS is the JSON view of the database answer used for a change.
type EnrichedMetaS struct {
	Title  string `json:"title"`
	Artist string `json:"artist"`
	Album  string `json:"album"`
	Genre  string `json:"genre"`
	Year   int    `json:"year"`
	Cover  string `json:"cover_art_url"`
}

// RepairResult is the answer of one scan.
type RepairResult struct {
	Version   string         `json:"version"`
	DryRun    bool           `json:"dry_run"`
	Scanned   int            `json:"scanned"`
	Changed   int            `json:"changed"`
	Matched   int            `json:"matched"`
	Covers    int            `json:"covers_reset"`
	Failed    int            `json:"failed"`
	StartedAt int64          `json:"started_at"`
	EndedAt   int64          `json:"ended_at"`
	Error     string         `json:"error,omitempty"`
	Changes   []RepairChange `json:"changes"`
}

type metadataRow struct {
	ID           string `json:"id"`
	Title        string `json:"title"`
	Artist       string `json:"artist"`
	Album        string `json:"album"`
	AlbumArtist  string `json:"album_artist"`
	Genre        string `json:"genre"`
	Year         int    `json:"year"`
	Thumbnail    string `json:"thumbnail"`
}

type metadataPlan struct {
	Row     metadataRow
	Matched bool
	Reasons []string
}

var (
	repairRunMu     sync.Mutex
	repairStateMu   sync.Mutex
	repairLastRun   *RepairResult
)

// StartMetadataRepairWorker scans the library once per version marker, in the
// background, so old wrong tags heal after a deploy without blocking startup.
func StartMetadataRepairWorker() {
	go func() {
		select {
		case <-time.After(metadataRepairStartup):
		}
		if DB == nil {
			return
		}
		if err := ensureRepairTable(); err != nil {
			log.Printf("music metadata repair: table: %v", err)
			return
		}
		if metadataRepairDone() {
			return
		}
		log.Printf("music metadata repair: starting automatic scan (%s)", metadataRepairVersion)
		res, err := RunMetadataRepair(context.Background(), RepairOptions{})
		if err != nil {
			log.Printf("music metadata repair failed: %v", err)
			return
		}
		log.Printf("music metadata repair: scanned=%d changed=%d covers_reset=%d failed=%d",
			res.Scanned, res.Changed, res.Covers, res.Failed)
	}()
}

func ensureRepairTable() error {
	if DB == nil {
		return nil
	}
	_, err := DB.Exec(`CREATE TABLE IF NOT EXISTS music_metadata_repair (
		id INTEGER PRIMARY KEY CHECK (id = 1),
		version TEXT NOT NULL,
		scanned INTEGER NOT NULL DEFAULT 0,
		changed INTEGER NOT NULL DEFAULT 0,
		ran_at INTEGER NOT NULL
	)`)
	return err
}

func metadataRepairDone() bool {
	if DB == nil {
		return true
	}
	var version string
	if err := DB.QueryRow("SELECT version FROM music_metadata_repair WHERE id = 1").Scan(&version); err != nil {
		return false
	}
	return version == metadataRepairVersion
}

func markMetadataRepairDone(res RepairResult) {
	if DB == nil {
		return
	}
	_, err := DB.Exec(`INSERT INTO music_metadata_repair (id, version, scanned, changed, ran_at)
		VALUES (1, ?, ?, ?, ?)
		ON CONFLICT(id) DO UPDATE SET version=excluded.version, scanned=excluded.scanned,
		changed=excluded.changed, ran_at=excluded.ran_at`,
		metadataRepairVersion, res.Scanned, res.Changed, res.EndedAt)
	if err != nil {
		log.Printf("music metadata repair: save state: %v", err)
	}
}

// RunMetadataRepair re-checks every stored track against the public metadata
// databases. Each track is handled once and its result is written in one row
// update, so a scan stopped halfway still leaves complete values.
func RunMetadataRepair(ctx context.Context, opts RepairOptions) (RepairResult, error) {
	res := RepairResult{
		Version:   metadataRepairVersion,
		DryRun:    opts.DryRun,
		StartedAt: time.Now().UnixMilli(),
		Changes:   []RepairChange{},
	}
	if DB == nil {
		return res, nil
	}
	if err := ensureRepairTable(); err != nil {
		return res, err
	}

	repairRunMu.Lock()
	defer repairRunMu.Unlock()

	rows, err := DB.Query(`SELECT id, COALESCE(title, ''), COALESCE(artist, ''), COALESCE(album, ''),
		COALESCE(album_artist, ''), COALESCE(genre, ''), COALESCE(year, 0),
		COALESCE(NULLIF(thumbnail, ''), thumbnail_url, '')
		FROM music_tracks ORDER BY artist, title`)
	if err != nil {
		return res, err
	}
	var tracks []metadataRow
	for rows.Next() {
		var t metadataRow
		if err := rows.Scan(&t.ID, &t.Title, &t.Artist, &t.Album, &t.AlbumArtist, &t.Genre, &t.Year, &t.Thumbnail); err != nil {
			continue
		}
		tracks = append(tracks, t)
	}
	rows.Close()

	if opts.Limit > 0 && len(tracks) > opts.Limit {
		tracks = tracks[:opts.Limit]
	}
	res.Scanned = len(tracks)

	jobs := make(chan metadataRow)
	var wg sync.WaitGroup
	var mu sync.Mutex

	for i := 0; i < metadataRepairWorkers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for cur := range jobs {
				if ctx.Err() != nil {
					return
				}
				meta := lookupRepairMetadata(ctx, cur)
				plan := planMetadataRepair(cur, meta)

				mu.Lock()
				if !meta.deezerMatched && !meta.itunesMatched {
					res.Failed++
				}
				mu.Unlock()

				if sameRow(cur, plan.Row) {
					continue
				}
				change := RepairChange{
					ID:      cur.ID,
					Before:  cur,
					After:   plan.Row,
					Reasons: plan.Reasons,
					Matched: plan.Matched,
					Metadata: EnrichedMetaS{
						Title: meta.Title, Artist: meta.Artist, Album: meta.Album,
						Genre: meta.Genre, Year: meta.Year, Cover: meta.CoverArtURL,
					},
				}
				if !opts.DryRun {
					if err := saveRepairedTrack(plan.Row); err != nil {
						log.Printf("music metadata repair %s: save failed: %v", cur.ID, err)
						mu.Lock()
						res.Failed++
						mu.Unlock()
						continue
					}
				}

				mu.Lock()
				res.Changed++
				if plan.Matched {
					res.Matched++
				}
				for _, r := range plan.Reasons {
					if r == reasonCoverReset {
						res.Covers++
						break
					}
				}
				if len(res.Changes) < metadataRepairMaxList {
					res.Changes = append(res.Changes, change)
				}
				mu.Unlock()

				select {
				case <-ctx.Done():
					return
				case <-time.After(120 * time.Millisecond):
				}
			}
		}()
	}

	for _, t := range tracks {
		if ctx.Err() != nil {
			break
		}
		jobs <- t
	}
	close(jobs)
	wg.Wait()

	res.EndedAt = time.Now().UnixMilli()
	if !opts.DryRun {
		markMetadataRepairDone(res)
	}
	repairStateMu.Lock()
	copyRes := res
	repairLastRun = &copyRes
	repairStateMu.Unlock()
	return res, nil
}

// lookupRepairMetadata asks the public databases about one stored track.
func lookupRepairMetadata(ctx context.Context, cur metadataRow) EnrichedMetadata {
	title, artist := normalizeSearchDisplay(cur.Title, cur.Artist)
	if title == "" {
		return EnrichedMetadata{}
	}
	enrichCtx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	return EnrichMetadata(enrichCtx, title, artist)
}

const (
	reasonTitleClean = "title cleaned"
	reasonArtist     = "artist cleaned"
	reasonMatched    = "metadata matched"
	reasonCover      = "cover replaced with matched art"
	reasonCoverReset = "unconfirmed cover reset to own thumbnail"
	reasonAlbum      = "album filled"
	reasonGenre      = "genre filled"
	reasonYear       = "year filled"
)

// planMetadataRepair decides the new values of one track. A field changes only
// when the answer is confirmed (title, artist, album, genre, year, cover) or
// when a video tag like "(Official Video)" is removed from a name.
func planMetadataRepair(cur metadataRow, meta EnrichedMetadata) metadataPlan {
	plan := metadataPlan{Row: cur}
	next := cur

	nextTitle, nextArtist := normalizeSearchDisplay(cur.Title, cur.Artist)
	if nextTitle == "" {
		nextTitle = cur.Title
	}
	if nextTitle != cur.Title {
		next.Title = nextTitle
		plan.Reasons = append(plan.Reasons, reasonTitleClean)
	}
	if nextArtist != "" && nextArtist != cur.Artist {
		next.Artist = nextArtist
		plan.Reasons = append(plan.Reasons, reasonArtist)
	}

	// A clean name first, so the match compares the real song name.
	confirmed := (meta.deezerMatched || meta.itunesMatched) &&
		metadataMatches(nextTitle, nextArtist, meta.Title, meta.Artist)
	if confirmed {
		plan.Matched = true
		if meta.Album != "" && meta.Album != next.Album {
			next.Album = meta.Album
			plan.Reasons = append(plan.Reasons, reasonAlbum)
		}
		if meta.Genre != "" && meta.Genre != next.Genre {
			next.Genre = meta.Genre
			plan.Reasons = append(plan.Reasons, reasonGenre)
		}
		if meta.Year > 0 && meta.Year != next.Year {
			next.Year = meta.Year
			plan.Reasons = append(plan.Reasons, reasonYear)
		}
		if meta.CoverArtURL != "" && meta.CoverArtURL != next.Thumbnail {
			next.Thumbnail = upgradeThumbnailQuality(meta.CoverArtURL)
			plan.Reasons = append(plan.Reasons, reasonCover)
		}
		if meta.Title != "" && meta.Title != next.Title {
			next.Title = meta.Title
		}
		if meta.Artist != "" && meta.Artist != next.Artist {
			next.Artist = meta.Artist
		}
		if next.Artist != "" && next.AlbumArtist != next.Artist {
			next.AlbumArtist = next.Artist
		}
		if !sameRow(cur, next) {
			plan.Reasons = append([]string{reasonMatched}, plan.Reasons...)
		}
	}

	// An unconfirmed third-party cover may show another song, so put back the
	// picture of this exact video. A confirmed cover wins and stays.
	confirmedCover := confirmed && meta.CoverArtURL != ""
	if !confirmedCover && isThirdPartyCover(next.Thumbnail) {
		if own := ownYouTubeThumbnail(cur.ID); own != "" {
			next.Thumbnail = own
			plan.Reasons = append(plan.Reasons, reasonCoverReset)
		}
	}
	if strings.TrimSpace(next.Thumbnail) == "" {
		if own := ownYouTubeThumbnail(cur.ID); own != "" {
			next.Thumbnail = own
			plan.Reasons = append(plan.Reasons, reasonCoverReset)
		}
	}

	plan.Row = next
	return plan
}

func sameRow(a, b metadataRow) bool {
	return a.Title == b.Title && a.Artist == b.Artist && a.Album == b.Album &&
		a.AlbumArtist == b.AlbumArtist && a.Genre == b.Genre && a.Year == b.Year &&
		a.Thumbnail == b.Thumbnail
}

func isThirdPartyCover(u string) bool {
	l := strings.ToLower(strings.TrimSpace(u))
	if l == "" {
		return false
	}
	for _, host := range []string{"dzcdn.net", "mzstatic.com", "deezer.com", "itunes.apple.com"} {
		if strings.Contains(l, host) {
			return true
		}
	}
	return false
}

// ownYouTubeThumbnail returns the picture of this exact video. It is empty for
// ids that are not YouTube video ids.
func ownYouTubeThumbnail(id string) string {
	id = strings.TrimSpace(id)
	if len(id) < 6 || len(id) > 20 {
		return ""
	}
	for _, r := range id {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '-' || r == '_'
		if !ok {
			return ""
		}
	}
	return "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
}

func saveRepairedTrack(r metadataRow) error {
	_, err := DB.Exec(`UPDATE music_tracks SET title=?, artist=?, album=?, album_artist=?,
		genre=?, year=?, thumbnail=?, thumbnail_url=? WHERE id=?`,
		r.Title, r.Artist, r.Album, r.AlbumArtist, r.Genre, r.Year, r.Thumbnail, r.Thumbnail, r.ID)
	return err
}

// HandleRepairMetadata runs a scan (POST) or reports the last one (GET).
// Query: dry=1 keeps the database untouched, limit=N caps the track count.
func HandleRepairMetadata(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
	w.Header().Set("Access-Control-Allow-Headers", "*")
	w.Header().Set("Content-Type", "application/json")

	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	if r.Method == http.MethodGet {
		repairStateMu.Lock()
		last := repairLastRun
		repairStateMu.Unlock()
		if last == nil {
			json.NewEncoder(w).Encode(map[string]any{
				"version": metadataRepairVersion,
				"done":    metadataRepairDone(),
				"last":    nil,
			})
			return
		}
		json.NewEncoder(w).Encode(map[string]any{
			"version": metadataRepairVersion,
			"done":    metadataRepairDone(),
			"last":    last,
		})
		return
	}

	if r.Method != http.MethodPost {
		http.Error(w, `{"error":"method not allowed"}`, http.StatusMethodNotAllowed)
		return
	}

	q := r.URL.Query()
	opts := RepairOptions{DryRun: q.Get("dry") == "1" || strings.EqualFold(q.Get("dry"), "true")}
	if v := strings.TrimSpace(q.Get("limit")); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			opts.Limit = n
		}
	}

	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Minute)
	defer cancel()
	res, err := RunMetadataRepair(ctx, opts)
	if err != nil {
		res.Error = err.Error()
		w.WriteHeader(http.StatusInternalServerError)
	}
	json.NewEncoder(w).Encode(res)
}
