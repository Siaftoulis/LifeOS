package music

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

var innerTubeBaseURL = "https://music.youtube.com/youtubei/v1"

const innerTubeWebRemixClientVersion = "1.20260201.01.00"

// RichSearchResponse returns songs/videos alongside structured artist and album entities.
type RichSearchResponse struct {
	TopHit  *SearchResult  `json:"top_hit,omitempty"`
	Tracks  []SearchResult `json:"tracks"`
	Artists []ArtistItem   `json:"artists"`
	Albums  []AlbumItem    `json:"albums"`
}

// ArtistItem represents a summarized YouTube Music artist card.
type ArtistItem struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Thumbnail   string `json:"thumbnail"`
	Subscribers string `json:"subscribers,omitempty"`
}

// AlbumItem represents a summarized YouTube Music album/single card.
type AlbumItem struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	Artist     string `json:"artist,omitempty"`
	ArtistID   string `json:"artist_id,omitempty"`
	Year       string `json:"year,omitempty"`
	Type       string `json:"type,omitempty"` // Album, Single, EP
	Thumbnail  string `json:"thumbnail"`
}

// PlaylistItem represents a summarized YouTube Music playlist card.
type PlaylistItem struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	Subtitle  string `json:"subtitle,omitempty"`
	Author    string `json:"author,omitempty"`
	Views     string `json:"views,omitempty"`
	Thumbnail string `json:"thumbnail"`
}

// ArtistDetail is the full YouTube Music Artist page payload.
type ArtistDetail struct {
	ID               string         `json:"id"`
	Name             string         `json:"name"`
	Thumbnail        string         `json:"thumbnail"`
	Description      string         `json:"description,omitempty"`
	Subscribers      string         `json:"subscribers,omitempty"`
	MonthlyAudience  string         `json:"monthly_audience,omitempty"`
	TotalViews       string         `json:"total_views,omitempty"`
	RadioPlaylistID  string         `json:"radio_playlist_id,omitempty"`
	ChannelID        string         `json:"channel_id,omitempty"`
	TopSongs         []SearchResult `json:"top_songs"`
	Albums           []AlbumItem    `json:"albums"`
	Singles          []AlbumItem    `json:"singles"`
	Videos           []SearchResult `json:"videos"`
	LivePerformances []SearchResult `json:"live_performances"`
	Playlists        []PlaylistItem `json:"playlists"`
	FeaturedOn       []PlaylistItem `json:"featured_on"`
	RelatedArtists   []ArtistItem   `json:"related_artists"`
	Source           string         `json:"source"` // "innertube" or "library"
}

// AlbumDetail is the full YouTube Music Album/Single page payload.
type AlbumDetail struct {
	ID          string         `json:"id"`
	Title       string         `json:"title"`
	Artist      string         `json:"artist"`
	ArtistID    string         `json:"artist_id,omitempty"`
	Year        string         `json:"year,omitempty"`
	Type        string         `json:"type,omitempty"`
	Thumbnail   string         `json:"thumbnail"`
	Description string         `json:"description,omitempty"`
	Tracks      []SearchResult `json:"tracks"`
	TrackCount  int            `json:"track_count"`
}

type browseCacheEntry struct {
	data      any
	expiresAt time.Time
}

var (
	browseCacheMu sync.RWMutex
	browseCache   = make(map[string]browseCacheEntry)
)

const browseCacheTTL = 20 * time.Minute

func getCachedBrowse(key string) (any, bool) {
	browseCacheMu.RLock()
	defer browseCacheMu.RUnlock()
	e, ok := browseCache[key]
	if !ok || time.Now().After(e.expiresAt) {
		return nil, false
	}
	return e.data, true
}

func setCachedBrowse(key string, val any) {
	browseCacheMu.Lock()
	defer browseCacheMu.Unlock()
	if len(browseCache) > 300 {
		now := time.Now()
		for k, v := range browseCache {
			if now.After(v.expiresAt) {
				delete(browseCache, k)
			}
		}
	}
	browseCache[key] = browseCacheEntry{
		data:      val,
		expiresAt: time.Now().Add(browseCacheTTL),
	}
}

func innerTubePost(ctx context.Context, endpoint string, body map[string]any) (map[string]any, error) {
	return innerTubePostAuth(ctx, endpoint, body, nil)
}

// innerTubePostAuth calls a YouTube Music WEB_REMIX InnerTube endpoint. When
// creds is non-nil, attaches Cookie, SAPISIDHASH Authorization, and X-Goog-AuthUser
// headers. Marks auth state as expired on HTTP 401/403 without breaking anonymous calls.
func innerTubePostAuth(ctx context.Context, endpoint string, body map[string]any, creds *YtmCredentials) (map[string]any, error) {
	payload := map[string]any{
		"context": map[string]any{
			"client": map[string]any{
				"clientName":    "WEB_REMIX",
				"clientVersion": innerTubeWebRemixClientVersion,
				"hl":            "en",
				"gl":            "US",
			},
		},
	}
	for k, v := range body {
		payload[k] = v
	}

	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("marshal innertube %s payload: %w", endpoint, err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, innerTubeBaseURL+"/"+endpoint+"?prettyPrint=false", bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("create innertube %s request: %w", endpoint, err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:134.0) Gecko/20100101 Firefox/134.0")
	req.Header.Set("Referer", "https://music.youtube.com/")
	req.Header.Set("Origin", ytmOrigin)
	req.Header.Set("X-Youtube-Client-Name", "67")
	req.Header.Set("X-Youtube-Client-Version", innerTubeWebRemixClientVersion)
	if creds != nil && creds.Cookie != "" && creds.SAPISID != "" {
		req.Header.Set("Cookie", creds.Cookie)
		req.Header.Set("Authorization", buildSAPISIDHash(creds.SAPISID, ytmOrigin, time.Now()))
		req.Header.Set("X-Origin", ytmOrigin)
		req.Header.Set("X-Goog-AuthUser", creds.AuthUser)
	}

	resp, err := innerTubeHTTPClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("innertube %s request failed: %w", endpoint, err)
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		if creds != nil {
			_ = SetMusicConfig(cfgYtmAuthState, "expired")
			_ = SetMusicConfig(cfgYtmLastError, fmt.Sprintf("YouTube Music session expired (HTTP %d) — please reconnect", resp.StatusCode))
		}
		return nil, fmt.Errorf("innertube %s returned HTTP %d (auth expired)", endpoint, resp.StatusCode)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("innertube %s returned HTTP %d", endpoint, resp.StatusCode)
	}

	respData, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("read innertube %s response: %w", endpoint, err)
	}

	var root map[string]any
	if err := json.Unmarshal(respData, &root); err != nil {
		return nil, fmt.Errorf("decode innertube %s response: %w", endpoint, err)
	}
	return root, nil
}

