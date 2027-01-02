package youtube

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	ytWebOrigin      = "https://www.youtube.com"
	ytWebInnerTube   = "https://www.youtube.com/youtubei/v1"
	ytWebClientVer   = "2.20260201.00.00"
)

// GoogleAuthProvider supplies the shared encrypted Google session managed by
// LifeOS Settings (single source of truth shared with YouTube Music).
type GoogleAuthProvider struct {
	GetSession  func() (cookie, sapisid, authUser, accountLabel string, authValid, ok bool)
	SignOrigin  func(sapisid, origin string, now time.Time) string
	MarkExpired func(errMsg string)
	SignStream  func(rawURL, id string, ttl time.Duration) string
}

var (
	googleAuthMu       sync.RWMutex
	googleAuthProvider *GoogleAuthProvider

	ytWebHTTPClient = &http.Client{Timeout: 12 * time.Second}
	ytWebPostFn     = innerTubeWebPost
	ytIDRe          = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
)

// SetGoogleAuthProvider wires the shared Google Account session store from main.go.
func SetGoogleAuthProvider(p *GoogleAuthProvider) {
	googleAuthMu.Lock()
	googleAuthProvider = p
	googleAuthMu.Unlock()
}

func getGoogleAuthProvider() *GoogleAuthProvider {
	googleAuthMu.RLock()
	defer googleAuthMu.RUnlock()
	return googleAuthProvider
}

func isValidYouTubeID(id string) bool {
	return ytIDRe.MatchString(strings.TrimSpace(id))
}

func isAllowedVideoRedirectURL(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" {
		return false
	}
	host := strings.ToLower(u.Hostname())
	return strings.HasSuffix(host, ".googlevideo.com") ||
		host == "googlevideo.com" ||
		strings.HasSuffix(host, ".youtube.com") ||
		host == "youtube.com"
}

type ytFeedItem struct {
	ID            string `json:"id"`
	Title         string `json:"title"`
	Uploader      string `json:"uploader"`
	ChannelID     string `json:"channel_id,omitempty"`
	ChannelAvatar string `json:"channel_avatar,omitempty"`
	Thumbnail     string `json:"thumbnail"`
	Duration      int64  `json:"duration"`
	Views         string `json:"views,omitempty"`
	Published     string `json:"published,omitempty"`
	Live          bool   `json:"live"`
	IsShort       bool   `json:"is_short,omitempty"`
	IsMix         bool   `json:"is_mix,omitempty"`
	IsMembersOnly bool   `json:"is_members_only,omitempty"`
	IsPaid        bool   `json:"is_paid,omitempty"`
	IsPremium     bool   `json:"is_premium,omitempty"`
	IsUpcoming    bool   `json:"is_upcoming,omitempty"`
	IsWatched     bool   `json:"is_watched,omitempty"`
}

type ytFeedChip struct {
	Label string `json:"label"`
	Token string `json:"token"`
}

type ytChannelItem struct {
	ChannelID   string `json:"channel_id"`
	Title       string `json:"title"`
	Thumbnail   string `json:"thumbnail"`
	Subscribers string `json:"subscribers,omitempty"`
}

// innerTubeWebPost executes a YouTube WEB InnerTube call. When attachAuth is true
// and a valid Google session exists, it signs the request with SAPISIDHASH for
// `https://www.youtube.com` so Home, Subscriptions, History, Watch Later & Liked work.
func innerTubeWebPost(ctx context.Context, endpoint string, body map[string]any, attachAuth bool) (map[string]any, error) {
	payload := map[string]any{
		"context": map[string]any{
			"client": map[string]any{
				"clientName":    "WEB",
				"clientVersion": ytWebClientVer,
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
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, ytWebInnerTube+"/"+endpoint+"?prettyPrint=false", bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:134.0) Gecko/20100101 Firefox/134.0")
	req.Header.Set("Origin", ytWebOrigin)
	req.Header.Set("Referer", ytWebOrigin+"/")

	prov := getGoogleAuthProvider()
	if attachAuth && prov != nil && prov.GetSession != nil {
		cookie, sapisid, authUser, _, authValid, ok := prov.GetSession()
		if ok && authValid && cookie != "" && sapisid != "" {
			req.Header.Set("Cookie", cookie)
			if prov.SignOrigin != nil {
				req.Header.Set("Authorization", prov.SignOrigin(sapisid, ytWebOrigin, time.Now()))
			}
			req.Header.Set("X-Origin", ytWebOrigin)
			if authUser == "" {
				authUser = "0"
			}
			req.Header.Set("X-Goog-AuthUser", authUser)
			req.Header.Set("X-Youtube-Client-Name", "1")
		}
	}

	resp, err := ytWebHTTPClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		if attachAuth && prov != nil && prov.MarkExpired != nil {
			prov.MarkExpired(fmt.Sprintf("YouTube session expired (HTTP %d) — please reconnect in Settings", resp.StatusCode))
		}
		return nil, fmt.Errorf("youtube %s returned HTTP %d (auth expired)", endpoint, resp.StatusCode)
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("youtube %s returned HTTP %d", endpoint, resp.StatusCode)
	}

	var root map[string]any
	if err := json.NewDecoder(io.LimitReader(resp.Body, 12*1024*1024)).Decode(&root); err != nil {
		return nil, err
	}
	return root, nil
}

// innerTubeWebSearch searches YouTube via InnerTube WEB (fallback when NewPipe bridge is offline).
func innerTubeWebSearch(ctx context.Context, query string) ([]searchResult, error) {
	return innerTubeWebSearchFiltered(ctx, query, "")
}

func innerTubeWebSearchFiltered(ctx context.Context, query, filter string) ([]searchResult, error) {
	body := map[string]any{"query": query}
	switch strings.ToLower(strings.TrimSpace(filter)) {
	case "videos":
		body["params"] = "EgIQAQ%3D%3D"
	case "live":
		body["params"] = "EgJAAQ%3D%3D"
	case "today":
		body["params"] = "EgIIAg%3D%3D"
	case "week":
		body["params"] = "EgIIAw%3D%3D"
	}
	root, err := ytWebPostFn(ctx, "search", body, true)
	if err != nil {
		return nil, err
	}
	items := extractYTFeedItems(root)
	out := make([]searchResult, 0, len(items))
	for _, it := range items {
		out = append(out, searchResult{
			ID:            it.ID,
			Title:         it.Title,
			Uploader:      it.Uploader,
			ChannelID:     it.ChannelID,
			ChannelAvatar: it.ChannelAvatar,
			Duration:      it.Duration,
			Thumbnail:     it.Thumbnail,
			Views:         it.Views,
			Published:     it.Published,
			Live:          it.Live,
			IsShort:       it.IsShort,
			IsMix:         it.IsMix,
			IsMembersOnly: it.IsMembersOnly,
			IsPaid:        it.IsPaid,
			IsPremium:     it.IsPremium,
			IsUpcoming:    it.IsUpcoming,
			IsWatched:     it.IsWatched,
		})
	}
	return out, nil
}

// handleAccountStatus serves GET /api/v1/youtube/account-status (masked; never leaks cookies).
func handleAccountStatus(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	prov := getGoogleAuthProvider()
	if prov == nil || prov.GetSession == nil {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"connected":     false,
			"auth_valid":    false,
			"account_label": "",
		})
		return
	}
	_, _, _, label, authValid, ok := prov.GetSession()
	_ = json.NewEncoder(w).Encode(map[string]any{
		"connected":     ok,
		"auth_valid":    ok && authValid,
		"account_label": label,
	})
}

