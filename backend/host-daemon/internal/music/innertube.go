package music

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

var innerTubeHTTPClient = &http.Client{
	Timeout: 10 * time.Second,
}

// SearchInnerTube executes a direct HTTP InnerTube WEB_REMIX search against YouTube Music,
// parsing responsive list items and card shelves with sub-second latency and zero CLI processes.
func SearchInnerTube(ctx context.Context, query string) ([]SearchResult, error) {
	query = strings.TrimSpace(query)
	if query == "" {
		return []SearchResult{}, nil
	}

	payload := map[string]any{
		"context": map[string]any{
			"client": map[string]any{
				"clientName":    "WEB_REMIX",
				"clientVersion": "1.20240101.01.00",
				"hl":            "en",
				"gl":            "US",
			},
		},
		"query": query,
	}

	bodyBytes, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("marshal search payload: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://music.youtube.com/youtubei/v1/search?prettyPrint=false", bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, fmt.Errorf("create search request: %w", err)
	}

	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:128.0) Gecko/20100101 Firefox/128.0")
	req.Header.Set("Referer", "https://music.youtube.com/")
	req.Header.Set("Origin", "https://music.youtube.com")

	resp, err := innerTubeHTTPClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("innertube search request failed: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("innertube search returned status %d", resp.StatusCode)
	}

	respData, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("read innertube response: %w", err)
	}

	var root map[string]any
	if err := json.Unmarshal(respData, &root); err != nil {
		return nil, fmt.Errorf("unmarshal innertube response: %w", err)
	}

	results := parseInnerTubeSearchResults(root)
	return results, nil
}

func parseInnerTubeSearchResults(root map[string]any) []SearchResult {
	var results []SearchResult
	seen := make(map[string]bool)

	contents, ok := root["contents"].(map[string]any)
	if !ok {
		return results
	}
	tabbed, ok := contents["tabbedSearchResultsRenderer"].(map[string]any)
	if !ok {
		return results
	}
	tabs, ok := tabbed["tabs"].([]any)
	if !ok || len(tabs) == 0 {
		return results
	}
	tab0, ok := tabs[0].(map[string]any)["tabRenderer"].(map[string]any)
	if !ok {
		return results
	}
	tabContent, ok := tab0["content"].(map[string]any)
	if !ok {
		return results
	}
	sectionList, ok := tabContent["sectionListRenderer"].(map[string]any)
	if !ok {
		return results
	}
	secContents, ok := sectionList["contents"].([]any)
	if !ok {
		return results
	}

	for _, sec := range secContents {
		secMap, ok := sec.(map[string]any)
		if !ok {
			continue
		}

		// 1. Top card shelf (e.g. direct hit)
		if card, ok := secMap["musicCardShelfRenderer"].(map[string]any); ok {
			track := parseCardShelf(card)
			if isPlayableSearchResult(track) && !seen[track.ID] {
				seen[track.ID] = true
				results = append(results, track)
			}
		}

		// 2. Sections containing musicResponsiveListItemRenderer
		var listItems []any
		if itemSec, ok := secMap["itemSectionRenderer"].(map[string]any); ok {
			if itms, ok := itemSec["contents"].([]any); ok {
				listItems = itms
			}
		} else if shelf, ok := secMap["musicShelfRenderer"].(map[string]any); ok {
			if itms, ok := shelf["contents"].([]any); ok {
				listItems = itms
			}
		}

		for _, itm := range listItems {
			itmMap, ok := itm.(map[string]any)
			if !ok {
				continue
			}
			renderer, ok := itmMap["musicResponsiveListItemRenderer"].(map[string]any)
			if !ok {
				continue
			}
			track := parseResponsiveListItem(renderer)
			if isPlayableSearchResult(track) && !seen[track.ID] {
				seen[track.ID] = true
				results = append(results, track)
			}
		}
	}

	return results
}

func isPlayableSearchResult(r SearchResult) bool {
	if r.ID == "" || r.Title == "" {
		return false
	}
	return r.ResultType == "" || r.ResultType == "song" || r.ResultType == "video"
}

