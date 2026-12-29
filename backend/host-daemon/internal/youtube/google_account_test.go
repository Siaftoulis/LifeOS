package youtube

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

func TestYouTubeGoogleAccountAndFeeds(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })

	origPost := ytWebPostFn
	defer func() { ytWebPostFn = origPost }()

	signed := false
	SetGoogleAuthProvider(&GoogleAuthProvider{
		GetSession: func() (string, string, string, string, bool, bool) {
			return "__Secure-3PAPISID=secretSid999; SID=abc", "secretSid999", "0", "Panos (@panos)", true, true
		},
		SignOrigin: func(sapisid, origin string, now time.Time) string {
			signed = true
			return "SAPISIDHASH 1700000000_deadbeef"
		},
		MarkExpired: func(errMsg string) {},
	})
	defer SetGoogleAuthProvider(nil)

	ytWebPostFn = func(ctx context.Context, endpoint string, body map[string]any, attachAuth bool) (map[string]any, error) {
		if attachAuth {
			signed = true
		}
		if endpoint == "browse" {
			switch body["browseId"] {
			case "FEwhat_to_watch", "FEsubscriptions", "FEhistory", "VLWL", "VLLL":
				return map[string]any{
					"contents": []any{
						map[string]any{
							"videoRenderer": map[string]any{
								"videoId": "dQw4w9WgXcQ",
								"title":   map[string]any{"runs": []any{map[string]any{"text": "Test Video"}}},
								"ownerText": map[string]any{
									"runs": []any{map[string]any{
										"text": "Test Channel",
										"navigationEndpoint": map[string]any{
											"browseEndpoint": map[string]any{"browseId": "UCtest12345"},
										},
									}},
								},
								"lengthText":         map[string]any{"simpleText": "12:34"},
								"shortViewCountText": map[string]any{"simpleText": "1.2M views"},
								"publishedTimeText":  map[string]any{"simpleText": "2 days ago"},
								"thumbnail": map[string]any{
									"thumbnails": []any{
										map[string]any{"url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg", "width": float64(480)},
									},
								},
							},
						},
					},
				}, nil
			case "FEchannels":
				return map[string]any{
					"items": []any{
						map[string]any{
							"channelRenderer": map[string]any{
								"channelId":           "UCtest12345",
								"title":               map[string]any{"simpleText": "Greek Tech"},
								"subscriberCountText": map[string]any{"simpleText": "50K subscribers"},
							},
						},
					},
				}, nil
			}
		}
		if endpoint == "search" {
			return map[string]any{
				"items": []any{
					map[string]any{
						"videoRenderer": map[string]any{
							"videoId":    "H9NJenpBV2I",
							"title":      map[string]any{"simpleText": "Fallback Search Result"},
							"ownerText":  map[string]any{"simpleText": "Fallback Channel"},
							"lengthText": map[string]any{"simpleText": "4:05"},
						},
					},
				},
			}, nil
		}
		return map[string]any{}, nil
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// 1. Account status never leaks cookie values
	recStatus := httptest.NewRecorder()
	mux.ServeHTTP(recStatus, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/account-status", nil))
	if recStatus.Code != http.StatusOK {
		t.Fatalf("account-status expected 200, got %d", recStatus.Code)
	}
	if strings.Contains(recStatus.Body.String(), "secretSid999") {
		t.Fatalf("account-status leaked raw cookie")
	}
	if !strings.Contains(recStatus.Body.String(), "Panos (@panos)") {
		t.Fatalf("account-status missing label: %s", recStatus.Body.String())
	}

	// 2. Empty downloaded videos returns [] instead of null
	recVids := httptest.NewRecorder()
	mux.ServeHTTP(recVids, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/videos", nil))
	if strings.TrimSpace(recVids.Body.String()) != "[]" {
		t.Fatalf("expected [], got %q", recVids.Body.String())
	}

	// 3. All 5 feeds return parsed items
	for _, tab := range []string{"home", "subscriptions", "history", "watch_later", "liked"} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/feed?tab="+tab, nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("feed(%s) expected 200, got %d: %s", tab, rec.Code, rec.Body.String())
		}
		var out struct {
			Authenticated bool         `json:"authenticated"`
			Items         []ytFeedItem `json:"items"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
			t.Fatalf("decode feed(%s): %v", tab, err)
		}
		if !out.Authenticated || len(out.Items) != 1 || out.Items[0].Duration != 754 {
			t.Fatalf("unexpected feed(%s): %+v", tab, out)
		}
	}
	if !signed {
		t.Fatalf("expected authenticated feed requests to attach Google auth")
	}

	// 4. Subscriptions endpoint returns channel list
	recSubs := httptest.NewRecorder()
	mux.ServeHTTP(recSubs, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/subscriptions", nil))
	if recSubs.Code != http.StatusOK || !strings.Contains(recSubs.Body.String(), "Greek Tech") {
		t.Fatalf("unexpected subscriptions response: %d %s", recSubs.Code, recSubs.Body.String())
	}

	// 5. Invalid video IDs rejected on streams/stream/download
	for _, path := range []string{
		"/api/v1/youtube/streams?id=../../etc/passwd",
		"/api/v1/youtube/stream?id=bad",
	} {
		recBad := httptest.NewRecorder()
		mux.ServeHTTP(recBad, httptest.NewRequest(http.MethodGet, path, nil))
		if recBad.Code != http.StatusBadRequest {
			t.Fatalf("expected 400 for %s, got %d", path, recBad.Code)
		}
	}
	recBadDL := httptest.NewRecorder()
	mux.ServeHTTP(recBadDL, httptest.NewRequest(http.MethodPost, "/api/v1/youtube/download", strings.NewReader(`{"id":"../evil"}`)))
	if recBadDL.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for bad download id, got %d", recBadDL.Code)
	}

	// 6. Redirect host allowlist blocks arbitrary redirects
	if isAllowedVideoRedirectURL("https://evil.example.com/video.mp4") {
		t.Fatalf("expected evil redirect URL to be blocked")
	}
	if !isAllowedVideoRedirectURL("https://rr1---sn-abc.googlevideo.com/videoplayback?id=1") {
		t.Fatalf("expected googlevideo URL to be allowed")
	}

	// 7. InnerTube search fallback parses results
	items, err := innerTubeWebSearch(context.Background(), "greek music")
	if err != nil || len(items) != 1 || items[0].ID != "H9NJenpBV2I" {
		t.Fatalf("unexpected innerTubeWebSearch result: items=%+v err=%v", items, err)
	}
}

func TestYouTubeStreamsFallbackAndSignedURL(t *testing.T) {
	origBridge := bridgeStreamsFn
	origIT := innerTubeVideoFn
	origVod := ytDlpVodStreamFn
	origLive := liveHlsFallbackFn
	defer func() {
		bridgeStreamsFn = origBridge
		innerTubeVideoFn = origIT
		ytDlpVodStreamFn = origVod
		liveHlsFallbackFn = origLive
		evictCachedVideoStream("dQw4w9WgXcQ")
	}()
	evictCachedVideoStream("dQw4w9WgXcQ")

	vodCalls := 0
	bridgeStreamsFn = func(id string) (*streamMeta, error) {
		return nil, http.ErrHandlerTimeout
	}
	innerTubeVideoFn = func(ctx context.Context, id string) (*streamMeta, error) {
		return nil, http.ErrHandlerTimeout
	}
	ytDlpVodStreamFn = func(ctx context.Context, id string) (*streamMeta, error) {
		vodCalls++
		return &streamMeta{
			ID:    id,
			Title: "VOD Fallback Track",
			Mp4:   "https://rr1---sn-abc.googlevideo.com/videoplayback?id=" + id,
		}, nil
	}
	liveHlsFallbackFn = func(ctx context.Context, id string) (string, error) {
		return "", http.ErrHandlerTimeout
	}

	SetGoogleAuthProvider(&GoogleAuthProvider{
		SignStream: func(rawURL, id string, ttl time.Duration) string {
			return rawURL + "&exp=1999999999&sig=test-sig"
		},
	})
	defer SetGoogleAuthProvider(nil)

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// 1. /streams falls back to yt-dlp VOD and attaches signed stream_url
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/streams?id=dQw4w9WgXcQ", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("streams expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var meta streamMeta
	if err := json.Unmarshal(rec.Body.Bytes(), &meta); err != nil {
		t.Fatalf("decode streamMeta: %v", err)
	}
	wantStreamURL := "/api/v1/youtube/stream?id=dQw4w9WgXcQ&exp=1999999999&sig=test-sig"
	if meta.StreamURL != wantStreamURL {
		t.Fatalf("expected signed stream_url %q, got %q", wantStreamURL, meta.StreamURL)
	}

	// 2. Subsequent /stream?redirect=true hits cache (no second yt-dlp call) and redirects to googlevideo
	recRedir := httptest.NewRecorder()
	mux.ServeHTTP(recRedir, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/stream?id=dQw4w9WgXcQ&redirect=true", nil))
	if recRedir.Code != http.StatusFound {
		t.Fatalf("stream redirect expected 302, got %d", recRedir.Code)
	}
	if vodCalls != 1 {
		t.Fatalf("expected cached stream to avoid second resolve, got %d calls", vodCalls)
	}
}

func TestYouTubeStreamsReturnsJSONDiagnosticOnFailure(t *testing.T) {
	origBridge := bridgeStreamsFn
	origIT := innerTubeVideoFn
	origVod := ytDlpVodStreamFn
	origLive := liveHlsFallbackFn
	defer func() {
		bridgeStreamsFn = origBridge
		innerTubeVideoFn = origIT
		ytDlpVodStreamFn = origVod
		liveHlsFallbackFn = origLive
		evictCachedVideoStream("abcdefghijk")
	}()
	evictCachedVideoStream("abcdefghijk")

	bridgeStreamsFn = func(id string) (*streamMeta, error) {
		return nil, http.ErrHandlerTimeout
	}
	innerTubeVideoFn = func(ctx context.Context, id string) (*streamMeta, error) {
		return nil, http.ErrHandlerTimeout
	}
	ytDlpVodStreamFn = func(ctx context.Context, id string) (*streamMeta, error) {
		return nil, http.ErrAbortHandler
	}
	liveHlsFallbackFn = func(ctx context.Context, id string) (string, error) {
		return "", http.ErrHandlerTimeout
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/streams?id=abcdefghijk", nil))
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("expected 502, got %d: %s", rec.Code, rec.Body.String())
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/json" {
		t.Fatalf("expected application/json, got %q", ct)
	}
	var payload map[string]string
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("invalid json error body %q: %v", rec.Body.String(), err)
	}
	if msg := payload["error"]; msg == "" || msg == "Stream resolution failed" {
		t.Fatalf("expected detailed diagnostic error, got %q", msg)
	}
}

func TestExtractYTFeedItemsLockupViewModel(t *testing.T) {
	root := map[string]any{
		"contents": []any{
			// 2-row Home / Subscriptions / Liked style
			map[string]any{
				"richItemRenderer": map[string]any{
					"content": map[string]any{
						"lockupViewModel": map[string]any{
							"contentId":   "qzQT1K8Z0yM",
							"contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
							"contentImage": map[string]any{
								"thumbnailViewModel": map[string]any{
									"image": map[string]any{
										"sources": []any{
											map[string]any{"url": "https://i.ytimg.com/vi/qzQT1K8Z0yM/mqdefault.jpg", "width": float64(320)},
											map[string]any{"url": "https://i.ytimg.com/vi/qzQT1K8Z0yM/hq720.jpg", "width": float64(720)},
										},
									},
									"overlays": []any{
										map[string]any{
											"thumbnailBottomOverlayViewModel": map[string]any{
												"badges": []any{
													map[string]any{
														"thumbnailBadgeViewModel": map[string]any{
															"text":       "10:05",
															"badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT",
														},
													},
												},
											},
										},
									},
								},
							},
							"metadata": map[string]any{
								"lockupMetadataViewModel": map[string]any{
									"title": map[string]any{"content": "Modern Lockup Video"},
									"image": map[string]any{
										"decoratedAvatarViewModel": map[string]any{
											"rendererContext": map[string]any{
												"commandContext": map[string]any{
													"onTap": map[string]any{
														"innertubeCommand": map[string]any{
															"browseEndpoint": map[string]any{"browseId": "UCkVfrGwV-iG9bSsgCbrNPxQ"},
														},
													},
												},
											},
										},
									},
									"metadata": map[string]any{
										"contentMetadataViewModel": map[string]any{
											"metadataRows": []any{
												map[string]any{
													"metadataParts": []any{
														map[string]any{"text": map[string]any{"content": "Better Stack"}},
													},
												},
												map[string]any{
													"metadataParts": []any{
														map[string]any{"text": map[string]any{"content": "665K views"}},
														map[string]any{"text": map[string]any{"content": "11 days ago"}},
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
			// 1-row History style + LIVE badge + commandRuns channel ID
			map[string]any{
				"lockupViewModel": map[string]any{
					"contentId":   "RibW0PhIzv4",
					"contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
					"contentImage": map[string]any{
						"thumbnailViewModel": map[string]any{
							"overlays": []any{
								map[string]any{
									"thumbnailBottomOverlayViewModel": map[string]any{
										"badges": []any{
											map[string]any{
												"thumbnailBadgeViewModel": map[string]any{
													"text":       "LIVE",
													"badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE",
												},
											},
										},
									},
								},
							},
						},
					},
					"metadata": map[string]any{
						"lockupMetadataViewModel": map[string]any{
							"title": map[string]any{"content": "Live Stream"},
							"metadata": map[string]any{
								"contentMetadataViewModel": map[string]any{
									"metadataRows": []any{
										map[string]any{
											"metadataParts": []any{
												map[string]any{
													"text": map[string]any{
														"content": "Raptor",
														"commandRuns": []any{
															map[string]any{
																"onTap": map[string]any{
																	"innertubeCommand": map[string]any{
																		"browseEndpoint": map[string]any{"browseId": "UCoOmgnp3Ao2laZHtvRGdceg"},
																	},
																},
															},
														},
													},
												},
												map[string]any{"text": map[string]any{"content": "504 watching"}},
											},
										},
									},
								},
							},
						},
					},
				},
			},
			// Non-video playlist lockup must be ignored
			map[string]any{
				"lockupViewModel": map[string]any{
					"contentId":   "PL123456789",
					"contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
				},
			},
		},
	}

	items := extractYTFeedItems(root)
	if len(items) != 2 {
		t.Fatalf("expected 2 video items from lockupViewModel, got %d: %+v", len(items), items)
	}
	if items[0].ID != "qzQT1K8Z0yM" || items[0].Title != "Modern Lockup Video" ||
		items[0].Uploader != "Better Stack" || items[0].ChannelID != "UCkVfrGwV-iG9bSsgCbrNPxQ" ||
		items[0].Views != "665K views" || items[0].Published != "11 days ago" ||
		items[0].Duration != 605 || items[0].Live ||
		items[0].Thumbnail != "https://i.ytimg.com/vi/qzQT1K8Z0yM/hq720.jpg" {
		t.Fatalf("unexpected parsed 2-row lockup item: %+v", items[0])
	}
	if items[1].ID != "RibW0PhIzv4" || !items[1].Live ||
		items[1].Uploader != "Raptor" || items[1].ChannelID != "UCoOmgnp3Ao2laZHtvRGdceg" ||
		items[1].Views != "504 watching" {
		t.Fatalf("unexpected parsed live lockup item: %+v", items[1])
	}
}

func TestWriteTempNetscapeCookiesAndBridgeCooldown(t *testing.T) {
	path, err := writeTempNetscapeCookies("SID=abc123; badpair; __Secure-3PAPISID=xyz/789; empty=;\r\ninj=bad\tval")
	if err != nil {
		t.Fatalf("writeTempNetscapeCookies failed: %v", err)
	}
	defer os.Remove(path)

	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("stat cookie file: %v", err)
	}
	if perm := info.Mode().Perm(); perm != 0o600 {
		t.Fatalf("expected 0600 permissions on temp cookie file, got %o", perm)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read cookie file: %v", err)
	}
	content := string(data)
	if !strings.HasPrefix(content, "# Netscape HTTP Cookie File\n") {
		t.Fatalf("missing Netscape header: %q", content)
	}
	if !strings.Contains(content, ".youtube.com\tTRUE\t/\tTRUE\t") ||
		!strings.Contains(content, "\tSID\tabc123\n") ||
		!strings.Contains(content, "\t__Secure-3PAPISID\txyz/789\n") {
		t.Fatalf("unexpected cookie file contents: %q", content)
	}
	if strings.Contains(content, "badpair") || strings.Contains(content, "inj\t") {
		t.Fatalf("malformed cookie entries should be skipped: %q", content)
	}

	if _, err := writeTempNetscapeCookies("   "); err == nil {
		t.Fatalf("expected error on empty cookie header")
	}

	// Verify bridge cooldown skips repeated failing stat calls.
	origFailed := bridgeFailedAt
	origCooldown := bridgeCooldown
	origJar := os.Getenv("NEWPIPE_BRIDGE_JAR")
	defer func() {
		bridgeFailedAt = origFailed
		bridgeCooldown = origCooldown
		_ = os.Setenv("NEWPIPE_BRIDGE_JAR", origJar)
	}()
	bridgeFailedAt = time.Time{}
	bridgeCooldown = time.Minute
	_ = os.Setenv("NEWPIPE_BRIDGE_JAR", "/nonexistent/newpipe-bridge.jar")

	if err := ensureBridge(); err == nil || !strings.Contains(err.Error(), "jar not found") {
		t.Fatalf("expected initial jar not found error, got %v", err)
	}
	if err := ensureBridge(); err == nil || !strings.Contains(err.Error(), "cooling down") {
		t.Fatalf("expected cooldown error on second call, got %v", err)
	}
}