// handleFeed serves GET /api/v1/youtube/feed?tab=home|subscriptions|history|watch_later|liked&continuation=...
func handleFeed(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	tab := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("tab")))
	if tab == "" {
		tab = "home"
	}
	continuation := strings.TrimSpace(r.URL.Query().Get("continuation"))

	var browseID string
	requiresAuth := false
	switch tab {
	case "home":
		browseID = "FEwhat_to_watch"
	case "subscriptions":
		browseID = "FEsubscriptions"
		requiresAuth = true
	case "history":
		browseID = "FEhistory"
		requiresAuth = true
	case "watch_later":
		browseID = "VLWL"
		requiresAuth = true
	case "liked":
		browseID = "VLLL"
		requiresAuth = true
	default:
		http.Error(w, `{"error":"invalid feed tab"}`, http.StatusBadRequest)
		return
	}

	prov := getGoogleAuthProvider()
	connected := false
	authValid := false
	if prov != nil && prov.GetSession != nil {
		_, _, _, _, authValid, connected = prov.GetSession()
	}
	if requiresAuth && (!connected || !authValid) {
		w.WriteHeader(http.StatusUnauthorized)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"error":         "Google account required for this feed",
			"auth_required": true,
			"items":         []ytFeedItem{},
			"shorts":        []ytFeedItem{},
		})
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()

	body := map[string]any{}
	if continuation != "" {
		body["continuation"] = continuation
	} else {
		body["browseId"] = browseID
	}

	root, err := ytWebPostFn(ctx, "browse", body, connected && authValid)
	if err != nil {
		code := http.StatusBadGateway
		authReq := false
		if strings.Contains(err.Error(), "auth expired") {
			code = http.StatusUnauthorized
			authReq = true
		}
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"error":         err.Error(),
			"auth_required": authReq,
			"items":         []ytFeedItem{},
			"shorts":        []ytFeedItem{},
		})
		return
	}

	items, shorts := extractYTFeedAndShorts(root)
	nextCont := extractYTContinuationToken(root)
	chips := extractYTFeedChips(root)
	usedFallback := false

	// If Home returned empty (e.g., signed-out session or unsupported chip continuation),
	// retry main FEwhat_to_watch or fall back to live popular tech/general feed so the UI is never blank.
	if tab == "home" && len(items) == 0 && len(shorts) == 0 {
		if continuation != "" {
			if homeRoot, hErr := ytWebPostFn(ctx, "browse", map[string]any{"browseId": "FEwhat_to_watch"}, connected && authValid); hErr == nil {
				items, shorts = extractYTFeedAndShorts(homeRoot)
				nextCont = extractYTContinuationToken(homeRoot)
				if len(chips) == 0 {
					chips = extractYTFeedChips(homeRoot)
				}
			}
		}
		if len(items) == 0 && len(shorts) == 0 {
			if sRoot, sErr := ytWebPostFn(ctx, "search", map[string]any{"query": "popular videos today", "params": "EgIQAQ%3D%3D"}, false); sErr == nil {
				items, shorts = extractYTFeedAndShorts(sRoot)
				usedFallback = len(items) > 0 || len(shorts) > 0
			}
		}
	}

	if items == nil {
		items = []ytFeedItem{}
	}
	if shorts == nil {
		shorts = []ytFeedItem{}
	}
	resp := map[string]any{
		"tab":           tab,
		"authenticated": connected && authValid,
		"items":         items,
		"shorts":        shorts,
	}
	if usedFallback {
		resp["fallback"] = true
	}
	if nextCont != "" {
		resp["continuation"] = nextCont
	}
	if len(chips) > 0 {
		resp["chips"] = chips
	}
	_ = json.NewEncoder(w).Encode(resp)
}

