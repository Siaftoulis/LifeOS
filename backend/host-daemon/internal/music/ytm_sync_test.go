package music

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestYtmCookieEncryptionAndSAPISIDHash(t *testing.T) {
	rawCookie := "VISITOR_INFO1_LIVE=xyz; __Secure-3PAPISID=secretSid123/abc; SID=foo"
	enc, err := encryptYtmSecret(rawCookie)
	if err != nil {
		t.Fatalf("encrypt failed: %v", err)
	}
	if !strings.HasPrefix(enc, "v1:") || strings.Contains(enc, "secretSid123") {
		t.Fatalf("expected encrypted opaque value, got %q", enc)
	}
	dec, err := decryptYtmSecret(enc)
	if err != nil || dec != rawCookie {
		t.Fatalf("decrypt mismatch: got %q, err=%v", dec, err)
	}

	parsed, authUser, err := parseYtmCookieInput(`{"Cookie":"` + rawCookie + `","X-Goog-AuthUser":"1"}`)
	if err != nil || parsed != rawCookie || authUser != "1" {
		t.Fatalf("parse json failed: cookie=%q user=%q err=%v", parsed, authUser, err)
	}

	hash := buildSAPISIDHash("secretSid123/abc", ytmOrigin, time.Unix(1700000000, 0))
	if !strings.HasPrefix(hash, "SAPISIDHASH 1700000000_") || len(hash) != len("SAPISIDHASH 1700000000_")+40 {
		t.Fatalf("unexpected SAPISIDHASH format: %q", hash)
	}
}

func makeMockResponsiveTrack(videoID, setVideoID, title, artist string) map[string]any {
	return map[string]any{
		"musicResponsiveListItemRenderer": map[string]any{
			"playlistItemData": map[string]any{
				"videoId":            videoID,
				"playlistSetVideoId": setVideoID,
			},
			"thumbnail": map[string]any{
				"musicThumbnailRenderer": map[string]any{
					"thumbnail": map[string]any{
						"thumbnails": []any{
							map[string]any{"url": "https://lh3.googleusercontent.com/cover-" + videoID + "=w544-h544-l90-rj"},
						},
					},
				},
			},
			"flexColumns": []any{
				map[string]any{
					"musicResponsiveListItemFlexColumnRenderer": map[string]any{
						"text": map[string]any{
							"runs": []any{
								map[string]any{
									"text": title,
									"navigationEndpoint": map[string]any{
										"watchEndpoint": map[string]any{"videoId": videoID},
									},
								},
							},
						},
					},
				},
				map[string]any{
					"musicResponsiveListItemFlexColumnRenderer": map[string]any{
						"text": map[string]any{
							"runs": []any{
								map[string]any{"text": artist},
								map[string]any{"text": " • "},
								map[string]any{"text": "3:45"},
							},
						},
					},
				},
			},
		},
	}
}