// SearchInnerTubeRich queries YouTube Music search and groups tracks, artists, and albums.
func SearchInnerTubeRich(ctx context.Context, query string) (RichSearchResponse, error) {
	query = strings.TrimSpace(query)
	out := RichSearchResponse{
		Tracks:  []SearchResult{},
		Artists: []ArtistItem{},
		Albums:  []AlbumItem{},
	}
	if query == "" {
		return out, nil
	}

	root, err := innerTubePost(ctx, "search", map[string]any{"query": query})
	if err != nil {
		return out, err
	}
	return parseInnerTubeRichSearch(root, query), nil
}

func isCompilationJunk(title, query string) bool {
	lt := strings.ToLower(title)
	lq := strings.ToLower(query)
	for _, kw := range []string{"full album", "greatest hits", "best songs", "playlist", "1 hour", "2 hours", "nonstop", "podcast", "rumour", "episode"} {
		if strings.Contains(lt, kw) && !strings.Contains(lq, kw) {
			return true
		}
	}
	return false
}

// searchAlbumsForArtist fetches albums using YouTube Music's Albums search filter
// when the artist browse payload omits the Albums carousel (common in some regions).
func searchAlbumsForArtist(ctx context.Context, artistName string) []AlbumItem {
	artistName = strings.TrimSpace(artistName)
	if artistName == "" {
		return nil
	}
	root, err := innerTubePost(ctx, "search", map[string]any{
		"query":  artistName,
		"params": "EgWKAQIYAWoKEAMQBBAJEAoQBQ==",
	})
	if err != nil {
		return nil
	}
	rich := parseInnerTubeRichSearch(root, artistName)
	// Filter to albums that plausibly match the artist (or keep all if sparse).
	lowerArtist := strings.ToLower(artistName)
	var matched []AlbumItem
	for _, a := range rich.Albums {
		if a.ID == "" {
			continue
		}
		if a.Artist == "" || strings.Contains(strings.ToLower(a.Artist), lowerArtist) || strings.Contains(lowerArtist, strings.ToLower(a.Artist)) {
			matched = append(matched, a)
		}
	}
	if len(matched) > 12 {
		matched = matched[:12]
	}
	return matched
}

func parseInnerTubeRichSearch(root map[string]any, queries ...string) RichSearchResponse {
	query := ""
	if len(queries) > 0 {
		query = queries[0]
	}
	out := RichSearchResponse{
		Tracks:  []SearchResult{},
		Artists: []ArtistItem{},
		Albums:  []AlbumItem{},
	}
	seenTracks := make(map[string]bool)
	seenArtists := make(map[string]bool)
	seenAlbums := make(map[string]bool)

	secContents := extractSearchSections(root)
	for _, sec := range secContents {
		secMap, ok := sec.(map[string]any)
		if !ok {
			continue
		}

		if card, ok := secMap["musicCardShelfRenderer"].(map[string]any); ok {
			hit := parseCardShelf(card)
			if hit.ID != "" && hit.Title != "" {
				hitCopy := hit
				out.TopHit = &hitCopy
				switch hit.ResultType {
				case "artist":
					if !seenArtists[hit.ID] {
						seenArtists[hit.ID] = true
						out.Artists = append(out.Artists, ArtistItem{
							ID:          hit.ID,
							Name:        hit.Title,
							Thumbnail:   hit.Thumbnail,
							Subscribers: hit.Views,
						})
					}
				case "album":
					if !seenAlbums[hit.ID] {
						seenAlbums[hit.ID] = true
						out.Albums = append(out.Albums, AlbumItem{
							ID:        hit.ID,
							Title:     hit.Title,
							Artist:    hit.Artist,
							ArtistID:  hit.ArtistID,
							Thumbnail: hit.Thumbnail,
						})
					}
				default:
					if isPlayableSearchResult(hit) && !isCompilationJunk(hit.Title, query) && !seenTracks[hit.ID] {
						seenTracks[hit.ID] = true
						out.Tracks = append(out.Tracks, hit)
					}
				}
			}
			// Some YouTube Music layouts nest related songs directly inside musicCardShelfRenderer.contents.
			if nested, ok := card["contents"].([]any); ok {
				for _, itm := range nested {
					itmMap, ok := itm.(map[string]any)
					if !ok {
						continue
					}
					renderer, ok := itmMap["musicResponsiveListItemRenderer"].(map[string]any)
					if !ok {
						continue
					}
					item := parseResponsiveListItem(renderer)
					if isPlayableSearchResult(item) && !isCompilationJunk(item.Title, query) && !seenTracks[item.ID] {
						seenTracks[item.ID] = true
						out.Tracks = append(out.Tracks, item)
					}
				}
			}
		}

		var listItems []any
		if itemSec, ok := secMap["itemSectionRenderer"].(map[string]any); ok {
			listItems, _ = itemSec["contents"].([]any)
		} else if shelf, ok := secMap["musicShelfRenderer"].(map[string]any); ok {
			listItems, _ = shelf["contents"].([]any)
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
			item := parseResponsiveListItem(renderer)
			if item.ID == "" || item.Title == "" {
				continue
			}
			switch item.ResultType {
			case "artist":
				if !seenArtists[item.ID] {
					seenArtists[item.ID] = true
					out.Artists = append(out.Artists, ArtistItem{
						ID:          item.ID,
						Name:        item.Title,
						Thumbnail:   item.Thumbnail,
						Subscribers: item.Views,
					})
				}
			case "album":
				if !seenAlbums[item.ID] {
					seenAlbums[item.ID] = true
					year := extractYearToken(item.Subtitle)
					out.Albums = append(out.Albums, AlbumItem{
						ID:        item.ID,
						Title:     item.Title,
						Artist:    item.Artist,
						ArtistID:  item.ArtistID,
						Year:      year,
						Type:      extractReleaseType(item.Subtitle),
						Thumbnail: item.Thumbnail,
					})
				}
			default:
				if isPlayableSearchResult(item) && !isCompilationJunk(item.Title, query) && !seenTracks[item.ID] {
					seenTracks[item.ID] = true
					out.Tracks = append(out.Tracks, item)
				}
			}
		}
	}

	return out
}