// handleSubscriptions serves GET /api/v1/youtube/subscriptions from FEchannels.
func handleSubscriptions(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	prov := getGoogleAuthProvider()
	if prov == nil || prov.GetSession == nil {
		w.WriteHeader(http.StatusUnauthorized)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"error":         "Google account not connected",
			"auth_required": true,
			"channels":      []ytChannelItem{},
		})
		return
	}
	_, _, _, _, authValid, ok := prov.GetSession()
	if !ok || !authValid {
		w.WriteHeader(http.StatusUnauthorized)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"error":         "Google account required for subscriptions",
			"auth_required": true,
			"channels":      []ytChannelItem{},
		})
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()
	root, err := ytWebPostFn(ctx, "browse", map[string]any{"browseId": "FEchannels"}, true)
	if err != nil {
		code := http.StatusBadGateway
		if strings.Contains(err.Error(), "auth expired") {
			code = http.StatusUnauthorized
		}
		w.WriteHeader(code)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"error":    err.Error(),
			"channels": []ytChannelItem{},
		})
		return
	}

	channels := extractYTChannels(root)
	if channels == nil {
		channels = []ytChannelItem{}
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"channels": channels})
}

var ytAdNodeKeys = map[string]bool{
	"adSlotRenderer":              true,
	"promotedSparklesWebRenderer": true,
	"inFeedAdLayoutRenderer":      true,
	"displayAdRenderer":           true,
	"bannerPromoRenderer":         true,
	"searchPyvRenderer":           true,
	"statementBannerRenderer":     true,
	"brandVideoSingletonRenderer": true,
	"promotedVideoRenderer":       true,
	"sparkleAdRenderer":           true,
}

var ytPriorityWalkKeys = []string{
	"contents",
	"onResponseReceivedActions",
	"appendContinuationItemsAction",
	"continuationItems",
	"twoColumnBrowseResultsRenderer",
	"twoColumnSearchResultsRenderer",
	"primaryContents",
	"secondaryResults",
	"sectionListRenderer",
	"tabs",
	"tabRenderer",
	"richGridRenderer",
	"itemSectionRenderer",
	"richItemRenderer",
	"richSectionRenderer",
	"richShelfRenderer",
	"reelShelfRenderer",
	"shelfRenderer",
	"horizontalListRenderer",
	"gridRenderer",
	"content",
	"items",
	"item",
}

func isAdOrPromoNode(m map[string]any) bool {
	for k := range m {
		if ytAdNodeKeys[k] {
			return true
		}
	}
	return false
}

func sortedRemainingKeys(m map[string]any, visited map[string]bool) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		if !visited[k] {
			keys = append(keys, k)
		}
	}
	sort.Strings(keys)
	return keys
}

// extractYTFeedItems returns combined ordered items (videos first, then Shorts)
// for legacy callers such as search/related/channel tabs.
func extractYTFeedItems(root map[string]any) []ytFeedItem {
	videos, shorts := extractYTFeedAndShorts(root)
	out := make([]ytFeedItem, 0, len(videos)+len(shorts))
	out = append(out, videos...)
	out = append(out, shorts...)
	return out
}