func parseCardShelf(card map[string]any) SearchResult {
	var track SearchResult

	// Title & VideoID (or BrowseID for artist/album top hits) from title runs
	if titleObj, ok := card["title"].(map[string]any); ok {
		if runs, ok := titleObj["runs"].([]any); ok && len(runs) > 0 {
			if r0, ok := runs[0].(map[string]any); ok {
				track.Title, _ = r0["text"].(string)
				if nav, ok := r0["navigationEndpoint"].(map[string]any); ok {
					if watch, ok := nav["watchEndpoint"].(map[string]any); ok {
						track.ID, _ = watch["videoId"].(string)
						track.ResultType = "song"
					} else if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
						browseID, _ := browse["browseId"].(string)
						pt := extractPageType(browse)
						if strings.Contains(pt, "ARTIST") {
							track.ID = browseID
							track.ArtistID = browseID
							track.Artist = track.Title
							track.ResultType = "artist"
						} else if strings.Contains(pt, "ALBUM") {
							track.ID = browseID
							track.AlbumID = browseID
							track.Album = track.Title
							track.ResultType = "album"
						} else if strings.Contains(pt, "PLAYLIST") {
							track.ID = browseID
							track.ResultType = "playlist"
						}
					}
				}
			}
		}
	}

	// Subtitle runs: Artist, Album, Duration, Views
	if subObj, ok := card["subtitle"].(map[string]any); ok {
		if runs, ok := subObj["runs"].([]any); ok {
			var artistParts []string
			var subTokens []string
			for _, r := range runs {
				rMap, ok := r.(map[string]any)
				if !ok {
					continue
				}
				txt, _ := rMap["text"].(string)
				txtTrimmed := strings.TrimSpace(txt)
				if txtTrimmed == "" || txtTrimmed == "•" {
					continue
				}
				subTokens = append(subTokens, txtTrimmed)
				if strings.EqualFold(txtTrimmed, "Song") {
					if track.ResultType == "" {
						track.ResultType = "song"
					}
					continue
				}
				if strings.EqualFold(txtTrimmed, "Video") {
					if track.ResultType == "" {
						track.ResultType = "video"
					}
					continue
				}
				if strings.EqualFold(txtTrimmed, "Artist") {
					track.ResultType = "artist"
					continue
				}
				if strings.EqualFold(txtTrimmed, "Album") || strings.EqualFold(txtTrimmed, "EP") || strings.EqualFold(txtTrimmed, "Single") {
					if track.ResultType == "" {
						track.ResultType = "album"
					}
					continue
				}
				if strings.Contains(txtTrimmed, ":") && isDurationString(txtTrimmed) {
					track.Duration = parseDurationString(txtTrimmed)
					continue
				}
				if isViewOrCountToken(txtTrimmed) {
					track.Views = txtTrimmed
					continue
				}
				if nav, ok := rMap["navigationEndpoint"].(map[string]any); ok {
					if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
						browseID, _ := browse["browseId"].(string)
						pageType := extractPageType(browse)
						if strings.Contains(pageType, "ARTIST") || strings.Contains(pageType, "USER") {
							if track.ArtistID == "" && browseID != "" {
								track.ArtistID = browseID
							}
							artistParts = append(artistParts, txtTrimmed)
							continue
						} else if strings.Contains(pageType, "ALBUM") {
							if track.AlbumID == "" && browseID != "" {
								track.AlbumID = browseID
							}
							track.Album = txtTrimmed
							continue
						}
					}
				}
				artistParts = append(artistParts, txtTrimmed)
			}
			track.Subtitle = strings.Join(subTokens, " • ")
			if track.ResultType != "artist" && len(artistParts) > 0 {
				track.Artist = joinArtistTokens(artistParts)
			}
		}
	}

	// Thumbnail
	if thumbObj, ok := card["thumbnail"].(map[string]any); ok {
		if track.ResultType == "artist" {
			track.Thumbnail = extractRawThumbnail(thumbObj)
		} else {
			track.Thumbnail = extractThumbnailFromObj(thumbObj, track.ID)
		}
	}

	if track.ResultType == "song" || track.ResultType == "video" || track.ResultType == "" {
		track.Title, track.Artist = normalizeSearchDisplay(track.Title, track.Artist)
		if track.ResultType == "" && track.ID != "" {
			track.ResultType = "song"
		}
	}
	return track
}