func extractSearchSections(root map[string]any) []any {
	contents, ok := root["contents"].(map[string]any)
	if !ok {
		return nil
	}
	tabbed, ok := contents["tabbedSearchResultsRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	tabs, ok := tabbed["tabs"].([]any)
	if !ok || len(tabs) == 0 {
		return nil
	}
	tab0, ok := tabs[0].(map[string]any)["tabRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	tabContent, ok := tab0["content"].(map[string]any)
	if !ok {
		return nil
	}
	sectionList, ok := tabContent["sectionListRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	secContents, _ := sectionList["contents"].([]any)
	return secContents
}

// FetchArtistDetail loads a full YouTube Music artist profile by browseId.
func FetchArtistDetail(ctx context.Context, browseID string) (ArtistDetail, error) {
	browseID = strings.TrimSpace(browseID)
	if browseID == "" {
		return ArtistDetail{}, fmt.Errorf("missing artist browse id")
	}
	cacheKey := "artist:" + browseID
	if cached, ok := getCachedBrowse(cacheKey); ok {
		if d, ok := cached.(ArtistDetail); ok {
			return d, nil
		}
	}

	root, err := innerTubePost(ctx, "browse", map[string]any{"browseId": browseID})
	if err != nil {
		return ArtistDetail{}, err
	}
	detail := parseArtistBrowseResponse(browseID, root)
	if len(detail.Albums) == 0 && detail.Name != "" {
		albCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
		detail.Albums = searchAlbumsForArtist(albCtx, detail.Name)
		cancel()
	}
	if detail.Name != "" {
		setCachedBrowse(cacheKey, detail)
	}
	return detail, nil
}

// ResolveArtistByName finds an artist browseId via InnerTube search and returns full detail,
// falling back cleanly to local library tracks when offline or unmatched.
func ResolveArtistByName(ctx context.Context, name string) (ArtistDetail, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return ArtistDetail{}, fmt.Errorf("missing artist name")
	}
	cacheKey := "artist-name:" + strings.ToLower(name)
	if cached, ok := getCachedBrowse(cacheKey); ok {
		if d, ok := cached.(ArtistDetail); ok {
			return d, nil
		}
	}

	rich, err := SearchInnerTubeRich(ctx, name)
	if err == nil {
		var browseID string
		// 1. Prefer an exact/case-insensitive artist match
		for _, a := range rich.Artists {
			if strings.EqualFold(a.Name, name) && a.ID != "" {
				browseID = a.ID
				break
			}
		}
		// 2. Next prefer top artist hit
		if browseID == "" && len(rich.Artists) > 0 {
			browseID = rich.Artists[0].ID
		}
		// 3. Fall back to artist_id parsed from top song
		if browseID == "" {
			for _, t := range rich.Tracks {
				if t.ArtistID != "" && strings.Contains(strings.ToLower(t.Artist), strings.ToLower(name)) {
					browseID = t.ArtistID
					break
				}
			}
		}
		if browseID == "" && len(rich.Tracks) > 0 {
			for _, t := range rich.Tracks {
				if t.ArtistID != "" {
					browseID = t.ArtistID
					break
				}
			}
		}
		if browseID != "" {
			detail, bErr := FetchArtistDetail(ctx, browseID)
			if bErr == nil && detail.Name != "" {
				setCachedBrowse(cacheKey, detail)
				return detail, nil
			}
		}
	}

	// Library fallback so tapping offline/local artists still opens a rich page.
	fallback := buildLibraryArtistFallback(ctx, name)
	return fallback, nil
}

func buildLibraryArtistFallback(ctx context.Context, name string) ArtistDetail {
	detail := ArtistDetail{
		ID:               "",
		Name:             name,
		TopSongs:         []SearchResult{},
		Albums:           []AlbumItem{},
		Singles:          []AlbumItem{},
		Videos:           []SearchResult{},
		LivePerformances: []SearchResult{},
		Playlists:        []PlaylistItem{},
		FeaturedOn:       []PlaylistItem{},
		RelatedArtists:   []ArtistItem{},
		Source:           "library",
	}
	if DB == nil {
		return detail
	}
	rows, err := DB.QueryContext(ctx,
		`SELECT id, title, artist, album, duration, COALESCE(NULLIF(thumbnail, ''), thumbnail_url, '')
		 FROM music_tracks WHERE LOWER(artist) LIKE ? ORDER BY title`,
		"%"+strings.ToLower(name)+"%",
	)
	if err != nil {
		return detail
	}
	defer rows.Close()

	seenAlbums := make(map[string]bool)
	for rows.Next() {
		var r SearchResult
		if err := rows.Scan(&r.ID, &r.Title, &r.Artist, &r.Album, &r.Duration, &r.Thumbnail); err != nil {
			continue
		}
		r.ResultType = "song"
		detail.TopSongs = append(detail.TopSongs, r)
		if detail.Thumbnail == "" && r.Thumbnail != "" {
			detail.Thumbnail = r.Thumbnail
		}
		alb := strings.TrimSpace(r.Album)
		if alb != "" && !seenAlbums[strings.ToLower(alb)] {
			seenAlbums[strings.ToLower(alb)] = true
			detail.Albums = append(detail.Albums, AlbumItem{
				ID:        "",
				Title:     alb,
				Artist:    r.Artist,
				Type:      "Album",
				Thumbnail: r.Thumbnail,
			})
		}
	}
	return detail
}

func extractButtonPlaylistID(btn map[string]any) string {
	if btn == nil {
		return ""
	}
	br, ok := btn["buttonRenderer"].(map[string]any)
	if !ok {
		return ""
	}
	nav, ok := br["navigationEndpoint"].(map[string]any)
	if !ok {
		return ""
	}
	watch, ok := nav["watchEndpoint"].(map[string]any)
	if !ok {
		return ""
	}
	pid, _ := watch["playlistId"].(string)
	return strings.TrimSpace(pid)
}

func parsePlaylistSummaryFromEntry(entry SearchResult) PlaylistItem {
	var author, views string
	parts := strings.Split(entry.Subtitle, "•")
	for _, raw := range parts {
		p := strings.TrimSpace(raw)
		if p == "" || strings.EqualFold(p, "Playlist") {
			continue
		}
		pl := strings.ToLower(p)
		if strings.Contains(pl, "view") || strings.Contains(pl, "track") || strings.Contains(pl, "song") {
			if views == "" {
				views = p
			}
		} else if author == "" {
			author = p
		}
	}
	return PlaylistItem{
		ID:        entry.ID,
		Title:     entry.Title,
		Subtitle:  entry.Subtitle,
		Author:    author,
		Views:     views,
		Thumbnail: entry.Thumbnail,
	}
}

func parseArtistBrowseResponse(browseID string, root map[string]any) ArtistDetail {
	detail := ArtistDetail{
		ID:               browseID,
		TopSongs:         []SearchResult{},
		Albums:           []AlbumItem{},
		Singles:          []AlbumItem{},
		Videos:           []SearchResult{},
		LivePerformances: []SearchResult{},
		Playlists:        []PlaylistItem{},
		FeaturedOn:       []PlaylistItem{},
		RelatedArtists:   []ArtistItem{},
		Source:           "innertube",
	}

	if header, ok := root["header"].(map[string]any); ok {
		for _, key := range []string{"musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer", "musicHeaderRenderer"} {
			h, ok := header[key].(map[string]any)
			if !ok {
				continue
			}
			if t := extractRunsText(h["title"]); t != "" {
				detail.Name = t
			}
			if d := extractRunsText(h["description"]); d != "" {
				detail.Description = d
			}
			if ma := extractRunsText(h["monthlyListenerCount"]); ma != "" {
				detail.MonthlyAudience = ma
			}
			if thumbObj, ok := h["thumbnail"].(map[string]any); ok {
				if u := extractRawThumbnail(thumbObj); u != "" {
					detail.Thumbnail = u
				}
			}
			if detail.Thumbnail == "" {
				if fgThumb, ok := h["foregroundThumbnail"].(map[string]any); ok {
					if u := extractRawThumbnail(fgThumb); u != "" {
						detail.Thumbnail = u
					}
				}
			}
			if subBtn, ok := h["subscriptionButton"].(map[string]any); ok {
				if sr, ok := subBtn["subscribeButtonRenderer"].(map[string]any); ok {
					if ch, ok := sr["channelId"].(string); ok && ch != "" {
						detail.ChannelID = ch
					}
					if txt := extractRunsText(sr["subscriberCountText"]); txt != "" {
						detail.Subscribers = txt
					} else if txt := extractRunsText(sr["longSubscriberCountText"]); txt != "" {
						detail.Subscribers = txt
					}
				}
			}
			if rb, ok := h["startRadioButton"].(map[string]any); ok {
				if pid := extractButtonPlaylistID(rb); pid != "" {
					detail.RadioPlaylistID = pid
				}
			}
			if detail.RadioPlaylistID == "" {
				if pb, ok := h["playButton"].(map[string]any); ok {
					if pid := extractButtonPlaylistID(pb); pid != "" {
						detail.RadioPlaylistID = pid
					}
				}
			}
			break
		}
	}

	seenTopSongs := make(map[string]bool)
	seenVideos := make(map[string]bool)
	seenLive := make(map[string]bool)
	seenPlaylists := make(map[string]bool)
	seenFeatured := make(map[string]bool)

	secContents := extractBrowseSections(root)
	for _, sec := range secContents {
		secMap, ok := sec.(map[string]any)
		if !ok {
			continue
		}

		// Artist biography & total channel views section (common on WEB_REMIX responses)
		if descShelf, ok := secMap["musicDescriptionShelfRenderer"].(map[string]any); ok {
			if detail.Description == "" {
				detail.Description = extractRunsText(descShelf["description"])
			}
			if detail.TotalViews == "" {
				detail.TotalViews = extractRunsText(descShelf["subheader"])
			}
			continue
		}

		// Top songs shelf
		if shelf, ok := secMap["musicShelfRenderer"].(map[string]any); ok {
			items, _ := shelf["contents"].([]any)
			for _, itm := range items {
				itmMap, ok := itm.(map[string]any)
				if !ok {
					continue
				}
				renderer, ok := itmMap["musicResponsiveListItemRenderer"].(map[string]any)
				if !ok {
					continue
				}
				track := parseResponsiveListItem(renderer)
				if track.ID == "" || track.Title == "" || seenTopSongs[track.ID] {
					continue
				}
				seenTopSongs[track.ID] = true
				if track.Artist == "" && detail.Name != "" {
					track.Artist = detail.Name
				}
				if track.ArtistID == "" {
					track.ArtistID = browseID
				}
				track.ResultType = "song"
				detail.TopSongs = append(detail.TopSongs, track)
			}
		}

		// Carousel shelves: Albums, Singles & EPs, Videos, Live performances, Featured on, Playlists, Fans might also like
		if carousel, ok := secMap["musicCarouselShelfRenderer"].(map[string]any); ok {
			title := strings.ToLower(extractCarouselTitle(carousel))
			items, _ := carousel["contents"].([]any)
			for _, itm := range items {
				itmMap, ok := itm.(map[string]any)
				if !ok {
					continue
				}
				twoRow, ok := itmMap["musicTwoRowItemRenderer"].(map[string]any)
				if !ok {
					continue
				}
				entry := parseTwoRowItem(twoRow)
				if entry.ID == "" || entry.Title == "" {
					continue
				}
				switch {
				case strings.Contains(title, "single"):
					detail.Singles = append(detail.Singles, AlbumItem{
						ID:        entry.ID,
						Title:     entry.Title,
						Artist:    detail.Name,
						ArtistID:  browseID,
						Year:      extractYearToken(entry.Subtitle),
						Type:      "Single",
						Thumbnail: entry.Thumbnail,
					})
				case strings.Contains(title, "album"):
					detail.Albums = append(detail.Albums, AlbumItem{
						ID:        entry.ID,
						Title:     entry.Title,
						Artist:    detail.Name,
						ArtistID:  browseID,
						Year:      extractYearToken(entry.Subtitle),
						Type:      "Album",
						Thumbnail: entry.Thumbnail,
					})
				case strings.Contains(title, "featured on"):
					if !seenFeatured[entry.ID] {
						seenFeatured[entry.ID] = true
						detail.FeaturedOn = append(detail.FeaturedOn, parsePlaylistSummaryFromEntry(entry))
					}
				case strings.Contains(title, "playlist") || entry.ResultType == "playlist":
					if !seenPlaylists[entry.ID] {
						seenPlaylists[entry.ID] = true
						detail.Playlists = append(detail.Playlists, parsePlaylistSummaryFromEntry(entry))
					}
				case strings.Contains(title, "like") || strings.Contains(title, "related") || entry.ResultType == "artist":
					detail.RelatedArtists = append(detail.RelatedArtists, ArtistItem{
						ID:          entry.ID,
						Name:        entry.Title,
						Thumbnail:   entry.Thumbnail,
						Subscribers: entry.Subtitle,
					})
				case strings.Contains(title, "live"):
					if !seenLive[entry.ID] {
						seenLive[entry.ID] = true
						if entry.Artist == "" {
							entry.Artist = detail.Name
						}
						if entry.ArtistID == "" {
							entry.ArtistID = browseID
						}
						if entry.Thumbnail == "" {
							entry.Thumbnail = "https://i.ytimg.com/vi/" + entry.ID + "/hqdefault.jpg"
						}
						entry.ResultType = "video"
						detail.LivePerformances = append(detail.LivePerformances, entry)
					}
				case strings.Contains(title, "video") || entry.ResultType == "song":
					if !seenVideos[entry.ID] {
						seenVideos[entry.ID] = true
						if entry.Artist == "" {
							entry.Artist = detail.Name
						}
						if entry.ArtistID == "" {
							entry.ArtistID = browseID
						}
						if entry.Thumbnail == "" {
							entry.Thumbnail = "https://i.ytimg.com/vi/" + entry.ID + "/hqdefault.jpg"
						}
						entry.ResultType = "video"
						detail.Videos = append(detail.Videos, entry)
					}
				case entry.ResultType == "album":
					detail.Albums = append(detail.Albums, AlbumItem{
						ID:        entry.ID,
						Title:     entry.Title,
						Artist:    detail.Name,
						ArtistID:  browseID,
						Year:      extractYearToken(entry.Subtitle),
						Type:      extractReleaseType(entry.Subtitle),
						Thumbnail: entry.Thumbnail,
					})
				}
			}
		}
	}

	// Populate TopSongs from Videos/Live carousels when the dedicated Songs shelf is absent
	// so Play/Shuffle/Top Songs always remain playable.
	if len(detail.TopSongs) == 0 {
		for _, v := range append(append([]SearchResult{}, detail.Videos...), detail.LivePerformances...) {
			if seenTopSongs[v.ID] {
				continue
			}
			seenTopSongs[v.ID] = true
			song := v
			song.ResultType = "song"
			detail.TopSongs = append(detail.TopSongs, song)
		}
	}

	return detail
}

// FetchAlbumDetail loads a full YouTube Music album/single page by browseId.
func FetchAlbumDetail(ctx context.Context, browseID string) (AlbumDetail, error) {
	browseID = strings.TrimSpace(browseID)
	if browseID == "" {
		return AlbumDetail{}, fmt.Errorf("missing album browse id")
	}
	cacheKey := "album:" + browseID
	if cached, ok := getCachedBrowse(cacheKey); ok {
		if d, ok := cached.(AlbumDetail); ok {
			return d, nil
		}
	}

	root, err := innerTubePost(ctx, "browse", map[string]any{"browseId": browseID})
	if err != nil {
		return AlbumDetail{}, err
	}
	detail := parseAlbumBrowseResponse(browseID, root)
	if detail.Title != "" {
		setCachedBrowse(cacheKey, detail)
	}
	return detail, nil
}

func parseAlbumBrowseResponse(browseID string, root map[string]any) AlbumDetail {
	detail := AlbumDetail{
		ID:     browseID,
		Tracks: []SearchResult{},
	}

	// Check both legacy header and modern twoColumnBrowseResultsRenderer header
	headers := []map[string]any{}
	if h, ok := root["header"].(map[string]any); ok {
		for _, key := range []string{"musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer"} {
			if m, ok := h[key].(map[string]any); ok {
				headers = append(headers, m)
			}
		}
	}
	if contents, ok := root["contents"].(map[string]any); ok {
		if twoCol, ok := contents["twoColumnBrowseResultsRenderer"].(map[string]any); ok {
			if tabs, ok := twoCol["tabs"].([]any); ok && len(tabs) > 0 {
				if tab0, ok := tabs[0].(map[string]any)["tabRenderer"].(map[string]any); ok {
					if tabContent, ok := tab0["content"].(map[string]any); ok {
						if sl, ok := tabContent["sectionListRenderer"].(map[string]any); ok {
							if sc, ok := sl["contents"].([]any); ok {
								for _, item := range sc {
									if m, ok := item.(map[string]any); ok {
										if rh, ok := m["musicResponsiveHeaderRenderer"].(map[string]any); ok {
											headers = append(headers, rh)
										}
									}
								}
							}
						}
					}
				}
			}
		}
	}

	for _, h := range headers {
		if detail.Title == "" {
			detail.Title = extractRunsText(h["title"])
		}
		if detail.Thumbnail == "" {
			if thumbObj, ok := h["thumbnail"].(map[string]any); ok {
				detail.Thumbnail = extractRawThumbnail(thumbObj)
			}
		}
		if detail.Description == "" {
			if descObj, ok := h["description"].(map[string]any); ok {
				if shelf, ok := descObj["musicDescriptionShelfRenderer"].(map[string]any); ok {
					detail.Description = extractRunsText(shelf["description"])
				} else {
					detail.Description = extractRunsText(descObj)
				}
			}
		}
		if detail.Description == "" {
			if ss := extractRunsText(h["secondSubtitle"]); ss != "" {
				detail.Description = ss
			}
		}
		if sub, ok := h["subtitle"].(map[string]any); ok {
			if runs, ok := sub["runs"].([]any); ok {
				for _, r := range runs {
					rm, ok := r.(map[string]any)
					if !ok {
						continue
					}
					txt := strings.TrimSpace(fmt.Sprint(rm["text"]))
					if txt == "" || txt == "•" {
						continue
					}
					if detail.Type == "" && (strings.EqualFold(txt, "Album") || strings.EqualFold(txt, "Single") || strings.EqualFold(txt, "EP") || strings.EqualFold(txt, "Playlist")) {
						detail.Type = txt
					} else if detail.Year == "" && looksLikeAlbum(txt) {
						detail.Year = txt
					} else if nav, ok := rm["navigationEndpoint"].(map[string]any); ok {
						if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
							if strings.Contains(extractPageType(browse), "ARTIST") {
								detail.Artist = txt
								detail.ArtistID, _ = browse["browseId"].(string)
							}
						}
					} else if detail.Artist == "" && len(txt) > 1 {
						detail.Artist = txt
					}
				}
			}
		}
		if detail.Artist == "" {
			if strap, ok := h["straplineTextOne"].(map[string]any); ok {
				if runs, ok := strap["runs"].([]any); ok && len(runs) > 0 {
					if r0, ok := runs[0].(map[string]any); ok {
						detail.Artist, _ = r0["text"].(string)
						if nav, ok := r0["navigationEndpoint"].(map[string]any); ok {
							if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
								detail.ArtistID, _ = browse["browseId"].(string)
							}
						}
					}
				}
			}
		}
	}

	isPlaylist := strings.EqualFold(detail.Type, "Playlist") || strings.HasPrefix(browseID, "VL")
	if isPlaylist && detail.Type == "" {
		detail.Type = "Playlist"
	}

	secContents := extractBrowseSections(root)
	for _, sec := range secContents {
		secMap, ok := sec.(map[string]any)
		if !ok {
			continue
		}
		var items []any
		if shelf, ok := secMap["musicShelfRenderer"].(map[string]any); ok {
			items, _ = shelf["contents"].([]any)
		} else if plShelf, ok := secMap["musicPlaylistShelfRenderer"].(map[string]any); ok {
			items, _ = plShelf["contents"].([]any)
		} else {
			continue
		}
		for _, itm := range items {
			itmMap, ok := itm.(map[string]any)
			if !ok {
				continue
			}
			renderer, ok := itmMap["musicResponsiveListItemRenderer"].(map[string]any)
			if !ok {
				continue
			}
			track := parseResponsiveListItem(renderer)
			if track.ID == "" || track.Title == "" {
				continue
			}
			if track.Artist == "" {
				track.Artist = detail.Artist
			}
			if track.ArtistID == "" {
				track.ArtistID = detail.ArtistID
			}
			if !isPlaylist {
				track.Album = detail.Title
				track.AlbumID = browseID
			}
			if detail.Thumbnail != "" && (!isPlaylist || track.Thumbnail == "") {
				track.Thumbnail = detail.Thumbnail
			}
			track.ResultType = "song"
			detail.Tracks = append(detail.Tracks, track)
		}
	}
	detail.TrackCount = len(detail.Tracks)
	return detail
}