// extractYTFeedAndShorts walks YouTube InnerTube JSON deterministically
// (preserving exact array order instead of random Go map iteration), strips ad
// and promo slots, and separates regular 16:9 videos from 9:16 Shorts.
func extractYTFeedAndShorts(root map[string]any) (videos []ytFeedItem, shorts []ytFeedItem) {
	seenVideos := make(map[string]bool)
	seenShorts := make(map[string]bool)

	addItem := func(item ytFeedItem) {
		if item.IsShort {
			if len(shorts) < 30 && !seenShorts[item.ID] && !seenVideos[item.ID] {
				seenShorts[item.ID] = true
				shorts = append(shorts, item)
			}
			return
		}
		if len(videos) < 60 && !seenVideos[item.ID] {
			seenVideos[item.ID] = true
			videos = append(videos, item)
		}
	}

	var walk func(v any)
	walk = func(v any) {
		if len(videos) >= 60 && len(shorts) >= 30 {
			return
		}
		switch node := v.(type) {
		case map[string]any:
			if isAdOrPromoNode(node) {
				return
			}
			for _, key := range []string{"videoRenderer", "videoWithContextRenderer", "compactVideoRenderer", "playlistVideoRenderer", "gridVideoRenderer"} {
				if vr, ok := node[key].(map[string]any); ok {
					if item, ok := parseYTVideoRenderer(vr); ok {
						addItem(item)
					}
					return
				}
			}
			if lvm, ok := node["lockupViewModel"].(map[string]any); ok {
				if item, ok := parseYTLockupViewModel(lvm); ok {
					addItem(item)
				}
				return
			}
			if slvm, ok := node["shortsLockupViewModel"].(map[string]any); ok {
				if item, ok := parseYTShortsLockup(slvm); ok {
					addItem(item)
				}
				return
			}
			if rir, ok := node["reelItemRenderer"].(map[string]any); ok {
				if item, ok := parseYTReelItem(rir); ok {
					addItem(item)
				}
				return
			}
			// Walk known layout container keys in fixed YouTube display order,
			// then any remaining keys alphabetically for 100% deterministic output.
			visited := make(map[string]bool)
			for _, pk := range ytPriorityWalkKeys {
				if child, exists := node[pk]; exists {
					visited[pk] = true
					walk(child)
				}
			}
			for _, rk := range sortedRemainingKeys(node, visited) {
				if rk == "trackingParams" || rk == "loggingDirectives" || rk == "responseContext" || rk == "topbar" || rk == "header" || rk == "microformat" {
					continue
				}
				walk(node[rk])
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return videos, shorts
}

func extractBestPortraitSourceThumbnail(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	arr, ok := m["sources"].([]any)
	if !ok || len(arr) == 0 {
		return ""
	}
	var best string
	bestScore := -1.0
	for _, entry := range arr {
		tm, ok := entry.(map[string]any)
		if !ok {
			continue
		}
		u, _ := tm["url"].(string)
		if u == "" {
			continue
		}
		w, _ := tm["width"].(float64)
		h, _ := tm["height"].(float64)
		// Strongly prefer true portrait (9:16) Short thumbnails over letterboxed landscape frames.
		score := h
		if h > w && w > 0 {
			score += 10000
		}
		if strings.Contains(u, "sardefault") || strings.Contains(u, "oar2") || strings.Contains(u, "frame0") {
			score += 2000
		}
		if score >= bestScore || best == "" {
			best = u
			bestScore = score
		}
	}
	if strings.HasPrefix(best, "//") {
		best = "https:" + best
	}
	return best
}

func parseYTShortsAccessibility(acc string) (title, views, published string) {
	clean := strings.TrimSpace(acc)
	clean = strings.TrimSuffix(clean, " - play Short")
	clean = strings.TrimSuffix(clean, " - play short")
	parts := strings.Split(clean, ",")
	if len(parts) == 0 {
		return "", "", ""
	}
	// Work backwards for views / ago segments when present
	idx := len(parts) - 1
	for idx > 0 {
		p := strings.TrimSpace(parts[idx])
		low := strings.ToLower(p)
		if published == "" && strings.Contains(low, "ago") {
			published = p
			idx--
			continue
		}
		if views == "" && (strings.Contains(low, "view") || strings.Contains(low, "no views")) {
			views = p
			idx--
			continue
		}
		break
	}
	title = strings.TrimSpace(strings.Join(parts[:idx+1], ","))
	return title, views, published
}

func parseYTShortsLockup(slvm map[string]any) (ytFeedItem, bool) {
	var id, rweThumb string
	if onTap, ok := slvm["onTap"].(map[string]any); ok {
		if cmd, ok := onTap["innertubeCommand"].(map[string]any); ok {
			if rwe, ok := cmd["reelWatchEndpoint"].(map[string]any); ok {
				id, _ = rwe["videoId"].(string)
				rweThumb = extractYTBestThumbnail(rwe["thumbnail"])
			}
		}
	}
	if id == "" {
		if ent, ok := slvm["entityId"].(string); ok {
			id = strings.TrimPrefix(strings.TrimPrefix(ent, "shorts-shelf-item-"), "shorts-grid-item-")
		}
	}
	id = strings.TrimSpace(id)
	if !isValidYouTubeID(id) {
		return ytFeedItem{}, false
	}

	var title, views, published string
	if ov, ok := slvm["overlayMetadata"].(map[string]any); ok {
		title = extractYTViewModelText(ov["primaryText"])
		// YouTube 2026/2027 puts views/published in overlayMetadata.secondRow.metadataParts
		if sr, ok := ov["secondRow"].(map[string]any); ok {
			if parts, ok := sr["metadataParts"].([]any); ok {
				for _, p := range parts {
					if pm, ok := p.(map[string]any); ok {
						txt := extractYTViewModelText(pm["text"])
						if txt == "" {
							continue
						}
						if views == "" {
							views = txt
						} else if published == "" {
							published = txt
						}
					}
				}
			}
		}
		if views == "" {
			views = extractYTViewModelText(ov["secondaryText"])
		}
	}
	if acc, ok := slvm["accessibilityText"].(string); ok && strings.TrimSpace(acc) != "" {
		accTitle, accViews, accPub := parseYTShortsAccessibility(acc)
		if title == "" {
			title = accTitle
		}
		if views == "" {
			views = accViews
		}
		if published == "" {
			published = accPub
		}
	}
	if title == "" {
		return ytFeedItem{}, false
	}

	// Real 2026/2027 Shorts thumbnail lives at thumbnailViewModel.thumbnailViewModel.image.sources
	thumb := ""
	if outer, ok := slvm["thumbnailViewModel"].(map[string]any); ok {
		if inner, ok := outer["thumbnailViewModel"].(map[string]any); ok {
			thumb = extractBestPortraitSourceThumbnail(inner["image"])
		}
		if thumb == "" {
			thumb = extractBestPortraitSourceThumbnail(outer["image"])
		}
	}
	if thumb == "" && rweThumb != "" {
		thumb = rweThumb
	}
	if thumb == "" {
		thumb = extractBestPortraitSourceThumbnail(slvm["thumbnail"])
	}
	if thumb == "" {
		thumb = "https://i.ytimg.com/vi/" + id + "/oar2.jpg"
	}

	return ytFeedItem{
		ID:        id,
		Title:     title,
		Thumbnail: thumb,
		Views:     views,
		Published: published,
		IsShort:   true,
	}, true
}

func parseYTReelItem(rir map[string]any) (ytFeedItem, bool) {
	id, _ := rir["videoId"].(string)
	id = strings.TrimSpace(id)
	if !isValidYouTubeID(id) {
		return ytFeedItem{}, false
	}
	title := extractYTText(rir["headline"])
	if title == "" {
		return ytFeedItem{}, false
	}
	thumb := extractYTBestThumbnail(rir["thumbnail"])
	if thumb == "" {
		thumb = "https://i.ytimg.com/vi/" + id + "/oar2.jpg"
	}
	views := extractYTText(rir["viewCountText"])
	return ytFeedItem{
		ID:        id,
		Title:     title,
		Thumbnail: thumb,
		Views:     views,
		IsShort:   true,
	}, true
}

func extractYTContinuationToken(root map[string]any) string {
	var found string
	var walk func(v any)
	walk = func(v any) {
		if found != "" {
			return
		}
		switch node := v.(type) {
		case map[string]any:
			if cir, ok := node["continuationItemRenderer"].(map[string]any); ok {
				if ep, ok := cir["continuationEndpoint"].(map[string]any); ok {
					if cc, ok := ep["continuationCommand"].(map[string]any); ok {
						if tok, ok := cc["token"].(string); ok && strings.TrimSpace(tok) != "" {
							found = strings.TrimSpace(tok)
							return
						}
					}
				}
			}
			keys := sortedRemainingKeys(node, nil)
			for _, k := range keys {
				walk(node[k])
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	return found
}

// extractYTFeedChips returns clean Home topic filter chips:
// - Always places "All" first.
// - Drops broken/unsupported "Custom feed" / "For you" chips or empty-token chips.
func extractYTFeedChips(root map[string]any) []ytFeedChip {
	var chips []ytFeedChip
	hasAll := false
	seen := make(map[string]bool)

	var walk func(v any)
	walk = func(v any) {
		if len(chips) >= 18 {
			return
		}
		switch node := v.(type) {
		case map[string]any:
			if ccr, ok := node["chipCloudChipRenderer"].(map[string]any); ok {
				label := strings.TrimSpace(extractYTText(ccr["text"]))
				low := strings.ToLower(label)
				if label == "" || seen[low] {
					return
				}
				var tok string
				if nav, ok := ccr["navigationEndpoint"].(map[string]any); ok {
					if cc, ok := nav["continuationCommand"].(map[string]any); ok {
						tok = strings.TrimSpace(fmt.Sprint(cc["token"]))
						if tok == "<nil>" {
							tok = ""
						}
					}
				}
				// Skip YouTube's empty/experimental "Custom feed" chip that yields blank results.
				if low == "custom feed" || low == "your feed" || low == "new to you" && tok == "" {
					return
				}
				if low == "all" {
					seen[low] = true
					hasAll = true
					return
				}
				if tok == "" {
					return
				}
				seen[low] = true
				chips = append(chips, ytFeedChip{Label: label, Token: tok})
				return
			}
			keys := sortedRemainingKeys(node, nil)
			for _, k := range keys {
				walk(node[k])
			}
		case []any:
			for _, child := range node {
				walk(child)
			}
		}
	}
	walk(root)
	if hasAll || len(chips) > 0 {
		out := make([]ytFeedChip, 0, len(chips)+1)
		out = append(out, ytFeedChip{Label: "All", Token: ""})
		out = append(out, chips...)
		return out
	}
	return nil
}

func extractYTAvatarImageFromDecorated(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	if dav, ok := m["decoratedAvatarViewModel"].(map[string]any); ok {
		if av, ok := dav["avatar"].(map[string]any); ok {
			if avm, ok := av["avatarViewModel"].(map[string]any); ok {
				if url := extractYTBestSourceThumbnail(avm["image"]); url != "" {
					return url
				}
			}
		}
	}
	// Collaboration videos use avatarStackViewModel
	if stack, ok := m["avatarStackViewModel"].(map[string]any); ok {
		if avatars, ok := stack["avatars"].([]any); ok && len(avatars) > 0 {
			if a0, ok := avatars[0].(map[string]any); ok {
				if avm, ok := a0["avatarViewModel"].(map[string]any); ok {
					if url := extractYTBestSourceThumbnail(avm["image"]); url != "" {
						return url
					}
				}
			}
		}
	}
	return ""
}

// parseYTLockupViewModel extracts feed videos from YouTube's newer WEB
// lockupViewModel format (used by Home, Subscriptions, History & Liked feeds).
func parseYTLockupViewModel(lvm map[string]any) (ytFeedItem, bool) {
	contentType, _ := lvm["contentType"].(string)
	isMix := false
	switch contentType {
	case "", "LOCKUP_CONTENT_TYPE_VIDEO":
	case "LOCKUP_CONTENT_TYPE_PLAYLIST":
		// Keep mixes labeled cleanly only if contentId is a valid RD mix? Skip non-11-char playlists.
		isMix = true
	default:
		return ytFeedItem{}, false
	}
	id, _ := lvm["contentId"].(string)
	id = strings.TrimSpace(id)
	if !isValidYouTubeID(id) {
		return ytFeedItem{}, false
	}

	meta, _ := lvm["metadata"].(map[string]any)
	lmm, _ := meta["lockupMetadataViewModel"].(map[string]any)
	if lmm == nil {
		return ytFeedItem{}, false
	}
	title := extractYTViewModelText(lmm["title"])
	if title == "" {
		return ytFeedItem{}, false
	}

	var uploader, channelID, views, published string
	isMembersOnly := false
	isPaid := false
	isPremium := false
	isUpcoming := false
	if cmeta, ok := lmm["metadata"].(map[string]any); ok {
		if cmvm, ok := cmeta["contentMetadataViewModel"].(map[string]any); ok {
			if rows, ok := cmvm["metadataRows"].([]any); ok {
				for rowIdx, r := range rows {
					rm, ok := r.(map[string]any)
					if !ok {
						continue
					}
					parts, _ := rm["metadataParts"].([]any)
					for partIdx, p := range parts {
						pm, ok := p.(map[string]any)
						if !ok {
							continue
						}
						txt := extractYTViewModelText(pm["text"])
						if txt == "" {
							continue
						}
						lower := strings.ToLower(txt)
						if strings.Contains(lower, "members only") || strings.Contains(lower, "sponsors only") {
							isMembersOnly = true
							continue
						}
						if strings.Contains(lower, "buy or rent") || strings.Contains(lower, "rent or buy") || strings.Contains(lower, "available for purchase") || strings.HasPrefix(lower, "from $") || strings.HasPrefix(lower, "from €") {
							isPaid = true
							continue
						}
						if strings.Contains(lower, "youtube premium") || lower == "premium" {
							isPremium = true
							continue
						}
						if strings.Contains(lower, "upcoming") || strings.Contains(lower, "premieres") {
							isUpcoming = true
						}
						if rowIdx == 0 && partIdx == 0 && !strings.Contains(lower, "view") && !strings.Contains(lower, "watching") && !strings.Contains(lower, "ago") {
							uploader = txt
							if channelID == "" {
								channelID = extractYTChannelIDFromCommandRuns(pm["text"])
							}
							continue
						}
						if strings.Contains(lower, "view") || strings.Contains(lower, "watching") {
							if views == "" {
								views = txt
							}
						} else if published == "" && (strings.Contains(lower, "ago") || strings.Contains(lower, "streamed") || strings.Contains(lower, "premiered") || rowIdx > 0) {
							published = txt
						} else if uploader == "" {
							uploader = txt
						}
					}
				}
			}
		}
	}
	if channelID == "" {
		channelID = extractYTChannelIDFromAvatar(lmm["image"])
	}
	channelAvatar := extractYTAvatarImageFromDecorated(lmm["image"])

	thumb := ""
	var duration int64
	var live bool
	var isShort bool
	if ci, ok := lvm["contentImage"].(map[string]any); ok {
		if tvm, ok := ci["thumbnailViewModel"].(map[string]any); ok {
			thumb = extractYTBestSourceThumbnail(tvm["image"])
			duration, live = extractYTLockupOverlayDuration(tvm["overlays"])
		}
	}
	if rc, ok := lvm["rendererContext"].(map[string]any); ok {
		if cc, ok := rc["commandContext"].(map[string]any); ok {
			if ot, ok := cc["onTap"].(map[string]any); ok {
				if cmd, ok := ot["innertubeCommand"].(map[string]any); ok {
					if cmd["reelWatchEndpoint"] != nil {
						isShort = true
					}
					if we, ok := cmd["watchEndpoint"].(map[string]any); ok {
						if pl, _ := we["playlistId"].(string); strings.HasPrefix(pl, "RD") {
							isMix = true
						}
					}
				}
			}
		}
	}
	if thumb == "" {
		thumb = "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
	}

	return ytFeedItem{
		ID:            id,
		Title:         title,
		Uploader:      uploader,
		ChannelID:     channelID,
		ChannelAvatar: channelAvatar,
		Thumbnail:     thumb,
		Duration:      duration,
		Views:         views,
		Published:     published,
		Live:          live,
		IsShort:       isShort,
		IsMix:         isMix,
		IsMembersOnly: isMembersOnly,
		IsPaid:        isPaid,
		IsPremium:     isPremium,
		IsUpcoming:    isUpcoming,
	}, true
}

func extractYTViewModelText(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	if s, ok := m["content"].(string); ok {
		return strings.TrimSpace(s)
	}
	return extractYTText(m)
}

func extractYTChannelIDFromCommandRuns(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	runs, ok := m["commandRuns"].([]any)
	if !ok {
		return ""
	}
	for _, r := range runs {
		if rm, ok := r.(map[string]any); ok {
			if bid := extractBrowseChannelIDFromOnTap(rm["onTap"]); bid != "" {
				return bid
			}
		}
	}
	return ""
}

func extractYTChannelIDFromAvatar(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	dav, ok := m["decoratedAvatarViewModel"].(map[string]any)
	if !ok {
		return ""
	}
	rc, ok := dav["rendererContext"].(map[string]any)
	if !ok {
		return ""
	}
	cc, ok := rc["commandContext"].(map[string]any)
	if !ok {
		return ""
	}
	return extractBrowseChannelIDFromOnTap(cc["onTap"])
}

func extractBrowseChannelIDFromOnTap(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	cmd, ok := m["innertubeCommand"].(map[string]any)
	if !ok {
		return ""
	}
	be, ok := cmd["browseEndpoint"].(map[string]any)
	if !ok {
		return ""
	}
	if bid, ok := be["browseId"].(string); ok && strings.HasPrefix(bid, "UC") {
		return bid
	}
	return ""
}

func extractYTBestSourceThumbnail(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	arr, ok := m["sources"].([]any)
	if !ok || len(arr) == 0 {
		return ""
	}
	var best string
	var bestW float64
	for _, entry := range arr {
		if tm, ok := entry.(map[string]any); ok {
			u, _ := tm["url"].(string)
			w, _ := tm["width"].(float64)
			if u != "" && (w >= bestW || best == "") {
				best = u
				bestW = w
			}
		}
	}
	if strings.HasPrefix(best, "//") {
		best = "https:" + best
	}
	return best
}

func extractYTLockupOverlayDuration(v any) (int64, bool) {
	arr, ok := v.([]any)
	if !ok {
		return 0, false
	}
	for _, ov := range arr {
		om, ok := ov.(map[string]any)
		if !ok {
			continue
		}
		bot, ok := om["thumbnailBottomOverlayViewModel"].(map[string]any)
		if !ok {
			continue
		}
		badges, _ := bot["badges"].([]any)
		for _, b := range badges {
			bm, ok := b.(map[string]any)
			if !ok {
				continue
			}
			tb, ok := bm["thumbnailBadgeViewModel"].(map[string]any)
			if !ok {
				continue
			}
			style, _ := tb["badgeStyle"].(string)
			txt, _ := tb["text"].(string)
			if strings.Contains(style, "LIVE") || strings.EqualFold(strings.TrimSpace(txt), "LIVE") {
				return 0, true
			}
			if dur, isLive := parseYTDuration(txt); dur > 0 || isLive {
				return dur, isLive
			}
		}
	}
	return 0, false
}

func hasBadgeLabel(v any, needle string) bool {
	arr, ok := v.([]any)
	if !ok {
		return false
	}
	n := strings.ToLower(needle)
	for _, item := range arr {
		if m, ok := item.(map[string]any); ok {
			if br, ok := m["metadataBadgeRenderer"].(map[string]any); ok {
				lbl, _ := br["label"].(string)
				style, _ := br["style"].(string)
				if strings.Contains(strings.ToLower(lbl), n) || strings.Contains(strings.ToLower(style), n) {
					return true
				}
			}
		}
	}
	return false
}

func parseYTVideoRenderer(vr map[string]any) (ytFeedItem, bool) {
	id, _ := vr["videoId"].(string)
	id = strings.TrimSpace(id)
	if !isValidYouTubeID(id) {
		return ytFeedItem{}, false
	}
	title := extractYTText(vr["title"])
	if title == "" {
		title = extractYTText(vr["headline"])
	}
	if title == "" {
		return ytFeedItem{}, false
	}

	uploader := extractYTText(vr["ownerText"])
	if uploader == "" {
		uploader = extractYTText(vr["longBylineText"])
	}
	if uploader == "" {
		uploader = extractYTText(vr["shortBylineText"])
	}

	channelID := extractYTChannelIDFromOwner(vr["ownerText"])
	if channelID == "" {
		channelID = extractYTChannelIDFromOwner(vr["longBylineText"])
	}
	if channelID == "" {
		channelID = extractYTChannelIDFromOwner(vr["shortBylineText"])
	}

	var channelAvatar string
	if ctsr, ok := vr["channelThumbnailSupportedRenderers"].(map[string]any); ok {
		if ctwlr, ok := ctsr["channelThumbnailWithLinkRenderer"].(map[string]any); ok {
			channelAvatar = extractYTBestThumbnail(ctwlr["thumbnail"])
		}
	}
	if channelAvatar == "" {
		channelAvatar = extractYTBestThumbnail(vr["channelThumbnail"])
	}

	thumb := extractYTBestThumbnail(vr["thumbnail"])
	if thumb == "" {
		thumb = "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
	}

	durText := extractYTText(vr["lengthText"])
	if durText == "" {
		if durSecStr, ok := vr["lengthSeconds"].(string); ok {
			if secs, err := strconv.ParseInt(durSecStr, 10, 64); err == nil {
				durText = strconv.FormatInt(secs, 10)
			}
		}
	}
	duration, live := parseYTDuration(durText)
	if !live {
		live = hasLiveBadge(vr["badges"])
	}
	isMembersOnly := hasBadgeLabel(vr["badges"], "members") || hasBadgeLabel(vr["badges"], "sponsors")
	isPaid := hasBadgeLabel(vr["badges"], "buy") ||
		hasBadgeLabel(vr["badges"], "rent") ||
		hasBadgeLabel(vr["badges"], "paid") ||
		hasBadgeLabel(vr["badges"], "ypc") ||
		hasBadgeLabel(vr["badges"], "purchase")
	isPremium := hasBadgeLabel(vr["badges"], "premium")
	if nav, ok := vr["navigationEndpoint"].(map[string]any); ok {
		if nav["ypcGetOffersEndpoint"] != nil || nav["commerceActionEndpoint"] != nil {
			isPaid = true
		}
	}
	isUpcoming := vr["upcomingEventData"] != nil || hasBadgeLabel(vr["badges"], "upcoming")
	isWatched := false
	isShort := false
	isMix := false

	if nav, ok := vr["navigationEndpoint"].(map[string]any); ok {
		if nav["reelWatchEndpoint"] != nil {
			isShort = true
		}
		if we, ok := nav["watchEndpoint"].(map[string]any); ok {
			if pl, _ := we["playlistId"].(string); strings.HasPrefix(pl, "RD") {
				isMix = true
			}
		}
	}
	if overlays, ok := vr["thumbnailOverlays"].([]any); ok {
		for _, ov := range overlays {
			om, ok := ov.(map[string]any)
			if !ok {
				continue
			}
			if ts, ok := om["thumbnailOverlayTimeStatusRenderer"].(map[string]any); ok {
				if style, _ := ts["style"].(string); strings.EqualFold(style, "SHORTS") {
					isShort = true
				}
				if style, _ := ts["style"].(string); strings.EqualFold(style, "UPCOMING") {
					isUpcoming = true
				}
			}
			if rp, ok := om["thumbnailOverlayResumePlaybackRenderer"].(map[string]any); ok {
				if pct, ok := rp["percentDurationWatched"].(float64); ok && pct >= 90 {
					isWatched = true
				}
			}
		}
	}

	views := extractYTText(vr["shortViewCountText"])
	if views == "" {
		views = extractYTText(vr["viewCountText"])
	}
	published := extractYTText(vr["publishedTimeText"])

	return ytFeedItem{
		ID:            id,
		Title:         title,
		Uploader:      uploader,
		ChannelID:     channelID,
		ChannelAvatar: channelAvatar,
		Thumbnail:     thumb,
		Duration:      duration,
		Views:         views,
		Published:     published,
		Live:          live,
		IsShort:       isShort,
		IsMix:         isMix,
		IsMembersOnly: isMembersOnly,
		IsPaid:        isPaid,
		IsPremium:     isPremium,
		IsUpcoming:    isUpcoming,
		IsWatched:     isWatched,
	}, true
}

func extractYTChannels(root map[string]any) []ytChannelItem {
	var out []ytChannelItem
	seen := make(map[string]bool)

	var walk func(v any)
	walk = func(v any) {
		if len(out) >= 100 {
			return
		}
		switch node := v.(type) {
		case map[string]any:
			if cr, ok := node["channelRenderer"].(map[string]any); ok {
				cid, _ := cr["channelId"].(string)
				cid = strings.TrimSpace(cid)
				title := extractYTText(cr["title"])
				if cid != "" && title != "" && !seen[cid] {
					seen[cid] = true
					out = append(out, ytChannelItem{
						ChannelID:   cid,
						Title:       title,
						Thumbnail:   extractYTBestThumbnail(cr["thumbnail"]),
						Subscribers: extractYTText(cr["subscriberCountText"]),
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
	return out
}

func extractYTText(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	if s, ok := m["simpleText"].(string); ok && strings.TrimSpace(s) != "" {
		return strings.TrimSpace(s)
	}
	if runs, ok := m["runs"].([]any); ok {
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
	return ""
}

func extractYTChannelIDFromOwner(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	runs, ok := m["runs"].([]any)
	if !ok {
		return ""
	}
	for _, r := range runs {
		if rm, ok := r.(map[string]any); ok {
			if nav, ok := rm["navigationEndpoint"].(map[string]any); ok {
				if be, ok := nav["browseEndpoint"].(map[string]any); ok {
					if bid, ok := be["browseId"].(string); ok && strings.HasPrefix(bid, "UC") {
						return bid
					}
				}
			}
		}
	}
	return ""
}

func extractYTBestThumbnail(v any) string {
	m, ok := v.(map[string]any)
	if !ok {
		return ""
	}
	arr, ok := m["thumbnails"].([]any)
	if !ok || len(arr) == 0 {
		return ""
	}
	var best string
	var bestW float64
	for _, entry := range arr {
		if tm, ok := entry.(map[string]any); ok {
			u, _ := tm["url"].(string)
			w, _ := tm["width"].(float64)
			if u != "" && (w >= bestW || best == "") {
				best = u
				bestW = w
			}
		}
	}
	if strings.HasPrefix(best, "//") {
		best = "https:" + best
	}
	return best
}

func parseYTDuration(raw string) (int64, bool) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return 0, false
	}
	if strings.EqualFold(s, "LIVE") {
		return 0, true
	}
	if !strings.Contains(s, ":") {
		if secs, err := strconv.ParseInt(s, 10, 64); err == nil {
			return secs, false
		}
		return 0, false
	}
	parts := strings.Split(s, ":")
	var total int64
	for _, p := range parts {
		n, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64)
		if err != nil {
			return 0, false
		}
		total = total*60 + n
	}
	return total, false
}

func hasLiveBadge(v any) bool {
	arr, ok := v.([]any)
	if !ok {
		return false
	}
	for _, item := range arr {
		if m, ok := item.(map[string]any); ok {
			if br, ok := m["metadataBadgeRenderer"].(map[string]any); ok {
				if lbl, _ := br["label"].(string); strings.EqualFold(strings.TrimSpace(lbl), "LIVE") {
					return true
				}
			}
		}
	}
	return false
}