func parseResponsiveListItem(renderer map[string]any) SearchResult {
	var track SearchResult

	// Extract Video ID (preferred for playable items)
	if pl, ok := renderer["playlistItemData"].(map[string]any); ok {
		track.ID, _ = pl["videoId"].(string)
		if track.ID != "" {
			track.ResultType = "song"
		}
	}
	if track.ID == "" {
		if nav, ok := renderer["navigationEndpoint"].(map[string]any); ok {
			if watch, ok := nav["watchEndpoint"].(map[string]any); ok {
				track.ID, _ = watch["videoId"].(string)
				if track.ID != "" {
					track.ResultType = "song"
				}
			} else if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
				browseID, _ := browse["browseId"].(string)
				pt := extractPageType(browse)
				if strings.Contains(pt, "ARTIST") {
					track.ID = browseID
					track.ArtistID = browseID
					track.ResultType = "artist"
				} else if strings.Contains(pt, "ALBUM") {
					track.ID = browseID
					track.AlbumID = browseID
					track.ResultType = "album"
				} else if strings.Contains(pt, "PLAYLIST") {
					track.ID = browseID
					track.ResultType = "playlist"
				}
			}
		}
	}

	// Flex Columns
	flexCols, _ := renderer["flexColumns"].([]any)
	if len(flexCols) > 0 {
		if col0, ok := flexCols[0].(map[string]any)["musicResponsiveListItemFlexColumnRenderer"].(map[string]any); ok {
			track.Title = extractRunsText(col0["text"])
			if track.ID == "" {
				// Try navigation endpoint inside run
				if runs, ok := col0["text"].(map[string]any)["runs"].([]any); ok && len(runs) > 0 {
					if r0, ok := runs[0].(map[string]any); ok {
						if nav, ok := r0["navigationEndpoint"].(map[string]any); ok {
							if watch, ok := nav["watchEndpoint"].(map[string]any); ok {
								track.ID, _ = watch["videoId"].(string)
								track.ResultType = "song"
							}
						}
					}
				}
			}
		}
	}

	if len(flexCols) > 1 {
		if col1, ok := flexCols[1].(map[string]any)["musicResponsiveListItemFlexColumnRenderer"].(map[string]any); ok {
			if runs, ok := col1["text"].(map[string]any)["runs"].([]any); ok {
				var artistParts []string
				var subTokens []string
				for _, r := range runs {
					rMap, ok := r.(map[string]any)
					if !ok {
						continue
					}
					txt, _ := rMap["text"].(string)
					txtTrimmed := strings.TrimSpace(txt)
					if txtTrimmed == "" || txtTrimmed == "•" {
						continue
					}
					subTokens = append(subTokens, txtTrimmed)
					if strings.EqualFold(txtTrimmed, "Song") {
						if track.ResultType == "" {
							track.ResultType = "song"
						}
						continue
					}
					if strings.EqualFold(txtTrimmed, "Video") {
						track.ResultType = "video"
						continue
					}
					if strings.EqualFold(txtTrimmed, "Artist") {
						track.ResultType = "artist"
						continue
					}
					if strings.EqualFold(txtTrimmed, "Album") || strings.EqualFold(txtTrimmed, "EP") || strings.EqualFold(txtTrimmed, "Single") {
						if track.ResultType == "" {
							track.ResultType = "album"
						}
						continue
					}
					if strings.Contains(txtTrimmed, ":") && isDurationString(txtTrimmed) {
						track.Duration = parseDurationString(txtTrimmed)
						continue
					}
					if isViewOrCountToken(txtTrimmed) {
						track.Views = txtTrimmed
						continue
					}
					// Check navigation endpoint for page type (artist vs album) and capture browseId
					if nav, ok := rMap["navigationEndpoint"].(map[string]any); ok {
						if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
							browseID, _ := browse["browseId"].(string)
							pageType := extractPageType(browse)
							if strings.Contains(pageType, "ARTIST") || strings.Contains(pageType, "USER") {
								if track.ArtistID == "" && browseID != "" {
									track.ArtistID = browseID
								}
								artistParts = append(artistParts, txtTrimmed)
								continue
							} else if strings.Contains(pageType, "ALBUM") {
								if track.AlbumID == "" && browseID != "" {
									track.AlbumID = browseID
								}
								track.Album = txtTrimmed
								continue
							}
						}
					}
					if track.ResultType == "artist" || track.ResultType == "album" || track.ResultType == "playlist" {
						// Ignore year tokens in artist list for album subtitles
						if !looksLikeAlbum(txtTrimmed) {
							artistParts = append(artistParts, txtTrimmed)
						}
						continue
					}
					if len(artistParts) == 0 {
						artistParts = append(artistParts, txtTrimmed)
					} else if track.Album == "" && looksLikeAlbum(txtTrimmed) {
						track.Album = txtTrimmed
					} else {
						artistParts = append(artistParts, txtTrimmed)
					}
				}
				track.Subtitle = strings.Join(subTokens, " • ")
				if track.ResultType == "artist" {
					track.Artist = track.Title
				} else if len(artistParts) > 0 {
					track.Artist = joinArtistTokens(artistParts)
				}
			}
		}
	}

	// Check fixedColumns for Duration if not yet found
	if track.Duration == 0 {
		if fixedCols, ok := renderer["fixedColumns"].([]any); ok {
			for _, fc := range fixedCols {
				if col, ok := fc.(map[string]any)["musicResponsiveListItemFixedColumnRenderer"].(map[string]any); ok {
					txt := extractRunsText(col["text"])
					if isDurationString(txt) {
						track.Duration = parseDurationString(txt)
						break
					}
				}
			}
		}
	}

	// Thumbnail
	if thumbObj, ok := renderer["thumbnail"].(map[string]any); ok {
		if track.ResultType == "artist" {
			track.Thumbnail = extractRawThumbnail(thumbObj)
		} else {
			track.Thumbnail = extractThumbnailFromObj(thumbObj, track.ID)
		}
	}
	if track.Thumbnail == "" && track.ID != "" && (track.ResultType == "song" || track.ResultType == "video" || track.ResultType == "") {
		track.Thumbnail = "https://i.ytimg.com/vi/" + track.ID + "/hqdefault.jpg"
	}

	if track.ResultType == "song" || track.ResultType == "video" || track.ResultType == "" {
		track.Title, track.Artist = normalizeSearchDisplay(track.Title, track.Artist)
		if track.ResultType == "" && track.ID != "" {
			track.ResultType = "song"
		}
	}
	return track
}

