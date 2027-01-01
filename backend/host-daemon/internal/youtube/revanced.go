package youtube

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"html"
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

// ReVanced + full YouTube APIs served under /api/v1/youtube/* on the single
// LifeOS Go daemon:
// - /api/v1/youtube/watch        (InnerTube /next: details, description, chapters, related, comments token)
// - /api/v1/youtube/comments     (InnerTube /next continuation: comments list)
// - /api/v1/youtube/channel      (InnerTube /browse: channel header + videos/shorts/live/playlists)
// - /api/v1/youtube/sponsorblock (SponsorBlock skipSegments with TTL cache)
// - /api/v1/youtube/ryd          (Return YouTube Dislike counts with TTL cache)
// - /api/v1/youtube/suggest      (YouTube search autocomplete suggestions with TTL cache)
// - /api/v1/youtube/captions     (SSRF-allowlisted YouTube timedtext JSON3/XML -> cues)
// - /api/v1/youtube/action       (Authenticated Like/Dislike/Subscribe/Watch Later)

var (
	revancedHTTPClient = &http.Client{Timeout: 5 * time.Second}

	sponsorBlockBaseURL = "https://sponsor.ajay.app"
	rydBaseURL          = "https://returnyoutubedislikeapi.com"
	suggestBaseURL      = "https://suggestqueries-clients6.youtube.com"

	sbCacheMu sync.RWMutex
	sbCache   = make(map[string]cachedSBEntry)

	rydCacheMu sync.RWMutex
	rydCache   = make(map[string]cachedRYDEntry)

	suggestCacheMu sync.RWMutex
	suggestCache   = make(map[string]cachedSuggestEntry)

	deArrowCacheMu sync.RWMutex
	deArrowCache   = make(map[string]cachedDeArrowEntry)

	channelIDRe = regexp.MustCompile(`^UC[A-Za-z0-9_-]{10,40}$`)
	tsLineRe    = regexp.MustCompile(`(?m)^(?:\s*[-•*]\s*)?(\d{1,2}:\d{2}(?::\d{2})?)\s+[-–—:|]?\s*(.{2,100})$`)
)

type ytChapter struct {
	Title     string `json:"title"`
	StartSec  int64  `json:"start_sec"`
	Thumbnail string `json:"thumbnail,omitempty"`
}

type ytWatchDetails struct {
	ID                 string       `json:"id"`
	Title              string       `json:"title"`
	Description        string       `json:"description"`
	Views              string       `json:"views"`
	ShortViews         string       `json:"short_views"`
	Published          string       `json:"published"`
	LikeCount          string       `json:"like_count"`
	LikeStatus         string       `json:"like_status"` // LIKE, DISLIKE, INDIFFERENT
	ChannelID          string       `json:"channel_id"`
	ChannelName        string       `json:"channel_name"`
	ChannelAvatar      string       `json:"channel_avatar"`
	ChannelSubscribers string       `json:"channel_subscribers"`
	IsSubscribed       bool         `json:"is_subscribed"`
	Chapters           []ytChapter  `json:"chapters"`
	Related            []ytFeedItem `json:"related"`
	CommentCount       string       `json:"comment_count"`
	CommentsToken      string       `json:"comments_token,omitempty"`
}

type ytComment struct {
	ID              string `json:"id"`
	Author          string `json:"author"`
	AuthorAvatar    string `json:"author_avatar"`
	AuthorChannelID string `json:"author_channel_id,omitempty"`
	Text            string `json:"text"`
	Published       string `json:"published"`
	Likes           string `json:"likes"`
	ReplyCount      string `json:"reply_count,omitempty"`
	IsPinned        bool   `json:"is_pinned,omitempty"`
	IsHearted       bool   `json:"is_hearted,omitempty"`
	IsOwner         bool   `json:"is_owner,omitempty"`
}

type ytChannelPage struct {
	ChannelID    string       `json:"channel_id"`
	Title        string       `json:"title"`
	Handle       string       `json:"handle,omitempty"`
	Avatar       string       `json:"avatar,omitempty"`
	Banner       string       `json:"banner,omitempty"`
	Subscribers  string       `json:"subscribers,omitempty"`
	VideoCount   string       `json:"video_count,omitempty"`
	Description  string       `json:"description,omitempty"`
	IsSubscribed bool         `json:"is_subscribed"`
	Tab          string       `json:"tab"`
	Items        []ytFeedItem `json:"items"`
	Continuation string       `json:"continuation,omitempty"`
}

type sponsorSegment struct {
	UUID       string  `json:"uuid"`
	Category   string  `json:"category"`
	ActionType string  `json:"action_type"`
	Start      float64 `json:"start"`
	End        float64 `json:"end"`
}

type cachedSBEntry struct {
	segments  []sponsorSegment
	expiresAt time.Time
}

type rydResponse struct {
	ID          string  `json:"id"`
	Likes       int64   `json:"likes"`
	Dislikes    int64   `json:"dislikes"`
	Rating      float64 `json:"rating"`
	ViewCount   int64   `json:"view_count"`
	Unavailable bool    `json:"unavailable,omitempty"`
}

type cachedRYDEntry struct {
	data      rydResponse
	expiresAt time.Time
}

type cachedSuggestEntry struct {
	suggestions []string
	expiresAt   time.Time
}