func TestYtmConnectPullAndPushSync(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })

	origPost := ytmPostFn
	origTrack := ytmTrackingGetFn
	defer func() {
		ytmPostFn = origPost
		ytmTrackingGetFn = origTrack
	}()

	var pushedOps []string
	var trackedURLs []string

	ytmPostFn = func(ctx context.Context, endpoint string, body map[string]any, creds *YtmCredentials) (map[string]any, error) {
		switch endpoint {
		case "account/account_menu":
			return map[string]any{
				"actions": []any{
					map[string]any{
						"openPopupAction": map[string]any{
							"popup": map[string]any{
								"multiPageMenuRenderer": map[string]any{
									"header": map[string]any{
										"activeAccountHeaderRenderer": map[string]any{
											"accountName":   map[string]any{"simpleText": "Panos"},
											"channelHandle": map[string]any{"simpleText": "@panos"},
										},
									},
								},
							},
						},
					},
				},
			}, nil

		case "browse":
			bid, _ := body["browseId"].(string)
			cont, _ := body["continuation"].(string)
			if cont == "pl_page_2" {
				return map[string]any{
					"items": []any{
						map[string]any{
							"musicTwoRowItemRenderer": map[string]any{
								"title": map[string]any{"runs": []any{map[string]any{"text": "Greek Night 2"}}},
								"navigationEndpoint": map[string]any{
									"browseEndpoint": map[string]any{"browseId": "VLPL654321"},
								},
							},
						},
					},
				}, nil
			}
			if cont == "artist_page_2" {
				return map[string]any{
					"items": []any{
						map[string]any{
							"musicResponsiveListItemRenderer": map[string]any{
								"navigationEndpoint": map[string]any{
									"browseEndpoint": map[string]any{"browseId": "MPLAUCartist002"},
								},
								"flexColumns": []any{
									map[string]any{
										"musicResponsiveListItemFlexColumnRenderer": map[string]any{
											"text": map[string]any{"runs": []any{map[string]any{"text": "Giannis Ploutarxos"}}},
										},
									},
								},
							},
						},
					},
				}, nil
			}
			switch bid {
			case "VLLM":
				return map[string]any{
					"items": []any{
						makeMockResponsiveTrack("dQw4w9WgXcQ", "", "Liked Song A", "Artist A"),
					},
				}, nil
			case "FEmusic_liked_videos":
				return map[string]any{"items": []any{}}, nil
			case "FEmusic_liked_playlists":
				return map[string]any{
					"items": []any{
						map[string]any{
							"musicTwoRowItemRenderer": map[string]any{
								"title": map[string]any{"runs": []any{map[string]any{"text": "Greek Night"}}},
								"navigationEndpoint": map[string]any{
									"browseEndpoint": map[string]any{"browseId": "VLPL123456"},
								},
							},
						},
					},
					"continuation": map[string]any{
						"nextContinuationData": map[string]any{"continuation": "pl_page_2"},
					},
				}, nil
			case "VLPL123456":
				return map[string]any{
					"items": []any{
						makeMockResponsiveTrack("H9NJenpBV2I", "SETVID_01", "Logia Tis Nihtas", "Vasilis Karras"),
					},
				}, nil
			case "VLPL654321":
				return map[string]any{
					"items": []any{
						makeMockResponsiveTrack("FlJ4VTgekpk", "SETVID_02", "Den Milame Idia Glossa", "Vasilis Karras"),
					},
				}, nil
			case "FEmusic_history":
				return map[string]any{
					"items": []any{
						makeMockResponsiveTrack("FlJ4VTgekpk", "", "Den Milame Idia Glossa", "Vasilis Karras"),
					},
				}, nil
			case "FEmusic_library_corpus_track_artists":
				return map[string]any{
					"items": []any{
						map[string]any{
							"musicResponsiveListItemRenderer": map[string]any{
								"navigationEndpoint": map[string]any{
									"browseEndpoint": map[string]any{"browseId": "MPLAUCartist001"},
								},
								"flexColumns": []any{
									map[string]any{
										"musicResponsiveListItemFlexColumnRenderer": map[string]any{
											"text": map[string]any{"runs": []any{map[string]any{"text": "Vasilis Karras"}}},
										},
									},
								},
							},
						},
					},
					"continuation": map[string]any{
						"nextContinuationData": map[string]any{"continuation": "artist_page_2"},
					},
				}, nil
			}

		case "like/like":
			pushedOps = append(pushedOps, "like")
			return map[string]any{"status": "ok"}, nil

		case "player":
			return map[string]any{
				"playbackTracking": map[string]any{
					"videostatsPlaybackUrl": map[string]any{
						"baseUrl": "https://s.youtube.com/api/stats/playback?ns=yt&docid=AbCdEf12345",
					},
				},
			}, nil
		}
		return map[string]any{}, nil
	}

	ytmTrackingGetFn = func(ctx context.Context, targetURL string, creds YtmCredentials) error {
		trackedURLs = append(trackedURLs, targetURL)
		return nil
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// 1. Connect account via POST /api/v1/music/ytm/connect
	connectBody := bytes.NewBufferString(`{"cookies":"__Secure-3PAPISID=mySecretSid; SID=abc"}`)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/music/ytm/connect", connectBody))
	if rec.Code != http.StatusOK {
		t.Fatalf("connect expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "mySecretSid") {
		t.Fatalf("connect response leaked raw cookie: %s", rec.Body.String())
	}
	var st YtmSyncStatus
	if err := json.Unmarshal(rec.Body.Bytes(), &st); err != nil {
		t.Fatalf("decode status: %v", err)
	}
	if !st.Connected || !st.AuthValid || st.AccountLabel != "Panos (@panos)" {
		t.Fatalf("unexpected status after connect: %+v", st)
	}

	// 2. Verify GET /api/v1/music/ytm/status never leaks cookies
	recSt := httptest.NewRecorder()
	mux.ServeHTTP(recSt, httptest.NewRequest(http.MethodGet, "/api/v1/music/ytm/status", nil))
	if strings.Contains(recSt.Body.String(), "mySecretSid") {
		t.Fatalf("status endpoint leaked raw cookie")
	}

	// 3. Trigger Sync Now -> verify Likes, Playlists, History, Artists synced and HandleGetTracks stays local-only
	recSync := httptest.NewRecorder()
	mux.ServeHTTP(recSync, httptest.NewRequest(http.MethodPost, "/api/v1/music/ytm/sync", nil))
	if recSync.Code != http.StatusOK {
		t.Fatalf("sync expected 200, got %d: %s", recSync.Code, recSync.Body.String())
	}

	var likedCount, plCount, histCount, artistCount int
	_ = DB.QueryRow("SELECT COUNT(*) FROM liked_songs").Scan(&likedCount)
	_ = DB.QueryRow("SELECT COUNT(*) FROM playlists WHERE id IN ('ytmpl-PL123456', 'ytmpl-PL654321')").Scan(&plCount)
	_ = DB.QueryRow("SELECT COUNT(*) FROM listening_history WHERE source = 'ytm_sync'").Scan(&histCount)
	_ = DB.QueryRow("SELECT COUNT(*) FROM ytm_library_artists").Scan(&artistCount)
	if likedCount != 1 || plCount != 2 || histCount != 1 || artistCount != 2 {
		t.Fatalf("unexpected synced counts: liked=%d pl=%d hist=%d artists=%d", likedCount, plCount, histCount, artistCount)
	}

	// Re-sync must NOT duplicate history or playlists, and stats must keep durable totals (not reset to 0)
	recSync2 := httptest.NewRecorder()
	mux.ServeHTTP(recSync2, httptest.NewRequest(http.MethodPost, "/api/v1/music/ytm/sync", nil))
	if recSync2.Code != http.StatusOK {
		t.Fatalf("second sync expected 200, got %d", recSync2.Code)
	}
	var sync2Resp struct {
		Stats  YtmSyncStats  `json:"stats"`
		Status YtmSyncStatus `json:"status"`
	}
	if err := json.Unmarshal(recSync2.Body.Bytes(), &sync2Resp); err != nil {
		t.Fatalf("decode second sync response: %v", err)
	}
	if sync2Resp.Stats.HistorySynced != 1 || sync2Resp.Status.Stats.HistorySynced != 1 ||
		sync2Resp.Status.Stats.PlaylistsSynced != 2 || sync2Resp.Status.Stats.LikedSynced != 1 ||
		sync2Resp.Status.Stats.ArtistsSynced != 2 {
		t.Fatalf("expected durable stats on re-sync, got stats=%+v status=%+v", sync2Resp.Stats, sync2Resp.Status.Stats)
	}
	_ = DB.QueryRow("SELECT COUNT(*) FROM listening_history WHERE source = 'ytm_sync'").Scan(&histCount)
	if histCount != 1 {
		t.Fatalf("expected deduplicated history count 1, got %d", histCount)
	}

	// HandleGetTracks must NOT expose remote file_path='' rows as downloaded tracks
	recTracks := httptest.NewRecorder()
	mux.ServeHTTP(recTracks, httptest.NewRequest(http.MethodGet, "/api/v1/music/tracks", nil))
	var tracks []Track
	_ = json.Unmarshal(recTracks.Body.Bytes(), &tracks)
	if len(tracks) != 0 {
		t.Fatalf("expected 0 local tracks in HandleGetTracks after remote YTM sync, got %d", len(tracks))
	}

	// 4. Outbox push: like + history (>30s, not skipped)
	EnqueueYtmLikePush("AbCdEf12345", true)
	EnqueueYtmHistoryPush("AbCdEf12345", 45000, 180000, 0.25, false, "player")
	// Duplicate within 60s must be suppressed
	EnqueueYtmHistoryPush("AbCdEf12345", 46000, 180000, 0.26, false, "player")

	pushed, err := FlushYtmOutbox(context.Background())
	if err != nil || pushed != 2 {
		t.Fatalf("FlushYtmOutbox: pushed=%d err=%v (want 2)", pushed, err)
	}
	if len(pushedOps) != 1 || pushedOps[0] != "like" {
		t.Fatalf("expected like push, got %v", pushedOps)
	}
	if len(trackedURLs) != 1 || !strings.Contains(trackedURLs[0], "cmt=45.0") {
		t.Fatalf("expected videostatsPlaybackUrl ping with cmt=45.0, got %v", trackedURLs)
	}
}

func TestYtmImportTakeout(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	payload := `[
		{"header":"YouTube Music","title":"Watched Den Milame Idia Glossa","titleUrl":"https://music.youtube.com/watch?v=FlJ4VTgekpk","time":"2026-10-01T12:00:00Z","subtitles":[{"name":"Vasilis Karras - Topic"}]},
		{"header":"YouTube","title":"Watched Random Vlog","titleUrl":"https://www.youtube.com/watch?v=abcdefghijk","time":"2026-10-01T12:05:00Z"}
	]`
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/music/ytm/import-takeout", strings.NewReader(payload)))
	if rec.Code != http.StatusOK {
		t.Fatalf("import-takeout expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var resp struct {
		Imported int `json:"imported"`
		Skipped  int `json:"skipped"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &resp)
	if resp.Imported != 1 || resp.Skipped != 1 {
		t.Fatalf("unexpected takeout counts: %+v", resp)
	}
}

func TestYtmSyncAuditFixes(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })

	origPost := ytmPostFn
	defer func() { ytmPostFn = origPost }()

	var calledEndpoints []string
	playlistTrackIDs := []string{"H9NJenpBV2I", "TrackTwo001"}
	likedIDs := []string{"LikedOne001", "LikedTwo002"}

	ytmPostFn = func(ctx context.Context, endpoint string, body map[string]any, creds *YtmCredentials) (map[string]any, error) {
		calledEndpoints = append(calledEndpoints, endpoint)
		switch endpoint {
		case "account/account_menu":
			return map[string]any{
				"actions": []any{
					map[string]any{
						"openPopupAction": map[string]any{
							"popup": map[string]any{
								"multiPageMenuRenderer": map[string]any{
									"header": map[string]any{
										"activeAccountHeaderRenderer": map[string]any{
											"accountName": map[string]any{"simpleText": "Panos"},
										},
									},
								},
							},
						},
					},
				},
			}, nil
		case "browse":
			bid, _ := body["browseId"].(string)
			switch bid {
			case "FEmusic_liked_videos":
				items := make([]any, 0, len(likedIDs))
				for _, id := range likedIDs {
					items = append(items, makeMockResponsiveTrack(id, "", "Song "+id, "Artist"))
				}
				return map[string]any{"items": items}, nil
			case "FEmusic_liked_playlists":
				return map[string]any{
					"items": []any{
						map[string]any{
							"musicTwoRowItemRenderer": map[string]any{
								"title": map[string]any{"runs": []any{map[string]any{"text": "Audit Mix"}}},
								"navigationEndpoint": map[string]any{
									"browseEndpoint": map[string]any{"browseId": "VLPLAUDIT01"},
								},
							},
						},
					},
				}, nil
			case "VLPLAUDIT01":
				items := make([]any, 0, len(playlistTrackIDs))
				for i, id := range playlistTrackIDs {
					items = append(items, makeMockResponsiveTrack(id, "SET_"+string(rune('A'+i)), "Track "+id, "Artist"))
				}
				return map[string]any{"items": items}, nil
			case "FEmusic_history":
				return map[string]any{
					"sections": []any{
						map[string]any{
							"musicShelfRenderer": map[string]any{
								"title":    map[string]any{"runs": []any{map[string]any{"text": "Today"}}},
								"contents": []any{makeMockResponsiveTrack("FlJ4VTgekpk", "", "Song Hist", "Artist")},
							},
						},
						map[string]any{
							"musicShelfRenderer": map[string]any{
								"title":    map[string]any{"runs": []any{map[string]any{"text": "March 2026"}}},
								"contents": []any{makeMockResponsiveTrack("FlJ4VTgekpk", "", "Song Hist", "Artist")},
							},
						},
					},
				}, nil
			case "FEmusic_library_corpus_track_artists":
				return map[string]any{
					"items": []any{
						map[string]any{
							"musicResponsiveListItemRenderer": map[string]any{
								"navigationEndpoint": map[string]any{
									"browseEndpoint": map[string]any{"browseId": "MPLAUCartist999"},
								},
								"flexColumns": []any{
									map[string]any{
										"musicResponsiveListItemFlexColumnRenderer": map[string]any{
											"text": map[string]any{"runs": []any{map[string]any{"text": "Audit Artist"}}},
										},
									},
								},
							},
						},
					},
				}, nil
			}
		case "playlist/create":
			return map[string]any{"playlistId": "PLNEW999"}, nil
		}
		return map[string]any{"status": "ok"}, nil
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// Insert a local-only like that must survive remote unlike reconciliation.
	_, _ = DB.Exec("INSERT INTO liked_songs (id, liked_at) VALUES ('LocalOnly01', 12345)")

	// Seed a stale outbox row to verify reconnect resets attempts/backoff.
	_, _ = DB.Exec("INSERT INTO ytm_sync_outbox (op_type, payload_json, dedup_key, attempts, next_retry_at, created_at) VALUES ('like', '{\"video_id\":\"AbCdEf12345\"}', 'like:AbCdEf12345', 5, 9999999999999, 100)")

	connectBody := bytes.NewBufferString(`{"cookies":"__Secure-3PAPISID=auditSid; SID=xyz"}`)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/music/ytm/connect", connectBody))
	if rec.Code != http.StatusOK {
		t.Fatalf("connect failed: %d %s", rec.Code, rec.Body.String())
	}
	var attempts int
	_ = DB.QueryRow("SELECT attempts FROM ytm_sync_outbox WHERE dedup_key = 'like:AbCdEf12345'").Scan(&attempts)
	if attempts != 0 {
		t.Fatalf("expected reconnect to reset outbox attempts to 0, got %d", attempts)
	}

	// 1. Initial pull sync
	if _, err := RunYtmFullSync(context.Background()); err != nil {
		t.Fatalf("initial sync failed: %v", err)
	}
	var histCount, plTrackCount int
	_ = DB.QueryRow("SELECT COUNT(*) FROM listening_history WHERE source = 'ytm_sync'").Scan(&histCount)
	if histCount != 2 {
		t.Fatalf("expected 2 history rows for distinct section buckets ('Today' vs 'March 2026'), got %d", histCount)
	}
	_ = DB.QueryRow("SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = 'ytmpl-PLAUDIT01'").Scan(&plTrackCount)
	if plTrackCount != 2 {
		t.Fatalf("expected 2 synced playlist tracks, got %d", plTrackCount)
	}

	// 2. Second pull removes one remote liked song & one playlist track
	likedIDs = []string{"LikedOne001"}
	playlistTrackIDs = []string{"H9NJenpBV2I"}
	if _, err := RunYtmFullSync(context.Background()); err != nil {
		t.Fatalf("second sync failed: %v", err)
	}
	var likedTotal, localKept, removedGone int
	_ = DB.QueryRow("SELECT COUNT(*) FROM liked_songs").Scan(&likedTotal)
	_ = DB.QueryRow("SELECT COUNT(*) FROM liked_songs WHERE id = 'LocalOnly01'").Scan(&localKept)
	_ = DB.QueryRow("SELECT COUNT(*) FROM liked_songs WHERE id = 'LikedTwo002'").Scan(&removedGone)
	if localKept != 1 || removedGone != 0 || likedTotal != 2 {
		t.Fatalf("bad liked reconciliation: total=%d localKept=%d removedGone=%d", likedTotal, localKept, removedGone)
	}
	_ = DB.QueryRow("SELECT COUNT(*) FROM playlist_tracks WHERE playlist_id = 'ytmpl-PLAUDIT01'").Scan(&plTrackCount)
	if plTrackCount != 1 {
		t.Fatalf("expected stale playlist track to be removed, got count %d", plTrackCount)
	}

	// 3. GET /api/v1/music/ytm/artists exposes synced artists
	recArtists := httptest.NewRecorder()
	mux.ServeHTTP(recArtists, httptest.NewRequest(http.MethodGet, "/api/v1/music/ytm/artists", nil))
	if recArtists.Code != http.StatusOK || !strings.Contains(recArtists.Body.String(), "Audit Artist") {
		t.Fatalf("expected Audit Artist from GET /ytm/artists, got %d %s", recArtists.Code, recArtists.Body.String())
	}

	// 4. playlist_add retries while playlist_create is pending instead of dropping silently
	EnqueueYtmPlaylistCreatePush("local-new-pl", "Roadtrip", "Desc")
	errAdd := executeYtmOutboxOp(context.Background(), YtmCredentials{}, ytmOutboxOp{
		OpType:  "playlist_add",
		Payload: `{"local_playlist_id":"local-new-pl","video_id":"H9NJenpBV2I"}`,
	})
	if errAdd == nil || !strings.Contains(errAdd.Error(), "waiting for playlist_create") {
		t.Fatalf("expected retryable waiting error, got %v", errAdd)
	}

	// 5. playlist_rename and playlist_delete push cleanly
	EnqueueYtmPlaylistRenamePush("ytmpl-PLAUDIT01", "Audit Mix v2", "Updated")
	EnqueueYtmPlaylistDeletePush("ytmpl-PLAUDIT01", "PLAUDIT01")
	if _, err := FlushYtmOutbox(context.Background()); err != nil {
		t.Fatalf("FlushYtmOutbox rename/delete failed: %v", err)
	}
	hasEdit, hasDelete := false, false
	for _, ep := range calledEndpoints {
		if ep == "browse/edit_playlist" {
			hasEdit = true
		}
		if ep == "playlist/delete" {
			hasDelete = true
		}
	}
	if !hasEdit || !hasDelete {
		t.Fatalf("expected browse/edit_playlist and playlist/delete calls, got %v", calledEndpoints)
	}

	// 6. Streaming Takeout JSON array > 10 KB parses cleanly
	var buf bytes.Buffer
	buf.WriteByte('[')
	for i := 0; i < 120; i++ {
		if i > 0 {
			buf.WriteByte(',')
		}
		buf.WriteString(`{"header":"YouTube Music","title":"Watched Track `)
		buf.WriteString(strings.Repeat("X", 60))
		buf.WriteString(`","titleUrl":"https://music.youtube.com/watch?v=FlJ4VTgekpk","time":"2026-09-1`)
		buf.WriteByte(byte('0' + (i % 10)))
		buf.WriteString(`T12:00:00Z"}`)
	}
	buf.WriteByte(']')
	if buf.Len() <= 10*1024 {
		t.Fatalf("expected test payload > 10KB, got %d", buf.Len())
	}
	recTO := httptest.NewRecorder()
	mux.ServeHTTP(recTO, httptest.NewRequest(http.MethodPost, "/api/v1/music/ytm/import-takeout", &buf))
	if recTO.Code != http.StatusOK {
		t.Fatalf("streaming takeout expected 200, got %d: %s", recTO.Code, recTO.Body.String())
	}
}

func TestYtmBackfillMissingTrackMetadata(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })

	origPost := ytmPostFn
	defer func() { ytmPostFn = origPost }()

	// Insert an orphan listening_history row with no music_tracks row.
	if _, err := DB.Exec(`
		INSERT INTO listening_history (id, track_id, played_at, position_ms, duration_ms, completion_rate, skipped, source)
		VALUES ('orphan-1', 'NOvB6A6dqPo', 1700000000000, 120000, 213000, 0.5, 0, 'player')`); err != nil {
		t.Fatalf("insert orphan history: %v", err)
	}

	ytmPostFn = func(ctx context.Context, endpoint string, body map[string]any, creds *YtmCredentials) (map[string]any, error) {
		if endpoint == "player" && body["videoId"] == "NOvB6A6dqPo" {
			return map[string]any{
				"videoDetails": map[string]any{
					"title":         "I Moni Epilogi",
					"author":        "Melisses - Topic",
					"lengthSeconds": "213",
					"thumbnail": map[string]any{
						"thumbnails": []any{
							map[string]any{"url": "https://i.ytimg.com/vi/NOvB6A6dqPo/hqdefault.jpg"},
						},
					},
				},
			}, nil
		}
		return map[string]any{}, nil
	}

	healed := backfillMissingTrackMetadata(context.Background(), 10)
	if healed != 1 {
		t.Fatalf("expected 1 healed orphan track, got %d", healed)
	}

	var title, artist, thumb string
	var dur float64
	if err := DB.QueryRow(`SELECT title, artist, thumbnail_url, duration FROM music_tracks WHERE id = 'NOvB6A6dqPo'`).
		Scan(&title, &artist, &thumb, &dur); err != nil {
		t.Fatalf("query healed track: %v", err)
	}
	if title != "I Moni Epilogi" || artist != "Melisses" || dur != 213 || !strings.Contains(thumb, "NOvB6A6dqPo") {
		t.Fatalf("unexpected healed metadata: title=%q artist=%q dur=%v thumb=%q", title, artist, dur, thumb)
	}

	// Verify GET /api/v1/music/history returns the healed metadata.
	mux := http.NewServeMux()
	RegisterRoutes(mux)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/music/history", nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "I Moni Epilogi") {
		t.Fatalf("expected healed title in history response, got %d: %s", rec.Code, rec.Body.String())
	}
}