func unwrapPlaylistPanelVideoRenderer(itmMap map[string]any) (map[string]any, bool) {
	if renderer, ok := itmMap["playlistPanelVideoRenderer"].(map[string]any); ok {
		return renderer, true
	}
	if wrapper, ok := itmMap["playlistPanelVideoWrapperRenderer"].(map[string]any); ok {
		if primary, ok := wrapper["primaryRenderer"].(map[string]any); ok {
			if renderer, ok := primary["playlistPanelVideoRenderer"].(map[string]any); ok {
				return renderer, true
			}
		}
	}
	return nil, false
}

func appendNextRadioTracks(dst []RecommendedTrack, root map[string]any, seen map[string]bool, limit int) []RecommendedTrack {
	items := extractNextQueueItems(root)
	for _, itm := range items {
		if len(dst) >= limit {
			break
		}
		itmMap, ok := itm.(map[string]any)
		if !ok {
			continue
		}
		renderer, ok := unwrapPlaylistPanelVideoRenderer(itmMap)
		if !ok {
			continue
		}
		vid, _ := renderer["videoId"].(string)
		if vid == "" || seen[vid] {
			continue
		}
		title := extractRunsText(renderer["title"])
		if title == "" {
			continue
		}

		var artist, artistID, album, albumID string
		if longBy, ok := renderer["longBylineText"].(map[string]any); ok {
			if runs, ok := longBy["runs"].([]any); ok {
				for _, r := range runs {
					rm, ok := r.(map[string]any)
					if !ok {
						continue
					}
					txt := strings.TrimSpace(fmt.Sprint(rm["text"]))
					if txt == "" || txt == "•" || looksLikeAlbum(txt) {
						continue
					}
					if nav, ok := rm["navigationEndpoint"].(map[string]any); ok {
						if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
							bid, _ := browse["browseId"].(string)
							pt := extractPageType(browse)
							if strings.Contains(pt, "ARTIST") {
								if artist == "" {
									artist = txt
									artistID = bid
								}
								continue
							}
							if strings.Contains(pt, "ALBUM") {
								album = txt
								albumID = bid
								continue
							}
						}
					}
					if artist == "" {
						artist = txt
					}
				}
			}
		}
		if artist == "" {
			artist = extractRunsText(renderer["shortBylineText"])
		}

		var dur float64
		if lenObj, ok := renderer["lengthText"].(map[string]any); ok {
			durTxt := extractRunsText(lenObj)
			if isDurationString(durTxt) {
				dur = parseDurationString(durTxt)
			}
		}
		if dur > 480 || (dur > 0 && dur < 45) {
			continue
		}

		thumb := ""
		if thumbObj, ok := renderer["thumbnail"].(map[string]any); ok {
			thumb = extractRawThumbnail(thumbObj)
		}
		if thumb == "" {
			thumb = "https://i.ytimg.com/vi/" + vid + "/hqdefault.jpg"
		}

		cleanTitle, extraArtist := CleanTitle(title)
		if cleanTitle == "" {
			cleanTitle = title
		}
		if artist == "" && extraArtist != "" {
			artist = extraArtist
		}
		artist = cleanArtistToken(artist)

		seen[vid] = true
		dst = append(dst, RecommendedTrack{
			ID:        vid,
			Title:     cleanTitle,
			Artist:    artist,
			ArtistID:  artistID,
			Album:     album,
			AlbumID:   albumID,
			Duration:  dur,
			Thumbnail: thumb,
			StreamURL: fmt.Sprintf("/api/v1/music/ytstream/stream?id=%s&proxy=true", vid),
		})
	}
	return dst
}