type captionCue struct {
	StartMs int64  `json:"start_ms"`
	EndMs   int64  `json:"end_ms"`
	Text    string `json:"text"`
}

func isValidChannelID(id string) bool {
	return channelIDRe.MatchString(strings.TrimSpace(id))
}

func isAllowedCaptionURL(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || (u.Scheme != "https" && u.Scheme != "http") {
		return false
	}
	host := strings.ToLower(u.Hostname())
	if host != "www.youtube.com" && host != "youtube.com" && host != "video.google.com" && !strings.HasSuffix(host, ".youtube.com") {
		return false
	}
	return strings.Contains(u.Path, "timedtext")
}

// handleWatch serves GET /api/v1/youtube/watch?id=<videoId>.
func handleWatch(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id")
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
	defer cancel()

	root, err := ytWebPostFn(ctx, "next", map[string]any{"videoId": id}, true)
	if err != nil {
		// Retry unauthenticated if auth failed so watch details still load.
		root, err = ytWebPostFn(ctx, "next", map[string]any{"videoId": id}, false)
		if err != nil {
			writeJSONError(w, http.StatusBadGateway, "Watch details unavailable: "+err.Error())
			return
		}
	}

	details := parseYTWatchDetails(id, root)
	_ = json.NewEncoder(w).Encode(details)
}

func parseYTWatchDetails(id string, root map[string]any) ytWatchDetails {
	out := ytWatchDetails{
		ID:       id,
		Chapters: []ytChapter{},
		Related:  []ytFeedItem{},
	}

	// Primary + secondary columns inside contents.twoColumnWatchNextResults
	contents, _ := root["contents"].(map[string]any)
	twoCol, _ := contents["twoColumnWatchNextResults"].(map[string]any)

	// 1. Primary video info + owner info + comments continuation
	if results, ok := twoCol["results"].(map[string]any); ok {
		if inner, ok := results["results"].(map[string]any); ok {
			if list, ok := inner["contents"].([]any); ok {
				for _, entry := range list {
					em, ok := entry.(map[string]any)
					if !ok {
						continue
					}
					if p, ok := em["videoPrimaryInfoRenderer"].(map[string]any); ok {
						out.Title = extractYTText(p["title"])
						if vc, ok := p["viewCount"].(map[string]any); ok {
							if vcr, ok := vc["videoViewCountRenderer"].(map[string]any); ok {
								out.Views = extractYTText(vcr["viewCount"])
								out.ShortViews = extractYTText(vcr["shortViewCount"])
								if out.ShortViews == "" {
									out.ShortViews = out.Views
								}
							}
						}
						out.Published = extractYTText(p["dateText"])
						if out.Published == "" {
							out.Published = extractYTText(p["relativeDateText"])
						}
						likeCount, likeStatus := extractLikeInfoFromPrimary(p)
						if likeCount != "" {
							out.LikeCount = likeCount
						}
						if likeStatus != "" {
							out.LikeStatus = likeStatus
						}
					}
					if s, ok := em["videoSecondaryInfoRenderer"].(map[string]any); ok {
						if owner, ok := s["owner"].(map[string]any); ok {
							if vor, ok := owner["videoOwnerRenderer"].(map[string]any); ok {
								out.ChannelName = extractYTText(vor["title"])
								out.ChannelID = extractYTChannelIDFromOwner(vor["title"])
								if out.ChannelID == "" {
									if nav, ok := vor["navigationEndpoint"].(map[string]any); ok {
										if be, ok := nav["browseEndpoint"].(map[string]any); ok {
											out.ChannelID, _ = be["browseId"].(string)
										}
									}
								}
								out.ChannelAvatar = extractYTBestThumbnail(vor["thumbnail"])
								out.ChannelSubscribers = extractYTText(vor["subscriberCountText"])
							}
						}
						if sub, ok := s["subscribeButton"].(map[string]any); ok {
							if sbr, ok := sub["subscribeButtonRenderer"].(map[string]any); ok {
								if b, ok := sbr["subscribed"].(bool); ok {
									out.IsSubscribed = b
								}
							}
						}
						desc := extractYTViewModelText(s["attributedDescription"])
						if desc == "" {
							desc = extractYTText(s["description"])
						}
						out.Description = desc
					}
					if isr, ok := em["itemSectionRenderer"].(map[string]any); ok {
						if sectionID, _ := isr["sectionIdentifier"].(string); sectionID == "comment-item-section" || strings.Contains(sectionID, "comment") {
							if tok := extractYTContinuationToken(isr); tok != "" {
								out.CommentsToken = tok
							}
						} else if out.CommentsToken == "" {
							// Some responses place comment teaser in commentsEntryPointHeaderRenderer
							if ct := extractCommentCountFromNode(isr); ct != "" {
								out.CommentCount = ct
							}
						}
					}
				}
			}
		}
	}

	if out.CommentCount == "" {
		out.CommentCount = extractCommentCountFromNode(root)
	}
	if out.CommentsToken == "" {
		// Fallback walk for engagementPanels comment section continuation
		if eps, ok := root["engagementPanels"].([]any); ok {
			for _, ep := range eps {
				if epm, ok := ep.(map[string]any); ok {
					if sl, ok := epm["engagementPanelSectionListRenderer"].(map[string]any); ok {
						panelID, _ := sl["panelIdentifier"].(string)
						if strings.Contains(panelID, "comment") {
							if tok := extractYTContinuationToken(sl); tok != "" {
								out.CommentsToken = tok
								break
							}
						}
					}
				}
			}
		}
	}

	// 2. Chapters (structured macroMarkersListRenderer first, then description timestamps)
	out.Chapters = extractYTChapters(root, out.Description)

	// 3. Related / Up Next videos from secondaryResults
	if sec, ok := twoCol["secondaryResults"].(map[string]any); ok {
		rel := extractYTFeedItems(sec)
		filtered := make([]ytFeedItem, 0, len(rel))
		for _, item := range rel {
			if item.ID != id {
				filtered = append(filtered, item)
			}
		}
		out.Related = filtered
	}

	return out
}