func TestYtmHomeAndPlaylistTracks(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })
	invalidateYtmHomeCache()
	t.Cleanup(invalidateYtmHomeCache)

	origPost := ytmPostFn
	defer func() { ytmPostFn = origPost }()

	// Save mock credentials so HandleYtmHome treats session as authenticated.
	if err := saveYtmCredentials("__Secure-3PAPISID=homeSid; SID=xyz", "0", "Test User"); err != nil {
		t.Fatalf("saveYtmCredentials: %v", err)
	}

	homeCalls := 0
	ytmPostFn = func(ctx context.Context, endpoint string, body map[string]any, creds *YtmCredentials) (map[string]any, error) {
		if endpoint == "browse" && body["browseId"] == "FEmusic_home" {
			homeCalls++
			return map[string]any{
				"contents": map[string]any{
					"singleColumnBrowseResultsRenderer": map[string]any{
						"tabs": []any{
							map[string]any{
								"tabRenderer": map[string]any{
									"content": map[string]any{
										"sectionListRenderer": map[string]any{
											"contents": []any{
												map[string]any{
													"musicCarouselShelfRenderer": map[string]any{
														"header": map[string]any{
															"musicCarouselShelfBasicHeaderRenderer": map[string]any{
																"title": map[string]any{
																	"runs": []any{map[string]any{"text": "Quick picks"}},
																},
															},
														},
														"contents": []any{
															makeMockResponsiveTrack("AbCdEf12345", "", "Home Song One", "Artist Alpha"),
															map[string]any{
																"musicTwoRowItemRenderer": map[string]any{
																	"navigationEndpoint": map[string]any{
																		"watchEndpoint": map[string]any{"videoId": "ZyXwVu98765"},
																	},
																	"title": map[string]any{
																		"runs": []any{map[string]any{"text": "Home Card Two"}},
																	},
																	"subtitle": map[string]any{
																		"runs": []any{
																			map[string]any{"text": "Artist Beta"},
																			map[string]any{"text": " • "},
																			map[string]any{"text": "1M views"},
																		},
																	},
																},
															},
														},
													},
												},
											},
										},
									},
								},
							},
						},
					},
				},
			}, nil
		}
		return map[string]any{}, nil
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// 1. First fetch hits mock browse endpoint and extracts both renderer types.
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/music/ytm/home", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("ytm/home status %d: %s", rec.Code, rec.Body.String())
	}
	bodyStr := rec.Body.String()
	if !strings.Contains(bodyStr, "Quick picks") ||
		!strings.Contains(bodyStr, "Home Song One") ||
		!strings.Contains(bodyStr, "Home Card Two") ||
		!strings.Contains(bodyStr, "ZyXwVu98765") {
		t.Fatalf("unexpected ytm/home response: %s", bodyStr)
	}
	if homeCalls != 1 {
		t.Fatalf("expected 1 upstream home fetch, got %d", homeCalls)
	}

	// 2. Second fetch uses cache.
	recCached := httptest.NewRecorder()
	mux.ServeHTTP(recCached, httptest.NewRequest(http.MethodGet, "/api/v1/music/ytm/home", nil))
	if recCached.Code != http.StatusOK || homeCalls != 1 {
		t.Fatalf("expected cached home response (homeCalls=1), got code=%d calls=%d", recCached.Code, homeCalls)
	}

	// 3. ?refresh=1 bypasses cache.
	recRefresh := httptest.NewRecorder()
	mux.ServeHTTP(recRefresh, httptest.NewRequest(http.MethodGet, "/api/v1/music/ytm/home?refresh=1", nil))
	if recRefresh.Code != http.StatusOK || homeCalls != 2 {
		t.Fatalf("expected refresh home fetch (homeCalls=2), got code=%d calls=%d", recRefresh.Code, homeCalls)
	}

	// 4. Playlist tracks endpoint returns rows cleanly even with NULL metadata or missing music_tracks row.
	if _, err := DB.Exec(`INSERT INTO playlists (id, name, description, is_smart, smart_type, smart_config, track_count, total_duration, created_at, updated_at) VALUES ('pl-resilient', 'My Mix', '', 0, '', '', 2, 0, 100, 100)`); err != nil {
		t.Fatalf("insert playlist: %v", err)
	}
	if _, err := DB.Exec(`INSERT INTO music_tracks (id, title, artist, album, file_path, duration, thumbnail_url) VALUES ('NullMeta001', 'Only Title', '', '', '', 0, NULL)`); err != nil {
		t.Fatalf("insert track with empty/NULL fields: %v", err)
	}
	if _, err := DB.Exec(`INSERT INTO playlist_tracks (id, playlist_id, track_id, position, added_at) VALUES ('pt-1', 'pl-resilient', 'NullMeta001', 0, 100), ('pt-2', 'pl-resilient', 'MissingRow2', 1, 101)`); err != nil {
		t.Fatalf("insert playlist_tracks: %v", err)
	}
	recPL := httptest.NewRecorder()
	mux.ServeHTTP(recPL, httptest.NewRequest(http.MethodGet, "/api/v1/music/playlists/pl-resilient/tracks", nil))
	if recPL.Code != http.StatusOK {
		t.Fatalf("playlist tracks status %d: %s", recPL.Code, recPL.Body.String())
	}
	plBody := recPL.Body.String()
	if !strings.Contains(plBody, "Only Title") || !strings.Contains(plBody, "MissingRow2") {
		t.Fatalf("expected both playlist tracks including NULL/missing rows, got: %s", plBody)
	}
}

