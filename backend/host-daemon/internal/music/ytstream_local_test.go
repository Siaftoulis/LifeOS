package music

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func setupLocalLibraryTestDB(t *testing.T) (func(), string) {
	t.Helper()
	tmp := t.TempDir()
	t.Chdir(tmp)

	dbPath := filepath.Join(tmp, "music.db")
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("open sqlite failed: %v", err)
	}
	_, err = db.Exec(`
		CREATE TABLE music_tracks (
			id TEXT PRIMARY KEY,
			title TEXT NOT NULL DEFAULT '',
			artist TEXT NOT NULL DEFAULT '',
			album TEXT NOT NULL DEFAULT '',
			year INTEGER DEFAULT 0,
			genre TEXT DEFAULT '',
			file_path TEXT NOT NULL DEFAULT '',
			thumbnail TEXT DEFAULT '',
			thumbnail_url TEXT DEFAULT '',
			yt_dlp_id TEXT DEFAULT ''
		)
	`)
	if err != nil {
		_ = db.Close()
		t.Fatalf("create table failed: %v", err)
	}

	origDB := DB
	DB = db
	cleanup := func() {
		DB = origDB
		_ = db.Close()
	}
	return cleanup, tmp
}

func TestHandleResolveAndYTStreamServeLocalLibraryFirst(t *testing.T) {
	cleanupDB, tmp := setupLocalLibraryTestDB(t)
	defer cleanupDB()

	origResolve := resolveAudioStreamFn
	defer func() { resolveAudioStreamFn = origResolve }()

	var resolveCalls int32
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		atomic.AddInt32(&resolveCalls, 1)
		return StreamCacheItem{
			URL:        "https://example.invalid/audio",
			StreamType: "opus",
			ExpiresAt:  time.Now().Add(time.Hour),
		}, nil
	}

	localFile := filepath.Join(tmp, "track.mp3")
	payload := append([]byte("ID3\x03\x00\x00\x00\x00\x00\x00"), []byte("local-mp3-audio-payload")...)
	if err := os.WriteFile(localFile, payload, 0644); err != nil {
		t.Fatalf("write local file failed: %v", err)
	}

	_, err := DB.Exec(
		`INSERT INTO music_tracks (id, title, artist, album, year, genre, file_path, thumbnail_url, yt_dlp_id)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		"lib_01", "Local Song", "Local Artist", "Local Album", 2025, "Electronic", localFile, "https://img/cover.jpg", "ytABC12345",
	)
	if err != nil {
		t.Fatalf("insert track failed: %v", err)
	}

	// 1. HandleResolveStreamURL by track id and yt_dlp_id must avoid remote resolve.
	for _, queryID := range []string{"lib_01", "ytABC12345"} {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?warm=1&prefetch=1&id="+queryID, nil)
		rec := httptest.NewRecorder()
		HandleResolveStreamURL(rec, req)

		if rec.Code != http.StatusOK {
			t.Fatalf("resolve(%s) expected 200, got %d: %s", queryID, rec.Code, rec.Body.String())
		}
		var body map[string]any
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
			t.Fatalf("decode json failed: %v", err)
		}
		if body["local_library"] != true || body["disk_cached"] != true || body["is_cached"] != true {
			t.Fatalf("resolve(%s) unexpected cache flags: %+v", queryID, body)
		}
		if body["stream_type"] != "MP3" {
			t.Fatalf("resolve(%s) expected stream_type MP3, got %v", queryID, body["stream_type"])
		}
		gotURL, _ := body["url"].(string)
		wantPrefix := "/api/v1/music/stream/?id=" + queryID + "&exp="
		if !strings.HasPrefix(gotURL, wantPrefix) || !strings.Contains(gotURL, "&sig=") {
			t.Fatalf("resolve(%s) expected signed url starting with %q, got %q", queryID, wantPrefix, gotURL)
		}
		if !VerifySignedStreamRequest(httptest.NewRequest(http.MethodGet, gotURL, nil)) {
			t.Fatalf("resolve(%s) returned url with invalid signature: %q", queryID, gotURL)
		}
		if _, leaked := body["direct_url"]; leaked {
			t.Fatalf("resolve(%s) leaked direct_url: %+v", queryID, body)
		}
	}

	// 2. HandleYTStream must serve bytes directly from local disk with Range support.
	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/ytstream/stream?id=ytABC12345&proxy=true", nil)
	req.Header.Set("Range", "bytes=0-9")
	rec := httptest.NewRecorder()
	HandleYTStream(rec, req)

	if rec.Code != http.StatusPartialContent {
		t.Fatalf("ytstream expected 206, got %d: %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Content-Type"); got != "audio/mpeg" {
		t.Fatalf("ytstream expected audio/mpeg, got %q", got)
	}
	if got := rec.Body.String(); got != string(payload[:10]) {
		t.Fatalf("ytstream range body mismatch: got %q", got)
	}
	if atomic.LoadInt32(&resolveCalls) != 0 {
		t.Fatalf("expected 0 remote resolve calls for local library track, got %d", resolveCalls)
	}
}

func TestHandleResolveFallsBackWhenLocalFileMissing(t *testing.T) {
	cleanupDB, tmp := setupLocalLibraryTestDB(t)
	defer cleanupDB()

	origResolve := resolveAudioStreamFn
	defer func() { resolveAudioStreamFn = origResolve }()

	var resolveCalls int32
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		atomic.AddInt32(&resolveCalls, 1)
		return StreamCacheItem{
			URL:        "https://example.invalid/live",
			StreamType: "opus",
			Bitrate:    140000,
			Itag:       251,
			ExpiresAt:  time.Now().Add(time.Hour),
		}, nil
	}

	missingFile := filepath.Join(tmp, "deleted.mp3")
	_, err := DB.Exec(`INSERT INTO music_tracks (id, file_path) VALUES (?, ?)`, "gone_01", missingFile)
	if err != nil {
		t.Fatalf("insert track failed: %v", err)
	}

	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?warm=1&id=gone_01", nil)
	rec := httptest.NewRecorder()
	HandleResolveStreamURL(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("resolve expected 200 fallback, got %d: %s", rec.Code, rec.Body.String())
	}
	if atomic.LoadInt32(&resolveCalls) != 1 {
		t.Fatalf("expected 1 remote resolve call when local file is missing, got %d", resolveCalls)
	}
	var body map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode json failed: %v", err)
	}
	if body["local_library"] == true {
		t.Fatalf("expected local_library not true for missing file: %+v", body)
	}
	if _, leaked := body["direct_url"]; leaked {
		t.Fatalf("resolve fallback leaked direct_url: %+v", body)
	}
}

func TestHandleResolveCacheOnly(t *testing.T) {
	cleanupDB, _ := setupLocalLibraryTestDB(t)
	defer cleanupDB()

	origResolve := resolveAudioStreamFn
	defer func() { resolveAudioStreamFn = origResolve }()

	var resolveCalls int32
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		atomic.AddInt32(&resolveCalls, 1)
		return StreamCacheItem{URL: "https://example.invalid/live", ExpiresAt: time.Now().Add(time.Hour)}, nil
	}

	// 1. Cold miss: must return disk_cached=false immediately with 0 resolve calls.
	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?cache_only=1&id=coldVid1234", nil)
	rec := httptest.NewRecorder()
	HandleResolveStreamURL(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	var miss map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &miss); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if miss["disk_cached"] != false || miss["local_library"] != false || miss["stream_resolved"] != false {
		t.Fatalf("unexpected miss payload: %+v", miss)
	}
	if atomic.LoadInt32(&resolveCalls) != 0 {
		t.Fatalf("cache_only miss must not invoke resolver, got %d calls", resolveCalls)
	}

	// 2. Warm disk cache hit: must return disk_cached=true and signed proxy URL with 0 resolve calls.
	cacheDir := getCacheDir()
	if err := os.MkdirAll(cacheDir, 0755); err != nil {
		t.Fatalf("mkdir cacheDir failed: %v", err)
	}
	payload := make([]byte, streamCacheMinFileBytes+2048)
	copy(payload[4:8], []byte("ftyp"))
	if err := os.WriteFile(filepath.Join(cacheDir, "warmVid1234.mp4"), payload, 0644); err != nil {
		t.Fatalf("write cache file failed: %v", err)
	}

	req2 := httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?cache_only=1&id=warmVid1234", nil)
	rec2 := httptest.NewRecorder()
	HandleResolveStreamURL(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec2.Code)
	}
	var hit map[string]any
	if err := json.Unmarshal(rec2.Body.Bytes(), &hit); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if hit["disk_cached"] != true || hit["is_cached"] != true || hit["stream_resolved"] != true {
		t.Fatalf("unexpected hit payload: %+v", hit)
	}
	gotHitURL, _ := hit["url"].(string)
	wantHitPrefix := "/api/v1/music/ytstream/stream?id=warmVid1234&proxy=true&exp="
	if !strings.HasPrefix(gotHitURL, wantHitPrefix) || !strings.Contains(gotHitURL, "&sig=") {
		t.Fatalf("expected signed hit url starting with %q, got %q", wantHitPrefix, gotHitURL)
	}
	if !VerifySignedStreamRequest(httptest.NewRequest(http.MethodGet, gotHitURL, nil)) {
		t.Fatalf("hit url failed signature verification: %q", gotHitURL)
	}
	if _, leaked := hit["direct_url"]; leaked {
		t.Fatalf("cache_only hit leaked direct_url: %+v", hit)
	}
	if atomic.LoadInt32(&resolveCalls) != 0 {
		t.Fatalf("cache_only hit must not invoke resolver, got %d calls", resolveCalls)
	}
}

func TestHandleResolveMetadataOnlyAndPreservesHighResCover(t *testing.T) {
	cleanupDB, _ := setupLocalLibraryTestDB(t)
	defer cleanupDB()

	origResolve := resolveAudioStreamFn
	defer func() { resolveAudioStreamFn = origResolve }()

	var resolveCalls int32
	resolveAudioStreamFn = func(ctx context.Context, videoID string) (StreamCacheItem, error) {
		atomic.AddInt32(&resolveCalls, 1)
		return StreamCacheItem{URL: "https://example.invalid/live", ExpiresAt: time.Now().Add(time.Hour)}, nil
	}

	origCover := "https://lh3.googleusercontent.com/authentic-cover=w544-h544-l90-rj"
	_, err := DB.Exec(
		`INSERT INTO music_tracks (id, title, artist, album, year, genre, file_path, thumbnail, thumbnail_url, yt_dlp_id)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		"meta_01", "Logia Song", "Artist A", "Logia Tis Nihtas", 2012, "Laiko", "", origCover, origCover, "ytMeta12345",
	)
	if err != nil {
		t.Fatalf("insert track failed: %v", err)
	}

	req := httptest.NewRequest(http.MethodGet, "/api/v1/music/resolve?metadata_only=1&id=ytMeta12345&title=Logia+Song&artist=Artist+A&album=Logia+Tis+Nihtas", nil)
	rec := httptest.NewRecorder()
	HandleResolveStreamURL(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("metadata_only expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if atomic.LoadInt32(&resolveCalls) != 0 {
		t.Fatalf("metadata_only must not invoke audio resolver, got %d calls", resolveCalls)
	}
	var body map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if body["stream_resolved"] != false {
		t.Fatalf("metadata_only expected stream_resolved=false, got %+v", body)
	}
	if body["cover_art_url"] != origCover {
		t.Fatalf("expected original high-res cover %q, got %v", origCover, body["cover_art_url"])
	}
	if body["album"] != "Logia Tis Nihtas" {
		t.Fatalf("expected original album to be preserved, got %v", body["album"])
	}

	var dbCover string
	if err := DB.QueryRow(`SELECT thumbnail_url FROM music_tracks WHERE id = ?`, "meta_01").Scan(&dbCover); err != nil {
		t.Fatalf("query db cover failed: %v", err)
	}
	if dbCover != origCover {
		t.Fatalf("SQLite cover was overwritten: got %q, want %q", dbCover, origCover)
	}
}

func TestIsLowResCoverURLPreservesMaxResDefault(t *testing.T) {
	if isLowResCoverURL("https://i.ytimg.com/vi/H9NJenpBV2I/maxresdefault.jpg") {
		t.Fatalf("expected maxresdefault.jpg to be treated as high-res")
	}
	if isLowResCoverURL("https://lh3.googleusercontent.com/abc=w1200-h1200-l90-rj") {
		t.Fatalf("expected googleusercontent artwork to be treated as high-res")
	}
	for _, low := range []string{
		"",
		"https://i.ytimg.com/vi/H9NJenpBV2I/hqdefault.jpg",
		"https://i.ytimg.com/vi/H9NJenpBV2I/sddefault.jpg",
		"https://i.ytimg.com/vi/H9NJenpBV2I/mqdefault.jpg",
		"https://i.ytimg.com/vi/H9NJenpBV2I/default.jpg",
	} {
		if !isLowResCoverURL(low) {
			t.Fatalf("expected %q to be treated as low-res", low)
		}
	}
}