func extractLikeInfoFromPrimary(primary map[string]any) (string, string) {
	var count, status string
	var walk func(v any)
	walk = func(v any) {
		switch node := v.(type) {
		case map[string]any:
			if vm, ok := node["segmentedLikeDislikeButtonViewModel"].(map[string]any); ok {
				if lvm, ok := vm["likeButtonViewModel"].(map[string]any); ok {
					if lbm, ok := lvm["likeButtonViewModel"].(map[string]any); ok {
						if tvm, ok := lbm["toggleButtonViewModel"].(map[string]any); ok {
							if tb, ok := tvm["toggleButtonViewModel"].(map[string]any); ok {
								if defBtn, ok := tb["defaultButtonViewModel"].(map[string]any); ok {
									if bvm, ok := defBtn["buttonViewModel"].(map[string]any); ok {
										if t, ok := bvm["title"].(string); ok && strings.TrimSpace(t) != "" {
											count = strings.TrimSpace(t)
										}
									}
								}
								if toggled, ok := tb["isToggled"].(bool); ok && toggled {
									status = "LIKE"
								}
							}
						}
					}
				}
				return
			}
			if tr, ok := node["toggleButtonRenderer"].(map[string]any); ok {
				if icon, ok := tr["defaultIcon"].(map[string]any); ok {
					if iconType, _ := icon["iconType"].(string); iconType == "LIKE" {
						if t := extractYTText(tr["defaultText"]); t != "" {
							count = t
						}
						if toggled, ok := tr["isToggled"].(bool); ok && toggled {
							status = "LIKE"
						}
					}
				}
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
	walk(primary)
	return count, status
}

func extractCommentCountFromNode(v any) string {
	var found string
	var walk func(node any)
	walk = func(node any) {
		if found != "" {
			return
		}
		switch n := node.(type) {
		case map[string]any:
			if h, ok := n["commentsEntryPointHeaderRenderer"].(map[string]any); ok {
				if ct := extractYTText(h["commentCount"]); ct != "" {
					found = ct
					return
				}
			}
			for _, child := range n {
				walk(child)
			}
		case []any:
			for _, child := range n {
				walk(child)
			}
		}
	}
	walk(v)
	return found
}

func extractYTChapters(root map[string]any, description string) []ytChapter {
	var out []ytChapter
	seen := make(map[int64]bool)

	var walk func(v any)
	walk = func(v any) {
		switch node := v.(type) {
		case map[string]any:
			if mr, ok := node["macroMarkersListItemRenderer"].(map[string]any); ok {
				title := extractYTText(mr["title"])
				timeStr := extractYTText(mr["timeDescription"])
				sec, _ := parseYTDuration(timeStr)
				if title != "" && !seen[sec] {
					seen[sec] = true
					out = append(out, ytChapter{
						Title:     title,
						StartSec:  sec,
						Thumbnail: extractYTBestThumbnail(mr["thumbnail"]),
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

	if len(out) >= 2 {
		sort.Slice(out, func(i, j int) bool { return out[i].StartSec < out[j].StartSec })
		return out
	}

	// Fallback: parse description timestamps like "0:00 Intro", "03:45 Benchmarks".
	out = nil
	seen = make(map[int64]bool)
	matches := tsLineRe.FindAllStringSubmatch(description, 60)
	for _, m := range matches {
		if len(m) < 3 {
			continue
		}
		sec, isLive := parseYTDuration(m[1])
		if isLive || seen[sec] {
			continue
		}
		title := strings.TrimSpace(strings.TrimLeft(m[2], "-–—:| "))
		if title == "" {
			continue
		}
		seen[sec] = true
		out = append(out, ytChapter{Title: title, StartSec: sec})
	}
	if len(out) < 2 {
		return []ytChapter{}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].StartSec < out[j].StartSec })
	return out
}

// handleComments serves GET /api/v1/youtube/comments?id=<videoId>&continuation=<tok>.
func handleComments(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	cont := strings.TrimSpace(r.URL.Query().Get("continuation"))
	if cont == "" && !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id or continuation")
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
	defer cancel()

	if cont == "" {
		watchRoot, err := ytWebPostFn(ctx, "next", map[string]any{"videoId": id}, true)
		if err != nil {
			watchRoot, err = ytWebPostFn(ctx, "next", map[string]any{"videoId": id}, false)
			if err != nil {
				_ = json.NewEncoder(w).Encode(map[string]any{"comments": []ytComment{}})
				return
			}
		}
		cont = parseYTWatchDetails(id, watchRoot).CommentsToken
		if cont == "" {
			_ = json.NewEncoder(w).Encode(map[string]any{"comments": []ytComment{}})
			return
		}
	}

	root, err := ytWebPostFn(ctx, "next", map[string]any{"continuation": cont}, true)
	if err != nil {
		root, err = ytWebPostFn(ctx, "next", map[string]any{"continuation": cont}, false)
		if err != nil {
			writeJSONError(w, http.StatusBadGateway, "Comments unavailable: "+err.Error())
			return
		}
	}

	comments := extractYTComments(root)
	if comments == nil {
		comments = []ytComment{}
	}
	nextCont := extractYTContinuationToken(root)
	resp := map[string]any{"comments": comments}
	if nextCont != "" {
		resp["continuation"] = nextCont
	}
	_ = json.NewEncoder(w).Encode(resp)
}

func extractYTComments(root map[string]any) []ytComment {
	var out []ytComment
	seen := make(map[string]bool)

	// 1. Modern YouTube frameworkUpdates.entityBatchUpdate.mutations[].payload.commentEntityPayload
	if fw, ok := root["frameworkUpdates"].(map[string]any); ok {
		if ebu, ok := fw["entityBatchUpdate"].(map[string]any); ok {
			if muts, ok := ebu["mutations"].([]any); ok {
				for _, m := range muts {
					mm, ok := m.(map[string]any)
					if !ok {
						continue
					}
					payload, ok := mm["payload"].(map[string]any)
					if !ok {
						continue
					}
					cep, ok := payload["commentEntityPayload"].(map[string]any)
					if !ok {
						continue
					}
					props, _ := cep["properties"].(map[string]any)
					author, _ := cep["author"].(map[string]any)
					toolbar, _ := cep["toolbar"].(map[string]any)
					cid, _ := props["commentId"].(string)
					text := extractYTViewModelText(props["content"])
					if cid == "" || text == "" || seen[cid] {
						continue
					}
					seen[cid] = true
					authorName, _ := author["displayName"].(string)
					authorAvatar, _ := author["avatarThumbnailUrl"].(string)
					authorChID, _ := author["channelId"].(string)
					isCreator, _ := author["isCreator"].(bool)
					published, _ := props["publishedTime"].(string)
					likes, _ := toolbar["likeCountNotliked"].(string)
					if likes == "" {
						likes, _ = toolbar["likeCountA11y"].(string)
					}
					replies, _ := toolbar["replyCount"].(string)
					heartActive, _ := toolbar["heartActiveTooltip"].(string)
					out = append(out, ytComment{
						ID:              cid,
						Author:          strings.TrimSpace(authorName),
						AuthorAvatar:    strings.TrimSpace(authorAvatar),
						AuthorChannelID: strings.TrimSpace(authorChID),
						Text:            text,
						Published:       strings.TrimSpace(published),
						Likes:           strings.TrimSpace(likes),
						ReplyCount:      strings.TrimSpace(replies),
						IsHearted:       heartActive != "",
						IsOwner:         isCreator,
					})
				}
			}
		}
	}

	// 2. Legacy commentRenderer fallback
	if len(out) == 0 {
		var walk func(v any)
		walk = func(v any) {
			if len(out) >= 50 {
				return
			}
			switch node := v.(type) {
			case map[string]any:
				if cr, ok := node["commentRenderer"].(map[string]any); ok {
					cid, _ := cr["commentId"].(string)
					text := extractYTText(cr["contentText"])
					if cid != "" && text != "" && !seen[cid] {
						seen[cid] = true
						isOwner, _ := cr["authorIsChannelOwner"].(bool)
						var authorChID string
						if ep, ok := cr["authorEndpoint"].(map[string]any); ok {
							if be, ok := ep["browseEndpoint"].(map[string]any); ok {
								authorChID, _ = be["browseId"].(string)
							}
						}
						out = append(out, ytComment{
							ID:              cid,
							Author:          extractYTText(cr["authorText"]),
							AuthorAvatar:    extractYTBestThumbnail(cr["authorThumbnail"]),
							AuthorChannelID: authorChID,
							Text:            text,
							Published:       extractYTText(cr["publishedTimeText"]),
							Likes:           extractYTText(cr["voteCount"]),
							IsPinned:        cr["pinnedCommentBadge"] != nil,
							IsOwner:         isOwner,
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
	}

	return out
}

// handleChannel serves GET /api/v1/youtube/channel?id=<UC...>&tab=videos|shorts|live|playlists&continuation=...
func handleChannel(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	tab := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("tab")))
	if tab == "" {
		tab = "videos"
	}
	cont := strings.TrimSpace(r.URL.Query().Get("continuation"))
	if cont == "" && !isValidChannelID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid channel id")
		return
	}

	body := map[string]any{}
	if cont != "" {
		body["continuation"] = cont
	} else {
		body["browseId"] = id
		switch tab {
		case "videos":
			body["params"] = "EgZ2aWRlb3PyBgQKAjoA"
		case "shorts":
			body["params"] = "EgZzaG9ydHPyBgUKA5oBAA%3D%3D"
		case "live":
			body["params"] = "EgdzdHJlYW1z8gYECgJ6AA%3D%3D"
		case "playlists":
			body["params"] = "EglwbGF5bGlzdHPyBgQKAkIA"
		}
	}

	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()

	root, err := ytWebPostFn(ctx, "browse", body, true)
	if err != nil {
		root, err = ytWebPostFn(ctx, "browse", body, false)
		if err != nil {
			writeJSONError(w, http.StatusBadGateway, "Channel load failed: "+err.Error())
			return
		}
	}

	page := parseYTChannelPage(id, tab, root)
	_ = json.NewEncoder(w).Encode(page)
}

func parseYTChannelPage(id, tab string, root map[string]any) ytChannelPage {
	page := ytChannelPage{
		ChannelID:    id,
		Tab:          tab,
		Items:        extractYTFeedItems(root),
		Continuation: extractYTContinuationToken(root),
	}
	if page.Items == nil {
		page.Items = []ytFeedItem{}
	}

	// Metadata fallback (always present in YouTube channel responses)
	if md, ok := root["metadata"].(map[string]any); ok {
		if cmr, ok := md["channelMetadataRenderer"].(map[string]any); ok {
			if t, ok := cmr["title"].(string); ok && t != "" {
				page.Title = strings.TrimSpace(t)
			}
			if d, ok := cmr["description"].(string); ok && d != "" {
				page.Description = strings.TrimSpace(d)
			}
			if av := extractYTBestThumbnail(cmr["avatar"]); av != "" {
				page.Avatar = av
			}
		}
	}

	// Header (modern pageHeaderRenderer or legacy c4TabbedHeaderRenderer)
	if hdr, ok := root["header"].(map[string]any); ok {
		if phr, ok := hdr["pageHeaderRenderer"].(map[string]any); ok {
			if t, ok := phr["pageTitle"].(string); ok && strings.TrimSpace(t) != "" {
				page.Title = strings.TrimSpace(t)
			}
			if content, ok := phr["content"].(map[string]any); ok {
				if vm, ok := content["pageHeaderViewModel"].(map[string]any); ok {
					if banner, ok := vm["banner"].(map[string]any); ok {
						if ib, ok := banner["imageBannerViewModel"].(map[string]any); ok {
							if b := extractYTBestSourceThumbnail(ib["image"]); b != "" {
								page.Banner = b
							}
						}
					}
					if img, ok := vm["image"].(map[string]any); ok {
						if av := extractYTAvatarImageFromDecorated(img); av != "" {
							page.Avatar = av
						}
					}
					if md, ok := vm["metadata"].(map[string]any); ok {
						if cm, ok := md["contentMetadataViewModel"].(map[string]any); ok {
							if rows, ok := cm["metadataRows"].([]any); ok {
								for _, r := range rows {
									rm, ok := r.(map[string]any)
									if !ok {
										continue
									}
									parts, _ := rm["metadataParts"].([]any)
									for _, p := range parts {
										pm, ok := p.(map[string]any)
										if !ok {
											continue
										}
										txt := extractYTViewModelText(pm["text"])
										low := strings.ToLower(txt)
										if strings.HasPrefix(txt, "@") && page.Handle == "" {
											page.Handle = txt
										} else if strings.Contains(low, "subscriber") && page.Subscribers == "" {
											page.Subscribers = txt
										} else if strings.Contains(low, "video") && page.VideoCount == "" {
											page.VideoCount = txt
										}
									}
								}
							}
						}
					}
				}
			}
		}
		if c4, ok := hdr["c4TabbedHeaderRenderer"].(map[string]any); ok {
			if t, ok := c4["title"].(string); ok && strings.TrimSpace(t) != "" && page.Title == "" {
				page.Title = strings.TrimSpace(t)
			}
			if av := extractYTBestThumbnail(c4["avatar"]); av != "" && page.Avatar == "" {
				page.Avatar = av
			}
			if bn := extractYTBestThumbnail(c4["banner"]); bn != "" && page.Banner == "" {
				page.Banner = bn
			}
			if sub := extractYTText(c4["subscriberCountText"]); sub != "" && page.Subscribers == "" {
				page.Subscribers = sub
			}
			if h := extractYTText(c4["channelHandleText"]); h != "" && page.Handle == "" {
				page.Handle = h
			}
		}
	}

	// Ensure channel videos carry channel name/avatar when missing on grid items
	for i := range page.Items {
		if page.Items[i].Uploader == "" && page.Title != "" {
			page.Items[i].Uploader = page.Title
		}
		if page.Items[i].ChannelID == "" {
			page.Items[i].ChannelID = page.ChannelID
		}
		if page.Items[i].ChannelAvatar == "" && page.Avatar != "" {
			page.Items[i].ChannelAvatar = page.Avatar
		}
		if tab == "shorts" {
			page.Items[i].IsShort = true
		}
	}
	return page
}

// handleSponsorBlock serves GET /api/v1/youtube/sponsorblock?id=<videoId>.
func handleSponsorBlock(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id")
		return
	}

	sbCacheMu.RLock()
	cached, ok := sbCache[id]
	sbCacheMu.RUnlock()
	if ok && time.Now().Before(cached.expiresAt) {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"video_id": id,
			"segments": cached.segments,
		})
		return
	}

	categories := `["sponsor","selfpromo","interaction","intro","outro","preview","music_offtopic","filler"]`
	reqURL := fmt.Sprintf("%s/api/skipSegments?videoID=%s&categories=%s",
		strings.TrimRight(sponsorBlockBaseURL, "/"),
		url.QueryEscape(id),
		url.QueryEscape(categories),
	)

	ctx, cancel := context.WithTimeout(r.Context(), 4*time.Second)
	defer cancel()

	segments := []sponsorSegment{}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err == nil {
		req.Header.Set("User-Agent", "LifeOS-YouTube-ReVanced/2.3")
		resp, doErr := revancedHTTPClient.Do(req)
		if doErr == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				var raw []struct {
					UUID       string    `json:"UUID"`
					Category   string    `json:"category"`
					ActionType string    `json:"actionType"`
					Segment    []float64 `json:"segment"`
				}
				if err := json.NewDecoder(io.LimitReader(resp.Body, 512*1024)).Decode(&raw); err == nil {
					for _, s := range raw {
						if len(s.Segment) < 2 || s.Segment[1] <= s.Segment[0] {
							continue
						}
						action := s.ActionType
						if action == "" {
							action = "skip"
						}
						segments = append(segments, sponsorSegment{
							UUID:       s.UUID,
							Category:   s.Category,
							ActionType: action,
							Start:      s.Segment[0],
							End:        s.Segment[1],
						})
					}
					sort.Slice(segments, func(i, j int) bool { return segments[i].Start < segments[j].Start })
				}
				cacheSponsorSegments(id, segments, 20*time.Minute)
			} else if resp.StatusCode == http.StatusNotFound {
				cacheSponsorSegments(id, segments, 15*time.Minute)
			}
		}
	}

	_ = json.NewEncoder(w).Encode(map[string]any{
		"video_id": id,
		"segments": segments,
	})
}

func cacheSponsorSegments(id string, segments []sponsorSegment, ttl time.Duration) {
	sbCacheMu.Lock()
	defer sbCacheMu.Unlock()
	if len(sbCache) > 500 {
		now := time.Now()
		for k, v := range sbCache {
			if now.After(v.expiresAt) {
				delete(sbCache, k)
			}
		}
	}
	sbCache[id] = cachedSBEntry{segments: segments, expiresAt: time.Now().Add(ttl)}
}

// handleRYD serves GET /api/v1/youtube/ryd?id=<videoId> (Return YouTube Dislike).
func handleRYD(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id")
		return
	}

	rydCacheMu.RLock()
	cached, ok := rydCache[id]
	rydCacheMu.RUnlock()
	if ok && time.Now().Before(cached.expiresAt) {
		_ = json.NewEncoder(w).Encode(cached.data)
		return
	}

	reqURL := fmt.Sprintf("%s/votes?videoId=%s", strings.TrimRight(rydBaseURL, "/"), url.QueryEscape(id))
	ctx, cancel := context.WithTimeout(r.Context(), 4*time.Second)
	defer cancel()

	out := rydResponse{ID: id, Unavailable: true}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err == nil {
		req.Header.Set("User-Agent", "LifeOS-YouTube-ReVanced/2.3")
		resp, doErr := revancedHTTPClient.Do(req)
		if doErr == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				var raw struct {
					Likes     int64   `json:"likes"`
					Dislikes  int64   `json:"dislikes"`
					Rating    float64 `json:"rating"`
					ViewCount int64   `json:"viewCount"`
				}
				if err := json.NewDecoder(io.LimitReader(resp.Body, 64*1024)).Decode(&raw); err == nil {
					out = rydResponse{
						ID:        id,
						Likes:     raw.Likes,
						Dislikes:  raw.Dislikes,
						Rating:    raw.Rating,
						ViewCount: raw.ViewCount,
					}
					cacheRYD(id, out, 30*time.Minute)
				}
			}
		}
	}

	_ = json.NewEncoder(w).Encode(out)
}

func cacheRYD(id string, data rydResponse, ttl time.Duration) {
	rydCacheMu.Lock()
	defer rydCacheMu.Unlock()
	if len(rydCache) > 500 {
		now := time.Now()
		for k, v := range rydCache {
			if now.After(v.expiresAt) {
				delete(rydCache, k)
			}
		}
	}
	rydCache[id] = cachedRYDEntry{data: data, expiresAt: time.Now().Add(ttl)}
}

// handleSuggest serves GET /api/v1/youtube/suggest?q=<query>.
func handleSuggest(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	if q == "" {
		_ = json.NewEncoder(w).Encode(map[string]any{"suggestions": []string{}})
		return
	}
	key := strings.ToLower(q)

	suggestCacheMu.RLock()
	cached, ok := suggestCache[key]
	suggestCacheMu.RUnlock()
	if ok && time.Now().Before(cached.expiresAt) {
		_ = json.NewEncoder(w).Encode(map[string]any{"suggestions": cached.suggestions})
		return
	}

	reqURL := fmt.Sprintf("%s/complete/search?client=firefox&ds=yt&q=%s",
		strings.TrimRight(suggestBaseURL, "/"),
		url.QueryEscape(q),
	)
	ctx, cancel := context.WithTimeout(r.Context(), 2500*time.Millisecond)
	defer cancel()

	suggestions := []string{}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err == nil {
		req.Header.Set("User-Agent", bridgeUA)
		resp, doErr := revancedHTTPClient.Do(req)
		if doErr == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				raw, _ := io.ReadAll(io.LimitReader(resp.Body, 128*1024))
				suggestions = parseSuggestResponse(raw)
				suggestCacheMu.Lock()
				if len(suggestCache) > 300 {
					now := time.Now()
					for k, v := range suggestCache {
						if now.After(v.expiresAt) {
							delete(suggestCache, k)
						}
					}
				}
				suggestCache[key] = cachedSuggestEntry{
					suggestions: suggestions,
					expiresAt:   time.Now().Add(10 * time.Minute),
				}
				suggestCacheMu.Unlock()
			}
		}
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"suggestions": suggestions})
}