func extractRunsText(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	runs, ok := m["runs"].([]any)
	if !ok {
		return ""
	}
	var sb strings.Builder
	for _, r := range runs {
		if rMap, ok := r.(map[string]any); ok {
			if t, ok := rMap["text"].(string); ok {
				sb.WriteString(t)
			}
		}
	}
	return sb.String()
}

var rxThumbSize = regexp.MustCompile(`=w\d+-h\d+[^?]*`)

func upgradeThumbnailQuality(u string) string {
	if strings.Contains(u, "googleusercontent.com") {
		if rxThumbSize.MatchString(u) {
			return rxThumbSize.ReplaceAllString(u, "=w1200-h1200-l90-rj")
		}
		if idx := strings.LastIndex(u, "=s"); idx != -1 {
			return u[:idx] + "=s1200-rj"
		}
	}
	if strings.Contains(u, "mzstatic.com") {
		u = strings.ReplaceAll(u, "100x100bb.jpg", "1400x1400bb.jpg")
		u = strings.ReplaceAll(u, "600x600bb.jpg", "1400x1400bb.jpg")
	}
	if strings.Contains(u, "i.ytimg.com/vi/") && strings.Contains(u, "hqdefault.jpg") {
		return strings.ReplaceAll(u, "hqdefault.jpg", "maxresdefault.jpg")
	}
	return u
}

func isViewOrCountToken(s string) bool {
	lower := strings.ToLower(strings.TrimSpace(s))
	if strings.HasSuffix(lower, "views") || strings.HasSuffix(lower, "view") ||
		strings.HasSuffix(lower, "plays") || strings.HasSuffix(lower, "play") ||
		strings.HasSuffix(lower, "subscribers") || strings.HasSuffix(lower, "subscriber") {
		return true
	}
	return false
}

func extractPageType(browse map[string]any) string {
	if configs, ok := browse["browseEndpointContextSupportedConfigs"].(map[string]any); ok {
		if musicConfig, ok := configs["browseEndpointContextMusicConfig"].(map[string]any); ok {
			if pt, ok := musicConfig["pageType"].(string); ok {
				return pt
			}
		}
	}
	return ""
}

func looksLikeAlbum(s string) bool {
	if len(s) == 4 {
		if _, err := strconv.Atoi(s); err == nil {
			return true
		}
	}
	return false
}

// normalizeSearchDisplay removes video tags from a search title and drops an
// artist prefix that repeats the artist column, so the list shows "Get Lucky"
// and not "Daft Punk - Get Lucky (Official Video)".
func normalizeSearchDisplay(title, artist string) (string, string) {
	cleaned, feat := CleanTitle(title)
	artist = cleanArtistToken(artist)
	if artist == "" && feat != "" {
		artist = cleanArtistToken(feat)
	}
	cleaned, splitArtist := splitArtistFromTitle(cleaned, artist)
	if artist == "" && splitArtist != "" {
		artist = splitArtist
	}
	return cleaned, artist
}

