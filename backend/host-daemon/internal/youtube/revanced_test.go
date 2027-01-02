package youtube

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestBridgeCallNilBodyDoesNotPanic(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/health":
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte("ok"))
		case "/streams":
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(streamMeta{
				ID:    r.URL.Query().Get("id"),
				Title: "Releasing My AI Model",
				Mp4:   "https://rr1---sn.googlevideo.com/videoplayback?id=pewdiepie",
			})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()

	origBase := bridgeBaseURL
	origFailed := bridgeFailedAt
	bridgeBaseURL = srv.URL
	bridgeFailedAt = time.Time{}
	defer func() {
		bridgeBaseURL = origBase
		bridgeFailedAt = origFailed
	}()

	meta, err := bridgeStreams("dQw4w9WgXcQ")
	if err != nil {
		t.Fatalf("bridgeStreams with nil body failed: %v", err)
	}
	if meta == nil || meta.Title != "Releasing My AI Model" || meta.Mp4 == "" {
		t.Fatalf("unexpected bridgeStreams result: %+v", meta)
	}
}

func TestParseInnerTubeVideoPayloadMultiQualityAndCaptions(t *testing.T) {
	payload := map[string]any{
		"playabilityStatus": map[string]any{"status": "OK"},
		"videoDetails": map[string]any{
			"title":         "Releasing My AI Model",
			"author":        "PewDiePie",
			"lengthSeconds": "1142",
		},
		"streamingData": map[string]any{
			"hlsManifestUrl": "https://manifest.googlevideo.com/api/manifest/hls_variant/index.m3u8",
			"formats": []any{
				map[string]any{
					"itag":     float64(22),
					"height":   float64(720),
					"mimeType": `video/mp4; codecs="avc1.64001F, mp4a.40.2"`,
					"url":      "https://rr1---sn.googlevideo.com/videoplayback?itag=22",
				},
				map[string]any{
					"itag":     float64(18),
					"height":   float64(360),
					"mimeType": `video/mp4; codecs="avc1.42001E, mp4a.40.2"`,
					"url":      "https://rr1---sn.googlevideo.com/videoplayback?itag=18",
				},
			},
			"adaptiveFormats": []any{
				map[string]any{
					"itag":     float64(140),
					"bitrate":  float64(130000),
					"mimeType": `audio/mp4; codecs="mp4a.40.2"`,
					"url":      "https://rr1---sn.googlevideo.com/videoplayback?itag=140",
				},
			},
		},
		"captions": map[string]any{
			"playerCaptionsTracklistRenderer": map[string]any{
				"captionTracks": []any{
					map[string]any{
						"languageCode": "en",
						"name":         map[string]any{"simpleText": "English"},
						"baseUrl":      "https://www.youtube.com/api/timedtext?v=dQw4w9WgXcQ&lang=en",
					},
					map[string]any{
						"languageCode": "evil",
						"name":         map[string]any{"simpleText": "Bad"},
						"baseUrl":      "https://evil.example.com/api/timedtext",
					},
				},
			},
		},
	}

	meta, err := parseInnerTubeVideoPayload("dQw4w9WgXcQ", payload, false)
	if err != nil {
		t.Fatalf("parseInnerTubeVideoPayload error: %v", err)
	}
	if meta.Duration != 1142 || meta.Hls == "" || meta.Mp4 == "" || meta.AudioURL == "" {
		t.Fatalf("missing expected fields: %+v", meta)
	}
	if len(meta.Qualities) != 4 { // Auto HLS, 720p, 360p, Audio only
		t.Fatalf("expected 4 qualities, got %d: %+v", len(meta.Qualities), meta.Qualities)
	}
	if len(meta.Captions) != 1 || meta.Captions[0].LangCode != "en" {
		t.Fatalf("expected 1 trusted caption track, got %+v", meta.Captions)
	}
}

