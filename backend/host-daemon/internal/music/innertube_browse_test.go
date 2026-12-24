package music

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestParseInnerTubeRichSearch(t *testing.T) {
	sample := map[string]any{
		"contents": map[string]any{
			"tabbedSearchResultsRenderer": map[string]any{
				"tabs": []any{
					map[string]any{
						"tabRenderer": map[string]any{
							"content": map[string]any{
								"sectionListRenderer": map[string]any{
									"contents": []any{
										map[string]any{
											"musicCardShelfRenderer": map[string]any{
												"title": map[string]any{
													"runs": []any{
														map[string]any{
															"text": "Daft Punk",
															"navigationEndpoint": map[string]any{
																"browseEndpoint": map[string]any{
																	"browseId": "UC_daft",
																	"browseEndpointContextSupportedConfigs": map[string]any{
																		"browseEndpointContextMusicConfig": map[string]any{
																			"pageType": "MUSIC_PAGE_TYPE_ARTIST",
																		},
																	},
																},
															},
														},
													},
												},
												"subtitle": map[string]any{
													"runs": []any{
														map[string]any{"text": "Artist"},
														map[string]any{"text": " • "},
														map[string]any{"text": "20M subscribers"},
													},
												},
												"thumbnail": map[string]any{
													"musicThumbnailRenderer": map[string]any{
														"thumbnail": map[string]any{
															"thumbnails": []any{
																map[string]any{"url": "https://yt3.googleusercontent.com/avatar=w120-h120"},
															},
														},
													},
												},
											},
										},
										map[string]any{
											"musicShelfRenderer": map[string]any{
												"contents": []any{
													map[string]any{
														"musicResponsiveListItemRenderer": map[string]any{
															"playlistItemData": map[string]any{"videoId": "5NV6Rdv1a3I"},
															"flexColumns": []any{
																map[string]any{
																	"musicResponsiveListItemFlexColumnRenderer": map[string]any{
																		"text": map[string]any{
																			"runs": []any{map[string]any{"text": "Get Lucky"}},
																		},
																	},
																},
																map[string]any{
																	"musicResponsiveListItemFlexColumnRenderer": map[string]any{
																		"text": map[string]any{
																			"runs": []any{
																				map[string]any{"text": "Song"},
																				map[string]any{"text": " • "},
																				map[string]any{
																					"text": "Daft Punk",
																					"navigationEndpoint": map[string]any{
																						"browseEndpoint": map[string]any{
																							"browseId": "UC_daft",
																							"browseEndpointContextSupportedConfigs": map[string]any{
																								"browseEndpointContextMusicConfig": map[string]any{
																									"pageType": "MUSIC_PAGE_TYPE_ARTIST",
																								},
																							},
																						},
																					},
																				},
																				map[string]any{"text": " • "},
																				map[string]any{
																					"text": "Random Access Memories",
																					"navigationEndpoint": map[string]any{
																						"browseEndpoint": map[string]any{
																							"browseId": "MPREb_ram",
																							"browseEndpointContextSupportedConfigs": map[string]any{
																								"browseEndpointContextMusicConfig": map[string]any{
																									"pageType": "MUSIC_PAGE_TYPE_ALBUM",
																								},
																							},
																						},
																					},
																				},
																				map[string]any{"text": " • "},
																				map[string]any{"text": "4:08"},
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
				},
			},
		},
	}

	rich := parseInnerTubeRichSearch(sample)
	if rich.TopHit == nil || rich.TopHit.ResultType != "artist" || rich.TopHit.ID != "UC_daft" {
		t.Fatalf("expected artist top hit UC_daft, got %+v", rich.TopHit)
	}
	if len(rich.Artists) != 1 || rich.Artists[0].Name != "Daft Punk" {
		t.Fatalf("expected 1 artist Daft Punk, got %+v", rich.Artists)
	}
	if !strings.Contains(rich.Artists[0].Thumbnail, "yt3.googleusercontent.com") {
		t.Errorf("expected artist avatar URL to be preserved, got %q", rich.Artists[0].Thumbnail)
	}
	if len(rich.Tracks) != 1 {
		t.Fatalf("expected 1 track, got %d", len(rich.Tracks))
	}
	tr := rich.Tracks[0]
	if tr.ArtistID != "UC_daft" || tr.AlbumID != "MPREb_ram" || tr.Album != "Random Access Memories" {
		t.Errorf("expected linked artist/album IDs, got %+v", tr)
	}
	if tr.Duration != 248 {
		t.Errorf("expected duration 248, got %v", tr.Duration)
	}
}

func TestParseArtistAndAlbumBrowseResponses(t *testing.T) {
	artistRoot := map[string]any{
		"header": map[string]any{
			"musicImmersiveHeaderRenderer": map[string]any{
				"title": map[string]any{"runs": []any{map[string]any{"text": "Test Artist"}}},
				"description": map[string]any{"runs": []any{map[string]any{"text": "Bio text"}}},
				"subscriptionButton": map[string]any{
					"subscribeButtonRenderer": map[string]any{
						"subscriberCountText": map[string]any{"runs": []any{map[string]any{"text": "1.2M"}}},
					},
				},
			},
		},
		"contents": map[string]any{
			"singleColumnBrowseResultsRenderer": map[string]any{
				"tabs": []any{
					map[string]any{
						"tabRenderer": map[string]any{
							"content": map[string]any{
								"sectionListRenderer": map[string]any{
									"contents": []any{
										map[string]any{
											"musicShelfRenderer": map[string]any{
												"contents": []any{
													map[string]any{
														"musicResponsiveListItemRenderer": map[string]any{
															"playlistItemData": map[string]any{"videoId": "abc12345678"},
															"flexColumns": []any{
																map[string]any{
																	"musicResponsiveListItemFlexColumnRenderer": map[string]any{
																		"text": map[string]any{"runs": []any{map[string]any{"text": "Hit Song"}}},
																	},
																},
															},
														},
													},
												},
											},
										},
										map[string]any{
											"musicCarouselShelfRenderer": map[string]any{
												"header": map[string]any{
													"musicCarouselShelfBasicHeaderRenderer": map[string]any{
														"title": map[string]any{"runs": []any{map[string]any{"text": "Albums"}}},
													},
												},
												"contents": []any{
													map[string]any{
														"musicTwoRowItemRenderer": map[string]any{
															"title": map[string]any{"runs": []any{map[string]any{"text": "Debut LP"}}},
															"subtitle": map[string]any{"runs": []any{map[string]any{"text": "Album • 2024"}}},
															"navigationEndpoint": map[string]any{
																"browseEndpoint": map[string]any{
																	"browseId": "MPREb_debut",
																	"browseEndpointContextSupportedConfigs": map[string]any{
																		"browseEndpointContextMusicConfig": map[string]any{
																			"pageType": "MUSIC_PAGE_TYPE_ALBUM",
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
			},
		},
	}

	artist := parseArtistBrowseResponse("UC_test", artistRoot)
	if artist.Name != "Test Artist" || artist.Subscribers != "1.2M" || artist.Description != "Bio text" {
		t.Fatalf("unexpected artist header: %+v", artist)
	}
	if len(artist.TopSongs) != 1 || artist.TopSongs[0].Artist != "Test Artist" || artist.TopSongs[0].ArtistID != "UC_test" {
		t.Fatalf("unexpected top songs: %+v", artist.TopSongs)
	}
	if len(artist.Albums) != 1 || artist.Albums[0].ID != "MPREb_debut" || artist.Albums[0].Year != "2024" {
		t.Fatalf("unexpected albums: %+v", artist.Albums)
	}

	albumRoot := map[string]any{
		"header": map[string]any{
			"musicResponsiveHeaderRenderer": map[string]any{
				"title": map[string]any{"runs": []any{map[string]any{"text": "Debut LP"}}},
				"subtitle": map[string]any{
					"runs": []any{
						map[string]any{"text": "Album"},
						map[string]any{"text": " • "},
						map[string]any{"text": "2024"},
					},
				},
				"straplineTextOne": map[string]any{
					"runs": []any{
						map[string]any{
							"text": "Test Artist",
							"navigationEndpoint": map[string]any{
								"browseEndpoint": map[string]any{"browseId": "UC_test"},
							},
						},
					},
				},
			},
		},
		"contents": map[string]any{
			"twoColumnBrowseResultsRenderer": map[string]any{
				"secondaryContents": map[string]any{
					"sectionListRenderer": map[string]any{
						"contents": []any{
							map[string]any{
								"musicShelfRenderer": map[string]any{
									"contents": []any{
										map[string]any{
											"musicResponsiveListItemRenderer": map[string]any{
												"playlistItemData": map[string]any{"videoId": "trk12345678"},
												"flexColumns": []any{
													map[string]any{
														"musicResponsiveListItemFlexColumnRenderer": map[string]any{
															"text": map[string]any{"runs": []any{map[string]any{"text": "Track One"}}},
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

	album := parseAlbumBrowseResponse("MPREb_debut", albumRoot)
	if album.Title != "Debut LP" || album.Artist != "Test Artist" || album.ArtistID != "UC_test" || album.Year != "2024" {
		t.Fatalf("unexpected album header: %+v", album)
	}
	if album.TrackCount != 1 || album.Tracks[0].Album != "Debut LP" || album.Tracks[0].AlbumID != "MPREb_debut" {
		t.Fatalf("unexpected album tracks: %+v", album.Tracks)
	}

	// Verify Videos carousel + musicDescriptionShelfRenderer fallback (matches live WEB_REMIX responses)
	fallbackArtistRoot := map[string]any{
		"header": map[string]any{
			"musicImmersiveHeaderRenderer": map[string]any{
				"title": map[string]any{"runs": []any{map[string]any{"text": "Fallback Artist"}}},
			},
		},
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
														"title": map[string]any{"runs": []any{map[string]any{"text": "Videos"}}},
													},
												},
												"contents": []any{
													map[string]any{
														"musicTwoRowItemRenderer": map[string]any{
															"title": map[string]any{"runs": []any{map[string]any{"text": "Live Hit"}}},
															"navigationEndpoint": map[string]any{
																"watchEndpoint": map[string]any{"videoId": "vid98765432"},
															},
														},
													},
												},
											},
										},
										map[string]any{
											"musicDescriptionShelfRenderer": map[string]any{
												"description": map[string]any{"runs": []any{map[string]any{"text": "Shelf bio text"}}},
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
	fb := parseArtistBrowseResponse("UC_fb", fallbackArtistRoot)
	if fb.Description != "Shelf bio text" {
		t.Fatalf("expected shelf bio text, got %q", fb.Description)
	}
	if len(fb.TopSongs) != 1 || fb.TopSongs[0].ID != "vid98765432" {
		t.Fatalf("expected Videos carousel fallback song, got %+v", fb.TopSongs)
	}
	if !isCompilationJunk("Daft Punk Greatest Hits Full Album 2022", "daft punk") {
		t.Fatalf("expected full album compilation to be filtered")
	}
}

func TestParseFullArtistAndPlaylistBrowse(t *testing.T) {
	artistRoot := map[string]any{
		"header": map[string]any{
			"musicImmersiveHeaderRenderer": map[string]any{
				"title":                map[string]any{"runs": []any{map[string]any{"text": "Daft Punk"}}},
				"monthlyListenerCount": map[string]any{"runs": []any{map[string]any{"text": "72.4M monthly audience"}}},
				"subscriptionButton": map[string]any{
					"subscribeButtonRenderer": map[string]any{
						"channelId":           "UC_channel",
						"subscriberCountText": map[string]any{"runs": []any{map[string]any{"text": "7.24M"}}},
					},
				},
				"startRadioButton": map[string]any{
					"buttonRenderer": map[string]any{
						"navigationEndpoint": map[string]any{
							"watchEndpoint": map[string]any{"playlistId": "RDEM_daft"},
						},
					},
				},
			},
		},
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
														"title": map[string]any{"runs": []any{map[string]any{"text": "Videos"}}},
													},
												},
												"contents": []any{
													map[string]any{
														"musicTwoRowItemRenderer": map[string]any{
															"title":    map[string]any{"runs": []any{map[string]any{"text": "One More Time"}}},
															"subtitle": map[string]any{"runs": []any{map[string]any{"text": "Daft Punk • 629M views"}}},
															"navigationEndpoint": map[string]any{
																"watchEndpoint": map[string]any{"videoId": "FGBhQbmPwH8"},
															},
														},
													},
												},
											},
										},
										map[string]any{
											"musicCarouselShelfRenderer": map[string]any{
												"header": map[string]any{
													"musicCarouselShelfBasicHeaderRenderer": map[string]any{
														"title": map[string]any{"runs": []any{map[string]any{"text": "Live performances"}}},
													},
												},
												"contents": []any{
													map[string]any{
														"musicTwoRowItemRenderer": map[string]any{
															"title":    map[string]any{"runs": []any{map[string]any{"text": "Alive 2007"}}},
															"subtitle": map[string]any{"runs": []any{map[string]any{"text": "Daft Punk • 36M views"}}},
															"navigationEndpoint": map[string]any{
																"watchEndpoint": map[string]any{"videoId": "x5__Ogi4Tek"},
															},
														},
													},
												},
											},
										},
										map[string]any{
											"musicCarouselShelfRenderer": map[string]any{
												"header": map[string]any{
													"musicCarouselShelfBasicHeaderRenderer": map[string]any{
														"title": map[string]any{"runs": []any{map[string]any{"text": "Playlists by Daft Punk"}}},
													},
												},
												"contents": []any{
													map[string]any{
														"musicTwoRowItemRenderer": map[string]any{
															"title":    map[string]any{"runs": []any{map[string]any{"text": "Discovery (Full)"}}},
															"subtitle": map[string]any{"runs": []any{map[string]any{"text": "Playlist • Daft Punk • 21M views"}}},
															"navigationEndpoint": map[string]any{
																"browseEndpoint": map[string]any{
																	"browseId": "VLPL_disc",
																	"browseEndpointContextSupportedConfigs": map[string]any{
																		"browseEndpointContextMusicConfig": map[string]any{
																			"pageType": "MUSIC_PAGE_TYPE_PLAYLIST",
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
											"musicCarouselShelfRenderer": map[string]any{
												"header": map[string]any{
													"musicCarouselShelfBasicHeaderRenderer": map[string]any{
														"title": map[string]any{"runs": []any{map[string]any{"text": "Featured on"}}},
													},
												},
												"contents": []any{
													map[string]any{
														"musicTwoRowItemRenderer": map[string]any{
															"title":    map[string]any{"runs": []any{map[string]any{"text": "Electronic Classics"}}},
															"subtitle": map[string]any{"runs": []any{map[string]any{"text": "Playlist • YouTube Music • 4M views"}}},
															"navigationEndpoint": map[string]any{
																"browseEndpoint": map[string]any{
																	"browseId": "VLPL_feat",
																	"browseEndpointContextSupportedConfigs": map[string]any{
																		"browseEndpointContextMusicConfig": map[string]any{
																			"pageType": "MUSIC_PAGE_TYPE_PLAYLIST",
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
											"musicDescriptionShelfRenderer": map[string]any{
												"subheader":   map[string]any{"runs": []any{map[string]any{"text": "6,128,496,727 views"}}},
												"description": map[string]any{"runs": []any{map[string]any{"text": "French duo."}}},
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

	d := parseArtistBrowseResponse("UC_daft", artistRoot)
	if d.MonthlyAudience != "72.4M monthly audience" || d.TotalViews != "6,128,496,727 views" {
		t.Fatalf("unexpected stats: audience=%q views=%q", d.MonthlyAudience, d.TotalViews)
	}
	if d.RadioPlaylistID != "RDEM_daft" || d.ChannelID != "UC_channel" {
		t.Fatalf("unexpected ids: radio=%q channel=%q", d.RadioPlaylistID, d.ChannelID)
	}
	if len(d.Videos) != 1 || d.Videos[0].ID != "FGBhQbmPwH8" {
		t.Fatalf("unexpected videos: %+v", d.Videos)
	}
	if len(d.LivePerformances) != 1 || d.LivePerformances[0].ID != "x5__Ogi4Tek" {
		t.Fatalf("unexpected live: %+v", d.LivePerformances)
	}
	if len(d.Playlists) != 1 || d.Playlists[0].ID != "VLPL_disc" || d.Playlists[0].Author != "Daft Punk" || d.Playlists[0].Views != "21M views" {
		t.Fatalf("unexpected playlists: %+v", d.Playlists)
	}
	if len(d.FeaturedOn) != 1 || d.FeaturedOn[0].ID != "VLPL_feat" {
		t.Fatalf("unexpected featured_on: %+v", d.FeaturedOn)
	}
	if len(d.TopSongs) != 2 {
		t.Fatalf("expected TopSongs fallback to combine video+live (2), got %d", len(d.TopSongs))
	}

	// Verify playlist browse parsing via musicPlaylistShelfRenderer + secondSubtitle.
	plRoot := map[string]any{
		"contents": map[string]any{
			"twoColumnBrowseResultsRenderer": map[string]any{
				"tabs": []any{
					map[string]any{
						"tabRenderer": map[string]any{
							"content": map[string]any{
								"sectionListRenderer": map[string]any{
									"contents": []any{
										map[string]any{
											"musicResponsiveHeaderRenderer": map[string]any{
												"title":          map[string]any{"runs": []any{map[string]any{"text": "Discovery (Full)"}}},
												"subtitle":       map[string]any{"runs": []any{map[string]any{"text": "Playlist"}, map[string]any{"text": " • "}, map[string]any{"text": "2026"}}},
												"secondSubtitle": map[string]any{"runs": []any{map[string]any{"text": "21M views • 1 track"}}},
											},
										},
									},
								},
							},
						},
					},
				},
				"secondaryContents": map[string]any{
					"sectionListRenderer": map[string]any{
						"contents": []any{
							map[string]any{
								"musicPlaylistShelfRenderer": map[string]any{
									"contents": []any{
										map[string]any{
											"musicResponsiveListItemRenderer": map[string]any{
												"playlistItemData": map[string]any{"videoId": "FGBhQbmPwH8"},
												"flexColumns": []any{
													map[string]any{
														"musicResponsiveListItemFlexColumnRenderer": map[string]any{
															"text": map[string]any{"runs": []any{map[string]any{"text": "One More Time"}}},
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

	pl := parseAlbumBrowseResponse("VLPL_disc", plRoot)
	if pl.Type != "Playlist" || pl.Description != "21M views • 1 track" || pl.TrackCount != 1 {
		t.Fatalf("unexpected playlist browse detail: %+v", pl)
	}
}

func TestStartBackgroundStreamPrefetch(t *testing.T) {
	tmp := t.TempDir()
	t.Chdir(tmp)

	payload := make([]byte, streamCacheMinFileBytes+4096)
	copy(payload[4:8], []byte("ftyp"))
	for i := 8; i < len(payload); i++ {
		payload[i] = byte(i % 251)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "audio/mp4")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(payload)
	}))
	defer srv.Close()

	origClient := upstreamHTTPClient
	upstreamHTTPClient = srv.Client()
	defer func() { upstreamHTTPClient = origClient }()

	StartBackgroundStreamPrefetch("prefetch123", StreamCacheItem{
		URL:        srv.URL,
		StreamType: "mp4a",
		ExpiresAt:  time.Now().Add(time.Hour),
	})

	finalPath := filepath.Join(getCacheDir(), "prefetch123.mp4")
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if _, ok := cachedStreamFileUsable(finalPath); ok {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	b, _ := json.Marshal(struct{ Dir string }{getCacheDir()})
	t.Fatalf("expected prefetched file at %s (info=%s)", finalPath, string(b))
}