// cleanArtistToken drops channel artifacts ("- Topic", "VEVO") so a track
// shows the artist name and not a YouTube channel name.
func cleanArtistToken(t string) string {
	t = strings.TrimSpace(t)
	lower := strings.ToLower(t)
	for _, suffix := range []string{" - topic", " - vevo", "vevo", " official artist channel"} {
		if strings.HasSuffix(lower, suffix) {
			t = strings.TrimSpace(t[:len(t)-len(suffix)])
			lower = strings.ToLower(t)
			break
		}
	}
	t = strings.Trim(t, "•, ")
	return strings.TrimSpace(t)
}

func joinArtistTokens(tokens []string) string {
	var clean []string
	for _, t := range tokens {
		t = cleanArtistToken(t)
		if t == "" || t == "•" {
			continue
		}
		clean = append(clean, t)
	}
	if len(clean) == 0 {
		return ""
	}
	var b strings.Builder
	for i, t := range clean {
		if i > 0 {
			if t == "&" || t == "feat." || t == "ft." || t == "with" {
				b.WriteString(" ")
			} else if strings.HasSuffix(b.String(), " ") {
				// already trailing space
			} else {
				b.WriteString(", ")
			}
		}
		b.WriteString(t)
	}
	return strings.TrimSpace(b.String())
}

func extractThumbnailFromObj(thumbObj map[string]any, id string) string {
	var thumbs []any
	if musicThumb, ok := thumbObj["musicThumbnailRenderer"].(map[string]any); ok {
		if tObj, ok := musicThumb["thumbnail"].(map[string]any); ok {
			thumbs, _ = tObj["thumbnails"].([]any)
		}
	} else if tObj, ok := thumbObj["thumbnail"].(map[string]any); ok {
		thumbs, _ = tObj["thumbnails"].([]any)
	}

	if len(thumbs) > 0 {
		last := thumbs[len(thumbs)-1].(map[string]any)
		if u, ok := last["url"].(string); ok && u != "" {
			// Channel/artist avatars (yt3.googleusercontent.com) are not song covers;
			// only substitute i.ytimg.com for real 11-char video IDs (never MPREb_/UC/PL/VL browse IDs).
			if strings.Contains(u, "yt3.googleusercontent.com") && len(id) == 11 {
				return "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
			}
			return upgradeThumbnailQuality(u)
		}
	}
	if len(id) == 11 {
		return "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
	}
	return ""
}

// extractRawThumbnail returns the highest-resolution thumbnail URL directly
// without replacing artist avatar URLs (yt3.googleusercontent.com).
func extractRawThumbnail(thumbObj map[string]any) string {
	var thumbs []any
	if musicThumb, ok := thumbObj["musicThumbnailRenderer"].(map[string]any); ok {
		if tObj, ok := musicThumb["thumbnail"].(map[string]any); ok {
			thumbs, _ = tObj["thumbnails"].([]any)
		}
	} else if tObj, ok := thumbObj["thumbnail"].(map[string]any); ok {
		thumbs, _ = tObj["thumbnails"].([]any)
	} else if tArr, ok := thumbObj["thumbnails"].([]any); ok {
		thumbs = tArr
	}
	if len(thumbs) == 0 {
		return ""
	}
	last, ok := thumbs[len(thumbs)-1].(map[string]any)
	if !ok {
		return ""
	}
	u, _ := last["url"].(string)
	if u == "" {
		return ""
	}
	return upgradeThumbnailQuality(u)
}

func isDurationString(s string) bool {
	s = strings.TrimSpace(s)
	parts := strings.Split(s, ":")
	if len(parts) < 2 || len(parts) > 3 {
		return false
	}
	for _, p := range parts {
		if _, err := strconv.Atoi(p); err != nil {
			return false
		}
	}
	return true
}

func parseDurationString(s string) float64 {
	parts := strings.Split(strings.TrimSpace(s), ":")
	if len(parts) == 2 {
		m, _ := strconv.ParseFloat(parts[0], 64)
		sec, _ := strconv.ParseFloat(parts[1], 64)
		return m*60 + sec
	} else if len(parts) == 3 {
		h, _ := strconv.ParseFloat(parts[0], 64)
		m, _ := strconv.ParseFloat(parts[1], 64)
		sec, _ := strconv.ParseFloat(parts[2], 64)
		return h*3600 + m*60 + sec
	}
	return 0
}