// FetchInnerTubeRadio fetches YouTube Music's Up Next radio queue directly via InnerTube /next
// in sub-second latency, returning clean tracks with artist_id and album_id.
func FetchInnerTubeRadio(ctx context.Context, seedID string, limit int) ([]RecommendedTrack, error) {
	seedID = strings.TrimSpace(seedID)
	if len(seedID) != 11 {
		return nil, fmt.Errorf("seed id is not a YouTube video id")
	}
	if limit <= 0 {
		limit = 20
	}

	var tracks []RecommendedTrack
	seen := map[string]bool{seedID: true}
	var lastErr error

	playlistIDs := []string{"RDAMVM" + seedID, "RD" + seedID}
	for i, playlistID := range playlistIDs {
		root, err := innerTubePost(ctx, "next", map[string]any{
			"videoId":                       seedID,
			"playlistId":                    playlistID,
			"isAudioOnly":                   true,
			"enablePersistentPlaylistPanel": true,
		})
		if err != nil {
			lastErr = err
			if i == 0 && ctx.Err() == nil {
				continue
			}
			break
		}
		tracks = appendNextRadioTracks(tracks, root, seen, limit)
		if len(tracks) >= 3 || len(tracks) >= limit {
			break
		}
	}

	if len(tracks) == 0 {
		if lastErr != nil {
			return nil, lastErr
		}
		return nil, fmt.Errorf("innertube next returned no radio tracks for %s", seedID)
	}
	return tracks, nil
}