func parseSuggestResponse(raw []byte) []string {
	var arr []any
	if err := json.Unmarshal(raw, &arr); err != nil || len(arr) < 2 {
		return []string{}
	}
	items, ok := arr[1].([]any)
	if !ok {
		return []string{}
	}
	out := make([]string, 0, len(items))
	for _, it := range items {
		switch v := it.(type) {
		case string:
			if s := strings.TrimSpace(v); s != "" {
				out = append(out, s)
			}
		case []any:
			if len(v) > 0 {
				if s, ok := v[0].(string); ok && strings.TrimSpace(s) != "" {
					out = append(out, strings.TrimSpace(s))
				}
			}
		}
		if len(out) >= 10 {
			break
		}
	}
	return out
}

// handleCaptions serves GET /api/v1/youtube/captions?url=<encodedTimedtextUrl>.
func handleCaptions(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	rawURL := strings.TrimSpace(r.URL.Query().Get("url"))
	if !isAllowedCaptionURL(rawURL) {
		writeJSONError(w, http.StatusBadRequest, "Invalid or untrusted caption URL")
		return
	}

	u, err := url.Parse(rawURL)
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, "Invalid caption URL")
		return
	}
	q := u.Query()
	q.Set("fmt", "json3")
	u.RawQuery = q.Encode()

	ctx, cancel := context.WithTimeout(r.Context(), 6*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, "Caption request error")
		return
	}
	req.Header.Set("User-Agent", bridgeUA)
	resp, err := revancedHTTPClient.Do(req)
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, "Caption fetch failed")
		return
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, "Caption read failed")
		return
	}
	cues := parseCaptionJSON3(body)
	if len(cues) == 0 {
		cues = parseCaptionXML(body)
	}
	if cues == nil {
		cues = []captionCue{}
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"cues": cues})
}