func TestYtmConnectUpstreamAuthErrorReturns422JSON(t *testing.T) {
	origPost := ytmPostFn
	defer func() { ytmPostFn = origPost }()
	ytmPostFn = func(ctx context.Context, endpoint string, body map[string]any, creds *YtmCredentials) (map[string]any, error) {
		return nil, fmt.Errorf("innertube %s returned HTTP 401 (auth expired)", endpoint)
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	req := httptest.NewRequest(
		http.MethodPost,
		"/api/v1/music/ytm/connect",
		bytes.NewBufferString(`{"cookies":"__Secure-3PAPISID=expiredSid; SID=abc"}`),
	)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusUnprocessableEntity {
		t.Fatalf("expected 422 for upstream cookie rejection, got %d: %s", rec.Code, rec.Body.String())
	}
	if rec.Header().Get("X-Auth-Scope") != "upstream" {
		t.Fatalf("expected X-Auth-Scope: upstream, got %q", rec.Header().Get("X-Auth-Scope"))
	}
	if ct := rec.Header().Get("Content-Type"); !strings.Contains(ct, "application/json") {
		t.Fatalf("expected application/json Content-Type, got %q", ct)
	}
	var payload map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("decode error json: %v (%s)", err, rec.Body.String())
	}
	if payload["code"] != "ytm_auth_invalid" {
		t.Fatalf("expected code=ytm_auth_invalid, got %+v", payload)
	}
}