func TestHandleWatchCommentsAndChannel(t *testing.T) {
	origPost := ytWebPostFn
	defer func() { ytWebPostFn = origPost }()

	ytWebPostFn = func(ctx context.Context, endpoint string, body map[string]any, attachAuth bool) (map[string]any, error) {
		if endpoint == "next" && body["videoId"] == "dQw4w9WgXcQ" {
			return map[string]any{
				"contents": map[string]any{
					"twoColumnWatchNextResults": map[string]any{
						"results": map[string]any{
							"results": map[string]any{
								"contents": []any{
									map[string]any{
										"videoPrimaryInfoRenderer": map[string]any{
											"title": map[string]any{"runs": []any{map[string]any{"text": "Releasing My AI Model"}}},
											"viewCount": map[string]any{
												"videoViewCountRenderer": map[string]any{
													"viewCount":      map[string]any{"simpleText": "2,450,123 views"},
													"shortViewCount": map[string]any{"simpleText": "2.4M views"},
												},
											},
											"dateText": map[string]any{"simpleText": "Dec 31, 2026"},
											"videoActions": map[string]any{
												"segmentedLikeDislikeButtonViewModel": map[string]any{
													"likeButtonViewModel": map[string]any{
														"likeButtonViewModel": map[string]any{
															"toggleButtonViewModel": map[string]any{
																"toggleButtonViewModel": map[string]any{
																	"isToggled": true,
																	"defaultButtonViewModel": map[string]any{
																		"buttonViewModel": map[string]any{"title": "215K"},
																	},
																},
															},
														},
													},
												},
											},
										},
									},
									map[string]any{
										"videoSecondaryInfoRenderer": map[string]any{
											"owner": map[string]any{
												"videoOwnerRenderer": map[string]any{
													"title": map[string]any{
														"runs": []any{map[string]any{
															"text": "PewDiePie",
															"navigationEndpoint": map[string]any{
																"browseEndpoint": map[string]any{"browseId": "UC-lHJZR3Gqxm24_Vd_AJ5Yw"},
															},
														}},
													},
													"subscriberCountText": map[string]any{"simpleText": "110M subscribers"},
												},
											},
											"attributedDescription": map[string]any{
												"content": "Check out my local model!\n0:00 Intro\n2:15 Training Setup\n10:30 Benchmarks",
											},
										},
									},
									map[string]any{
										"itemSectionRenderer": map[string]any{
											"sectionIdentifier": "comment-item-section",
											"contents": []any{
												map[string]any{
													"continuationItemRenderer": map[string]any{
														"continuationEndpoint": map[string]any{
															"continuationCommand": map[string]any{"token": "COMMENTS_TOK_1"},
														},
													},
												},
											},
										},
									},
								},
							},
						},
						"secondaryResults": map[string]any{
							"secondaryResults": map[string]any{
								"results": []any{
									map[string]any{
										"compactVideoRenderer": map[string]any{
											"videoId":            "H9NJenpBV2I",
											"title":              map[string]any{"simpleText": "Next Related Video"},
											"shortBylineText":    map[string]any{"simpleText": "Related Channel"},
											"lengthText":         map[string]any{"simpleText": "8:45"},
											"shortViewCountText": map[string]any{"simpleText": "320K views"},
										},
									},
								},
							},
						},
					},
				},
			}, nil
		}
		if endpoint == "next" && body["continuation"] == "COMMENTS_TOK_1" {
			return map[string]any{
				"frameworkUpdates": map[string]any{
					"entityBatchUpdate": map[string]any{
						"mutations": []any{
							map[string]any{
								"payload": map[string]any{
									"commentEntityPayload": map[string]any{
										"properties": map[string]any{
											"commentId":     "Ugx123",
											"content":       map[string]any{"content": "This is awesome!"},
											"publishedTime": "1 hour ago",
										},
										"author": map[string]any{
											"displayName":        "@viewer",
											"avatarThumbnailUrl": "https://yt3.ggpht.com/a.jpg",
											"channelId":          "UCviewer123456",
											"isCreator":          false,
										},
										"toolbar": map[string]any{
											"likeCountNotliked": "4.2K",
											"replyCount":        "12",
										},
									},
								},
							},
						},
					},
				},
			}, nil
		}
		if endpoint == "browse" && body["browseId"] == "UC-lHJZR3Gqxm24_Vd_AJ5Yw" {
			return map[string]any{
				"metadata": map[string]any{
					"channelMetadataRenderer": map[string]any{
						"title":       "PewDiePie",
						"description": "I make videos.",
					},
				},
				"contents": []any{
					map[string]any{
						"shortsLockupViewModel": map[string]any{
							"onTap": map[string]any{
								"innertubeCommand": map[string]any{
									"reelWatchEndpoint": map[string]any{"videoId": "Sh0rtId1234"},
								},
							},
							"overlayMetadata": map[string]any{
								"primaryText":   map[string]any{"content": "Quick Short"},
								"secondaryText": map[string]any{"content": "1.1M views"},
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

	// 1. /watch
	recW := httptest.NewRecorder()
	mux.ServeHTTP(recW, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/watch?id=dQw4w9WgXcQ", nil))
	if recW.Code != http.StatusOK {
		t.Fatalf("watch failed: %d %s", recW.Code, recW.Body.String())
	}
	var wd ytWatchDetails
	if err := json.Unmarshal(recW.Body.Bytes(), &wd); err != nil {
		t.Fatalf("decode watch: %v", err)
	}
	if wd.Title != "Releasing My AI Model" || wd.ChannelID != "UC-lHJZR3Gqxm24_Vd_AJ5Yw" || wd.LikeCount != "215K" || wd.LikeStatus != "LIKE" {
		t.Fatalf("unexpected watch details: %+v", wd)
	}
	if len(wd.Chapters) != 3 || wd.Chapters[1].StartSec != 135 || wd.Chapters[1].Title != "Training Setup" {
		t.Fatalf("unexpected parsed chapters: %+v", wd.Chapters)
	}
	if len(wd.Related) != 1 || wd.Related[0].ID != "H9NJenpBV2I" {
		t.Fatalf("unexpected related videos: %+v", wd.Related)
	}
	if wd.CommentsToken != "COMMENTS_TOK_1" {
		t.Fatalf("expected comments token, got %q", wd.CommentsToken)
	}

	// 2. /comments
	recC := httptest.NewRecorder()
	mux.ServeHTTP(recC, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/comments?id=dQw4w9WgXcQ", nil))
	if recC.Code != http.StatusOK {
		t.Fatalf("comments failed: %d %s", recC.Code, recC.Body.String())
	}
	var cResp struct {
		Comments []ytComment `json:"comments"`
	}
	if err := json.Unmarshal(recC.Body.Bytes(), &cResp); err != nil {
		t.Fatalf("decode comments: %v", err)
	}
	if len(cResp.Comments) != 1 || cResp.Comments[0].Text != "This is awesome!" || cResp.Comments[0].Likes != "4.2K" {
		t.Fatalf("unexpected comments: %+v", cResp.Comments)
	}

	// 3. /channel + Shorts detection
	recCh := httptest.NewRecorder()
	mux.ServeHTTP(recCh, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/channel?id=UC-lHJZR3Gqxm24_Vd_AJ5Yw&tab=shorts", nil))
	if recCh.Code != http.StatusOK {
		t.Fatalf("channel failed: %d %s", recCh.Code, recCh.Body.String())
	}
	var ch ytChannelPage
	if err := json.Unmarshal(recCh.Body.Bytes(), &ch); err != nil {
		t.Fatalf("decode channel: %v", err)
	}
	if ch.Title != "PewDiePie" || len(ch.Items) != 1 || !ch.Items[0].IsShort || ch.Items[0].ID != "Sh0rtId1234" {
		t.Fatalf("unexpected channel page: %+v", ch)
	}
}

func TestHandleSponsorBlockRYDSuggestAndCaptions(t *testing.T) {
	var sbHits, rydHits atomic.Int32
	extSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasPrefix(r.URL.Path, "/api/skipSegments"):
			sbHits.Add(1)
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`[{"UUID":"seg1","category":"sponsor","actionType":"skip","segment":[30.5,62.0]}]`))
		case strings.HasPrefix(r.URL.Path, "/votes"):
			rydHits.Add(1)
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"likes":120000,"dislikes":1540,"rating":4.94,"viewCount":2400000}`))
		case strings.HasPrefix(r.URL.Path, "/complete/search"):
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`["pewdiepie",["pewdiepie ai","pewdiepie minecraft"]]`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer extSrv.Close()

	origSB, origRYD, origSug := sponsorBlockBaseURL, rydBaseURL, suggestBaseURL
	sponsorBlockBaseURL = extSrv.URL
	rydBaseURL = extSrv.URL
	suggestBaseURL = extSrv.URL
	defer func() {
		sponsorBlockBaseURL = origSB
		rydBaseURL = origRYD
		suggestBaseURL = origSug
		sbCacheMu.Lock()
		delete(sbCache, "dQw4w9WgXcQ")
		sbCacheMu.Unlock()
		rydCacheMu.Lock()
		delete(rydCache, "dQw4w9WgXcQ")
		rydCacheMu.Unlock()
	}()

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// SponsorBlock fetch + cache hit
	for i := 0; i < 2; i++ {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/sponsorblock?id=dQw4w9WgXcQ", nil))
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"category":"sponsor"`) {
			t.Fatalf("sponsorblock attempt %d failed: %d %s", i, rec.Code, rec.Body.String())
		}
	}
	if sbHits.Load() != 1 {
		t.Fatalf("expected SponsorBlock cache hit, got %d upstream hits", sbHits.Load())
	}

	// RYD fetch + cache hit
	for i := 0; i < 2; i++ {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/ryd?id=dQw4w9WgXcQ", nil))
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"dislikes":1540`) {
			t.Fatalf("ryd attempt %d failed: %d %s", i, rec.Code, rec.Body.String())
		}
	}
	if rydHits.Load() != 1 {
		t.Fatalf("expected RYD cache hit, got %d upstream hits", rydHits.Load())
	}

	// Suggest
	recSug := httptest.NewRecorder()
	mux.ServeHTTP(recSug, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/suggest?q=pewdiepie", nil))
	if recSug.Code != http.StatusOK || !strings.Contains(recSug.Body.String(), "pewdiepie ai") {
		t.Fatalf("suggest failed: %d %s", recSug.Code, recSug.Body.String())
	}

	// Captions SSRF check + parser tests
	recBadCap := httptest.NewRecorder()
	mux.ServeHTTP(recBadCap, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/captions?url=https://127.0.0.1:8080/secret", nil))
	if recBadCap.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 on untrusted caption URL, got %d", recBadCap.Code)
	}
	cues := parseCaptionJSON3([]byte(`{"events":[{"tStartMs":1000,"dDurationMs":2000,"segs":[{"utf8":"Hello "},{"utf8":"world"}]}]}`))
	if len(cues) != 1 || cues[0].Text != "Hello world" || cues[0].EndMs != 3000 {
		t.Fatalf("unexpected json3 cues: %+v", cues)
	}
	xmlCues := parseCaptionXML([]byte(`<transcript><text start="1.5" dur="2.0">Hi &amp; welcome</text></transcript>`))
	if len(xmlCues) != 1 || xmlCues[0].Text != "Hi & welcome" || xmlCues[0].StartMs != 1500 {
		t.Fatalf("unexpected xml cues: %+v", xmlCues)
	}
}

func TestHandleActionGracefulAuthFallback(t *testing.T) {
	mux := http.NewServeMux()
	RegisterRoutes(mux)

	SetGoogleAuthProvider(nil)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/api/v1/youtube/action", strings.NewReader(`{"action":"like","id":"dQw4w9WgXcQ"}`)))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"synced":false`) {
		t.Fatalf("expected graceful unsynced ok when signed out, got %d %s", rec.Code, rec.Body.String())
	}
}

func TestFeedDeterministicOrderShortsAdsAndChips(t *testing.T) {
	root := map[string]any{
		"contents": map[string]any{
			"twoColumnBrowseResultsRenderer": map[string]any{
				"tabs": []any{
					map[string]any{
						"tabRenderer": map[string]any{
							"content": map[string]any{
								"richGridRenderer": map[string]any{
									"header": map[string]any{
										"feedFilterChipBarRenderer": map[string]any{
											"contents": []any{
												map[string]any{"chipCloudChipRenderer": map[string]any{"text": map[string]any{"simpleText": "Custom feed"}}},
												map[string]any{"chipCloudChipRenderer": map[string]any{"text": map[string]any{"simpleText": "All"}}},
												map[string]any{
													"chipCloudChipRenderer": map[string]any{
														"text": map[string]any{"simpleText": "Gaming"},
														"navigationEndpoint": map[string]any{
															"continuationCommand": map[string]any{"token": "GAME_TOK"},
														},
													},
												},
												map[string]any{"chipCloudChipRenderer": map[string]any{"text": map[string]any{"simpleText": "DeadChipNoToken"}}},
											},
										},
									},
									"contents": []any{
										// Ad slot must be dropped completely
										map[string]any{
											"richItemRenderer": map[string]any{
												"content": map[string]any{
													"adSlotRenderer": map[string]any{
														"videoRenderer": map[string]any{
															"videoId": "AdVide00001",
															"title":   map[string]any{"simpleText": "Buy Now Ad"},
														},
													},
												},
											},
										},
										// Shorts shelf using 2026/2027 thumbnailViewModel nesting & secondRow metadataParts
										map[string]any{
											"richSectionRenderer": map[string]any{
												"content": map[string]any{
													"richShelfRenderer": map[string]any{
														"contents": []any{
															map[string]any{
																"shortsLockupViewModel": map[string]any{
																	"entityId":          "shorts-shelf-item-bzdw_TUl-QI",
																	"accessibilityText": "Cool Short, 2.3K views, 14h ago - play Short",
																	"onTap": map[string]any{
																		"innertubeCommand": map[string]any{
																			"reelWatchEndpoint": map[string]any{"videoId": "bzdw_TUl-QI"},
																		},
																	},
																	"overlayMetadata": map[string]any{
																		"primaryText": map[string]any{"content": "Cool Short"},
																		"secondRow": map[string]any{
																			"metadataParts": []any{
																				map[string]any{"text": map[string]any{"content": "2.3K views · 14h ago"}},
																			},
																		},
																	},
																	"thumbnailViewModel": map[string]any{
																		"thumbnailViewModel": map[string]any{
																			"image": map[string]any{
																				"sources": []any{
																					map[string]any{"url": "https://i.ytimg.com/vi/bzdw_TUl-QI/hqdefault.jpg", "width": float64(480), "height": float64(360)},
																					map[string]any{"url": "https://i.ytimg.com/vi/bzdw_TUl-QI/sardefault.jpg", "width": float64(405), "height": float64(720)},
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
										// Regular video with members/watched/mix flags
										map[string]any{
											"richItemRenderer": map[string]any{
												"content": map[string]any{
													"videoRenderer": map[string]any{
														"videoId":            "49tQU4oochw",
														"title":              map[string]any{"simpleText": "Regular Long Video"},
														"ownerText":          map[string]any{"simpleText": "PewDiePie"},
														"lengthText":         map[string]any{"simpleText": "20:10"},
														"shortViewCountText": map[string]any{"simpleText": "1.5M views"},
														"publishedTimeText":  map[string]any{"simpleText": "1 day ago"},
														"badges": []any{
															map[string]any{"metadataBadgeRenderer": map[string]any{"label": "Members only"}},
														},
														"thumbnailOverlays": []any{
															map[string]any{"thumbnailOverlayResumePlaybackRenderer": map[string]any{"percentDurationWatched": float64(95)}},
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
	}

	videos, shorts := extractYTFeedAndShorts(root)
	if len(videos) != 1 || videos[0].ID != "49tQU4oochw" {
		t.Fatalf("expected 1 regular video (ads stripped, shorts separated), got %+v", videos)
	}
	if !videos[0].IsMembersOnly || !videos[0].IsWatched {
		t.Fatalf("expected members-only & watched flags, got %+v", videos[0])
	}
	if len(shorts) != 1 || shorts[0].ID != "bzdw_TUl-QI" {
		t.Fatalf("expected 1 short, got %+v", shorts)
	}
	if !strings.Contains(shorts[0].Thumbnail, "sardefault.jpg") {
		t.Fatalf("expected 9:16 portrait sardefault thumbnail, got %q", shorts[0].Thumbnail)
	}
	if shorts[0].Views != "2.3K views · 14h ago" {
		t.Fatalf("expected views from secondRow.metadataParts, got %q", shorts[0].Views)
	}

	chips := extractYTFeedChips(root)
	if len(chips) != 2 || chips[0].Label != "All" || chips[1].Label != "Gaming" {
		t.Fatalf("expected [All, Gaming] with Custom feed & empty chips dropped, got %+v", chips)
	}
}

func TestHandleDeArrow(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{
			"titles": [{"title": ">Clean Non-Clickbait Title", "original": false, "votes": 3, "locked": false}],
			"thumbnails": [{"timestamp": 42.5, "original": false, "votes": 2, "locked": false}]
		}`))
	}))
	defer srv.Close()

	origSB := sponsorBlockBaseURL
	sponsorBlockBaseURL = srv.URL
	defer func() {
		sponsorBlockBaseURL = origSB
		deArrowCacheMu.Lock()
		delete(deArrowCache, "dQw4w9WgXcQ")
		deArrowCacheMu.Unlock()
	}()

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	for i := 0; i < 2; i++ {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/youtube/dearrow?id=dQw4w9WgXcQ", nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("dearrow expected 200, got %d", rec.Code)
		}
		if !strings.Contains(rec.Body.String(), "Clean Non-Clickbait Title") || !strings.Contains(rec.Body.String(), "dearrow-thumb.ajay.app") {
			t.Fatalf("unexpected dearrow response: %s", rec.Body.String())
		}
	}
	if hits.Load() != 1 {
		t.Fatalf("expected DeArrow cache hit, got %d upstream calls", hits.Load())
	}
}

func TestParsePaidAndPremiumDetection(t *testing.T) {
	paidRenderer := map[string]any{
		"videoId": "paidMovie01",
		"title":   map[string]any{"simpleText": "Dune: Part Two"},
		"badges": []any{
			map[string]any{
				"metadataBadgeRenderer": map[string]any{
					"style": "BADGE_STYLE_TYPE_YPC",
					"label": "Buy or rent",
				},
			},
		},
	}
	paidItem, ok := parseYTVideoRenderer(paidRenderer)
	if !ok || !paidItem.IsPaid {
		t.Fatalf("expected paid movie videoRenderer to set IsPaid=true, got ok=%v item=%+v", ok, paidItem)
	}

	premiumRenderer := map[string]any{
		"videoId": "premShow001",
		"title":   map[string]any{"simpleText": "Originals Special"},
		"badges": []any{
			map[string]any{
				"metadataBadgeRenderer": map[string]any{
					"label": "YouTube Premium",
				},
			},
		},
	}
	premItem, ok := parseYTVideoRenderer(premiumRenderer)
	if !ok || !premItem.IsPremium {
		t.Fatalf("expected premium videoRenderer to set IsPremium=true, got ok=%v item=%+v", ok, premItem)
	}

	lockupPaid := map[string]any{
		"contentId": "lockPaid001",
		"metadata": map[string]any{
			"lockupMetadataViewModel": map[string]any{
				"title": map[string]any{"content": "Paid Documentary"},
				"metadata": map[string]any{
					"contentMetadataViewModel": map[string]any{
						"metadataRows": []any{
							map[string]any{
								"metadataParts": []any{
									map[string]any{
										"text": map[string]any{"content": "Buy or rent · From $3.99"},
									},
								},
							},
						},
					},
				},
			},
		},
	}
	lpItem, ok := parseYTLockupViewModel(lockupPaid)
	if !ok || !lpItem.IsPaid {
		t.Fatalf("expected lockupViewModel paid detection IsPaid=true, got ok=%v item=%+v", ok, lpItem)
	}

	lockupMembers := map[string]any{
		"contentId": "lockMemb001",
		"metadata": map[string]any{
			"lockupMetadataViewModel": map[string]any{
				"title": map[string]any{"content": "Member Q&A"},
				"metadata": map[string]any{
					"contentMetadataViewModel": map[string]any{
						"metadataRows": []any{
							map[string]any{
								"metadataParts": []any{
									map[string]any{
										"text": map[string]any{"content": "Members only"},
									},
								},
							},
						},
					},
				},
			},
		},
	}
	lmItem, ok := parseYTLockupViewModel(lockupMembers)
	if !ok || !lmItem.IsMembersOnly {
		t.Fatalf("expected lockupViewModel members-only detection IsMembersOnly=true, got ok=%v item=%+v", ok, lmItem)
	}
}