func parseCaptionJSON3(raw []byte) []captionCue {
	var doc struct {
		Events []struct {
			TStartMs    int64 `json:"tStartMs"`
			DDurationMs int64 `json:"dDurationMs"`
			Segs        []struct {
				Utf8 string `json:"utf8"`
			} `json:"segs"`
		} `json:"events"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil || len(doc.Events) == 0 {
		return nil
	}
	out := make([]captionCue, 0, len(doc.Events))
	for _, ev := range doc.Events {
		if len(ev.Segs) == 0 {
			continue
		}
		var sb strings.Builder
		for _, seg := range ev.Segs {
			sb.WriteString(seg.Utf8)
		}
		text := strings.TrimSpace(strings.ReplaceAll(sb.String(), "\n", " "))
		if text == "" {
			continue
		}
		dur := ev.DDurationMs
		if dur <= 0 {
			dur = 2500
		}
		out = append(out, captionCue{
			StartMs: ev.TStartMs,
			EndMs:   ev.TStartMs + dur,
			Text:    text,
		})
	}
	return out
}

func parseCaptionXML(raw []byte) []captionCue {
	var doc struct {
		Texts []struct {
			Start string `xml:"start,attr"`
			Dur   string `xml:"dur,attr"`
			Body  string `xml:",chardata"`
		} `xml:"text"`
	}
	if err := xml.Unmarshal(raw, &doc); err != nil || len(doc.Texts) == 0 {
		return nil
	}
	out := make([]captionCue, 0, len(doc.Texts))
	for _, t := range doc.Texts {
		startSec, err := strconv.ParseFloat(strings.TrimSpace(t.Start), 64)
		if err != nil {
			continue
		}
		durSec, _ := strconv.ParseFloat(strings.TrimSpace(t.Dur), 64)
		if durSec <= 0 {
			durSec = 2.5
		}
		clean := strings.TrimSpace(html.UnescapeString(strings.ReplaceAll(t.Body, "\n", " ")))
		if clean == "" {
			continue
		}
		startMs := int64(startSec * 1000)
		out = append(out, captionCue{
			StartMs: startMs,
			EndMs:   startMs + int64(durSec*1000),
			Text:    clean,
		})
	}
	return out
}

// handleAction serves POST /api/v1/youtube/action for authenticated Like, Dislike,
// Subscribe, and Watch Later engagement (graceful local fallback when signed out).
func handleAction(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method != http.MethodPost {
		writeJSONError(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	var payload struct {
		Action string `json:"action"`
		ID     string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
		writeJSONError(w, http.StatusBadRequest, "Invalid request body")
		return
	}
	action := strings.ToLower(strings.TrimSpace(payload.Action))
	id := strings.TrimSpace(payload.ID)

	prov := getGoogleAuthProvider()
	connected, authValid := false, false
	if prov != nil && prov.GetSession != nil {
		_, _, _, _, authValid, connected = prov.GetSession()
	}
	if !connected || !authValid {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok":            true,
			"synced":        false,
			"auth_required": true,
		})
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()

	var endpoint string
	var body map[string]any
	switch action {
	case "like":
		if !isValidYouTubeID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid video id")
			return
		}
		endpoint = "like/like"
		body = map[string]any{"target": map[string]any{"videoId": id}}
	case "dislike":
		if !isValidYouTubeID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid video id")
			return
		}
		endpoint = "like/dislike"
		body = map[string]any{"target": map[string]any{"videoId": id}}
	case "unlike":
		if !isValidYouTubeID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid video id")
			return
		}
		endpoint = "like/removelike"
		body = map[string]any{"target": map[string]any{"videoId": id}}
	case "subscribe":
		if !isValidChannelID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid channel id")
			return
		}
		endpoint = "subscription/subscribe"
		body = map[string]any{"channelIds": []string{id}}
	case "unsubscribe":
		if !isValidChannelID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid channel id")
			return
		}
		endpoint = "subscription/unsubscribe"
		body = map[string]any{"channelIds": []string{id}}
	case "watch_later_add":
		if !isValidYouTubeID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid video id")
			return
		}
		endpoint = "browse/edit_playlist"
		body = map[string]any{
			"playlistId": "WL",
			"actions":    []any{map[string]any{"addedVideoId": id, "action": "ACTION_ADD_VIDEO"}},
		}
	case "watch_later_remove":
		if !isValidYouTubeID(id) {
			writeJSONError(w, http.StatusBadRequest, "Invalid video id")
			return
		}
		endpoint = "browse/edit_playlist"
		body = map[string]any{
			"playlistId": "WL",
			"actions":    []any{map[string]any{"removedVideoId": id, "action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID"}},
		}
	default:
		writeJSONError(w, http.StatusBadRequest, "Unsupported action")
		return
	}

	if _, err := ytWebPostFn(ctx, endpoint, body, true); err != nil {
		writeJSONError(w, http.StatusBadGateway, "YouTube action failed: "+err.Error())
		return
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "synced": true})
}

type deArrowResponse struct {
	ID          string `json:"id"`
	Title       string `json:"title,omitempty"`
	Thumbnail   string `json:"thumbnail,omitempty"`
	Unavailable bool   `json:"unavailable,omitempty"`
}

type cachedDeArrowEntry struct {
	data      deArrowResponse
	expiresAt time.Time
}

// handleDeArrow serves GET /api/v1/youtube/dearrow?id=<videoId> using the
// crowd-sourced DeArrow branding API on sponsor.ajay.app (graceful empty miss).
func handleDeArrow(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	id := strings.TrimSpace(r.URL.Query().Get("id"))
	if !isValidYouTubeID(id) {
		writeJSONError(w, http.StatusBadRequest, "Invalid video id")
		return
	}

	deArrowCacheMu.RLock()
	cached, ok := deArrowCache[id]
	deArrowCacheMu.RUnlock()
	if ok && time.Now().Before(cached.expiresAt) {
		_ = json.NewEncoder(w).Encode(cached.data)
		return
	}

	out := deArrowResponse{ID: id, Unavailable: true}
	reqURL := fmt.Sprintf("%s/api/branding?videoID=%s",
		strings.TrimRight(sponsorBlockBaseURL, "/"),
		url.QueryEscape(id),
	)
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
	if err == nil {
		req.Header.Set("User-Agent", "LifeOS-YouTube-ReVanced/2.3.1")
		resp, doErr := revancedHTTPClient.Do(req)
		if doErr == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				var raw struct {
					Titles []struct {
						Title    string  `json:"title"`
						Original bool    `json:"original"`
						Votes    int     `json:"votes"`
						Locked   bool    `json:"locked"`
						UUID     string  `json:"UUID"`
					} `json:"titles"`
					Thumbnails []struct {
						Timestamp float64 `json:"timestamp"`
						Original  bool    `json:"original"`
						Votes     int     `json:"votes"`
						Locked    bool    `json:"locked"`
					} `json:"thumbnails"`
				}
				if err := json.NewDecoder(io.LimitReader(resp.Body, 128*1024)).Decode(&raw); err == nil {
					var bestTitle string
					for _, t := range raw.Titles {
						if !t.Original && strings.TrimSpace(t.Title) != "" && (t.Locked || t.Votes >= 0) {
							bestTitle = strings.ReplaceAll(strings.TrimSpace(t.Title), ">", "")
							break
						}
					}
					var thumbURL string
					for _, th := range raw.Thumbnails {
						if !th.Original && (th.Locked || th.Votes >= 0) {
							// Official DeArrow clean thumbnail frame endpoint (no clickbait overlays)
							thumbURL = fmt.Sprintf("https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=%s&time=%.2f",
								url.QueryEscape(id), th.Timestamp)
							break
						}
					}
					if bestTitle != "" || thumbURL != "" {
						out = deArrowResponse{
							ID:        id,
							Title:     bestTitle,
							Thumbnail: thumbURL,
						}
					}
					cacheDeArrow(id, out, 30*time.Minute)
				}
			} else if resp.StatusCode == http.StatusNotFound {
				cacheDeArrow(id, out, 15*time.Minute)
			}
		}
	}
	_ = json.NewEncoder(w).Encode(out)
}

func cacheDeArrow(id string, data deArrowResponse, ttl time.Duration) {
	deArrowCacheMu.Lock()
	defer deArrowCacheMu.Unlock()
	if len(deArrowCache) > 500 {
		now := time.Now()
		for k, v := range deArrowCache {
			if now.After(v.expiresAt) {
				delete(deArrowCache, k)
			}
		}
	}
	deArrowCache[id] = cachedDeArrowEntry{data: data, expiresAt: time.Now().Add(ttl)}
}