func extractNextQueueItems(root map[string]any) []any {
	contents, ok := root["contents"].(map[string]any)
	if !ok {
		return nil
	}
	single, ok := contents["singleColumnMusicWatchNextResultsRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	tabbed, ok := single["tabbedRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	watchNext, ok := tabbed["watchNextTabbedResultsRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	tabs, ok := watchNext["tabs"].([]any)
	if !ok || len(tabs) == 0 {
		return nil
	}
	tab0, ok := tabs[0].(map[string]any)["tabRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	tabContent, ok := tab0["content"].(map[string]any)
	if !ok {
		return nil
	}
	queue, ok := tabContent["musicQueueRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	qContent, ok := queue["content"].(map[string]any)
	if !ok {
		return nil
	}
	panel, ok := qContent["playlistPanelRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	items, _ := panel["contents"].([]any)
	return items
}

func extractBrowseSections(root map[string]any) []any {
	contents, ok := root["contents"].(map[string]any)
	if !ok {
		return nil
	}
	if single, ok := contents["singleColumnBrowseResultsRenderer"].(map[string]any); ok {
		if tabs, ok := single["tabs"].([]any); ok && len(tabs) > 0 {
			if tab0, ok := tabs[0].(map[string]any)["tabRenderer"].(map[string]any); ok {
				if tc, ok := tab0["content"].(map[string]any); ok {
					if sl, ok := tc["sectionListRenderer"].(map[string]any); ok {
						sc, _ := sl["contents"].([]any)
						return sc
					}
				}
			}
		}
	}
	if twoCol, ok := contents["twoColumnBrowseResultsRenderer"].(map[string]any); ok {
		if secList, ok := twoCol["secondaryContents"].(map[string]any); ok {
			if sl, ok := secList["sectionListRenderer"].(map[string]any); ok {
				sc, _ := sl["contents"].([]any)
				return sc
			}
		}
	}
	return nil
}

func extractCarouselTitle(carousel map[string]any) string {
	header, ok := carousel["header"].(map[string]any)
	if !ok {
		return ""
	}
	basic, ok := header["musicCarouselShelfBasicHeaderRenderer"].(map[string]any)
	if !ok {
		return ""
	}
	return extractRunsText(basic["title"])
}

func parseTwoRowItem(r map[string]any) SearchResult {
	var out SearchResult
	out.Title = extractRunsText(r["title"])
	out.Subtitle = extractRunsText(r["subtitle"])

	if nav, ok := r["navigationEndpoint"].(map[string]any); ok {
		if browse, ok := nav["browseEndpoint"].(map[string]any); ok {
			bid, _ := browse["browseId"].(string)
			pt := extractPageType(browse)
			out.ID = bid
			if strings.Contains(pt, "ARTIST") {
				out.ArtistID = bid
				out.ResultType = "artist"
			} else if strings.Contains(pt, "ALBUM") {
				out.AlbumID = bid
				out.ResultType = "album"
			} else if strings.Contains(pt, "PLAYLIST") {
				out.ResultType = "playlist"
			}
		} else if watch, ok := nav["watchEndpoint"].(map[string]any); ok {
			out.ID, _ = watch["videoId"].(string)
			out.ResultType = "song"
		}
	}
	if thumbObj, ok := r["thumbnailRenderer"].(map[string]any); ok {
		out.Thumbnail = extractRawThumbnail(thumbObj)
	}
	return out
}

func extractYearToken(s string) string {
	for _, tok := range strings.FieldsFunc(s, func(r rune) bool {
		return r == '•' || r == ',' || r == ' ' || r == '|'
	}) {
		t := strings.TrimSpace(tok)
		if len(t) == 4 {
			if y, err := strconv.Atoi(t); err == nil && y >= 1900 && y <= 2100 {
				return t
			}
		}
	}
	return ""
}

func extractReleaseType(s string) string {
	lower := strings.ToLower(s)
	switch {
	case strings.Contains(lower, "single"):
		return "Single"
	case strings.Contains(lower, "ep"):
		return "EP"
	default:
		return "Album"
	}
}

// HandleSearchRich serves GET /api/v1/music/search/rich?q=...
func HandleSearchRich(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	query := strings.TrimSpace(r.URL.Query().Get("q"))
	if query == "" {
		http.Error(w, "Missing query", http.StatusBadRequest)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), defaultSearchTimeout)
	defer cancel()
	rich, err := SearchInnerTubeRich(ctx, query)
	if err != nil {
		log.Printf("music rich search failed for %q: %v", query, err)
		http.Error(w, "Search failed", http.StatusBadGateway)
		return
	}
	json.NewEncoder(w).Encode(rich)
}

// HandleGetArtist serves GET /api/v1/music/artist?id=<browseId>&name=<name> and /api/v1/music/artist/{id}
func HandleGetArtist(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		id = strings.TrimSpace(r.URL.Query().Get("id"))
	}
	name := strings.TrimSpace(r.URL.Query().Get("name"))
	if id == "" && name == "" {
		http.Error(w, "Missing artist id or name", http.StatusBadRequest)
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), defaultSearchTimeout)
	defer cancel()

	var detail ArtistDetail
	var err error
	if id != "" {
		detail, err = FetchArtistDetail(ctx, id)
		if err != nil && name != "" {
			detail, err = ResolveArtistByName(ctx, name)
		}
	} else {
		detail, err = ResolveArtistByName(ctx, name)
	}
	if err != nil {
		log.Printf("music artist browse failed (id=%q name=%q): %v", id, name, err)
		http.Error(w, "Artist lookup failed", http.StatusBadGateway)
		return
	}
	json.NewEncoder(w).Encode(detail)
}

// HandleGetAlbum serves GET /api/v1/music/album?id=<browseId> and /api/v1/music/album/{id}
func HandleGetAlbum(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		id = strings.TrimSpace(r.URL.Query().Get("id"))
	}
	if id == "" {
		http.Error(w, "Missing album id", http.StatusBadRequest)
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), defaultSearchTimeout)
	defer cancel()

	detail, err := FetchAlbumDetail(ctx, id)
	if err != nil {
		log.Printf("music album browse failed (id=%q): %v", id, err)
		http.Error(w, "Album lookup failed", http.StatusBadGateway)
		return
	}
	json.NewEncoder(w).Encode(detail)
}
