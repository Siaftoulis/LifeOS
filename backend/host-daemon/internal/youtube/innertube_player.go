package youtube

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
)

const innerTubePlayerEndpoint = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"

type ytInnerTubeClientSpec struct {
	name      string
	clientID  string
	version   string
	userAgent string
	extra     map[string]any
	headers   map[string]string
	hlsOnly   bool
}

var ytInnerTubeVideoClients = []ytInnerTubeClientSpec{
	{
		name:      "VISIONOS",
		clientID:  "101",
		version:   "1.02",
		userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
		extra: map[string]any{
			"deviceMake":  "Apple",
			"deviceModel": "RealityDevice17,1",
			"osName":      "visionOS",
			"osVersion":   "26.5.23O471",
		},
	},
	{
		name:      "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
		clientID:  "85",
		version:   "2.0",
		userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
		extra: map[string]any{
			"clientScreen": "EMBED",
		},
		headers: map[string]string{
			"Origin":  "https://www.youtube.com",
			"Referer": "https://www.youtube.com/",
		},
	},
	{
		name:      "WEB_SAFARI",
		clientID:  "1",
		version:   "2.20260907.06.00",
		userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
		headers: map[string]string{
			"Origin":  "https://www.youtube.com",
			"Referer": "https://www.youtube.com/",
		},
		hlsOnly: true,
	},
	{
		name:      "MWEB",
		clientID:  "2",
		version:   "2.20260909.01.00",
		userAgent: "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1",
		extra: map[string]any{
			"deviceMake":  "Apple",
			"deviceModel": "iPad",
			"osName":      "iPad",
			"osVersion":   "16_7_10",
			"platform":    "TABLET",
		},
		headers: map[string]string{
			"Origin":  "https://m.youtube.com",
			"Referer": "https://m.youtube.com/",
		},
	},
}

// resolveViaInnerTubeVideo queries InnerTube directly in pure Go (no JVM bridge
// or yt-dlp subprocess required) for HLS master manifests, multi-quality MP4,
// audio-only streams, and captions.
func resolveViaInnerTubeVideo(ctx context.Context, id string) (*streamMeta, error) {
	var errs []string
	client := &http.Client{Timeout: 6 * time.Second}

	for _, spec := range ytInnerTubeVideoClients {
		meta, err := fetchInnerTubeVideoWithSpec(ctx, client, id, spec)
		if err == nil && meta != nil && (meta.Mp4 != "" || meta.Hls != "") {
			return meta, nil
		}
		if err != nil {
			errs = append(errs, spec.name+": "+err.Error())
		}
	}
	if len(errs) > 0 {
		return nil, fmt.Errorf("%s", strings.Join(errs, "; "))
	}
	return nil, fmt.Errorf("no direct InnerTube video stream")
}

func fetchInnerTubeVideoWithSpec(
	ctx context.Context,
	client *http.Client,
	id string,
	spec ytInnerTubeClientSpec,
) (*streamMeta, error) {
	apiClientName := spec.name
	if apiClientName == "WEB_SAFARI" {
		apiClientName = "WEB"
	}
	clientMap := map[string]any{
		"clientName":    apiClientName,
		"clientVersion": spec.version,
		"hl":            "en",
		"gl":            "US",
	}
	for k, v := range spec.extra {
		clientMap[k] = v
	}

	reqPayload := map[string]any{
		"videoId":        id,
		"contentCheckOk": true,
		"racyCheckOk":    true,
		"context":        map[string]any{"client": clientMap},
	}
	if spec.name == "TVHTML5_SIMPLY_EMBEDDED_PLAYER" {
		reqPayload["context"] = map[string]any{
			"client":     clientMap,
			"thirdParty": map[string]any{"embedUrl": "https://www.youtube.com/"},
		}
	}

	body, err := json.Marshal(reqPayload)
	if err != nil {
		return nil, err
	}

	reqCtx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, innerTubePlayerEndpoint, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", spec.userAgent)
	req.Header.Set("X-YouTube-Client-Name", spec.clientID)
	req.Header.Set("X-YouTube-Client-Version", spec.version)
	for k, v := range spec.headers {
		req.Header.Set(k, v)
	}

	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("http %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
	if err != nil {
		return nil, err
	}
	var payload map[string]any
	if err := json.Unmarshal(raw, &payload); err != nil {
		return nil, err
	}
	return parseInnerTubeVideoPayload(id, payload, spec.hlsOnly)
}

func extractCaptionTracksFromPlayer(payload map[string]any) []captionTrack {
	captions, ok := payload["captions"].(map[string]any)
	if !ok {
		return nil
	}
	list, ok := captions["playerCaptionsTracklistRenderer"].(map[string]any)
	if !ok {
		return nil
	}
	rawTracks, ok := list["captionTracks"].([]any)
	if !ok || len(rawTracks) == 0 {
		return nil
	}
	var out []captionTrack
	seen := make(map[string]bool)
	for _, entry := range rawTracks {
		tm, ok := entry.(map[string]any)
		if !ok {
			continue
		}
		baseURL, _ := tm["baseUrl"].(string)
		baseURL = strings.TrimSpace(baseURL)
		if baseURL == "" || !isAllowedCaptionURL(baseURL) {
			continue
		}
		lang, _ := tm["languageCode"].(string)
		name := extractYTText(tm["name"])
		if name == "" {
			name = strings.ToUpper(lang)
		}
		kind, _ := tm["kind"].(string)
		isAuto := strings.EqualFold(kind, "asr")
		key := lang + "|" + fmt.Sprint(isAuto)
		if seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, captionTrack{
			LangCode: lang,
			Name:     name,
			BaseURL:  baseURL,
			Auto:     isAuto,
		})
	}
	return out
}

func parseInnerTubeVideoPayload(id string, payload map[string]any, hlsOnly bool) (*streamMeta, error) {
	if ps, ok := payload["playabilityStatus"].(map[string]any); ok {
		status := strings.ToUpper(strings.TrimSpace(fmt.Sprint(ps["status"])))
		if status != "" && status != "OK" {
			return nil, fmt.Errorf("playability=%s", status)
		}
	}
	sd, ok := payload["streamingData"].(map[string]any)
	if !ok {
		return nil, fmt.Errorf("missing streamingData")
	}

	meta := &streamMeta{
		ID:       id,
		Captions: extractCaptionTracksFromPlayer(payload),
	}
	if vd, ok := payload["videoDetails"].(map[string]any); ok {
		if t, ok := vd["title"].(string); ok {
			meta.Title = strings.TrimSpace(t)
		}
		if a, ok := vd["author"].(string); ok {
			meta.Uploader = strings.TrimSpace(a)
		}
		if isLive, ok := vd["isLive"].(bool); ok {
			meta.Live = isLive
		}
		if durStr, ok := vd["lengthSeconds"].(string); ok {
			if sec, err := strconv.ParseInt(strings.TrimSpace(durStr), 10, 64); err == nil && sec > 0 {
				meta.Duration = sec
			}
		}
		if thumb := extractYTBestThumbnail(vd["thumbnail"]); thumb != "" {
			meta.Thumbnail = thumb
		}
	}

	var qualities []streamQuality

	// Check HLS master manifest (.m3u8) first.
	if rawHls, ok := sd["hlsManifestUrl"].(string); ok {
		hls := strings.TrimSpace(rawHls)
		if hls != "" && isAllowedVideoRedirectURL(hls) {
			meta.Hls = hls
			qualities = append(qualities, streamQuality{
				Label:  "Auto (HLS)",
				Height: 0,
				URL:    hls,
				IsHls:  true,
			})
		}
	}

	// Collect all playable progressive muxed MP4 qualities without signatureCipher.
	var bestURL string
	bestScore := -1
	if formats, ok := sd["formats"].([]any); ok {
		seenHeight := make(map[int]bool)
		var mp4Qualities []streamQuality
		for _, f := range formats {
			item, ok := f.(map[string]any)
			if !ok {
				continue
			}
			if item["signatureCipher"] != nil {
				continue
			}
			rawURL, _ := item["url"].(string)
			rawURL = strings.TrimSpace(rawURL)
			if rawURL == "" || !isAllowedVideoRedirectURL(rawURL) {
				continue
			}
			mime, _ := item["mimeType"].(string)
			mimeLow := strings.ToLower(mime)
			if !strings.HasPrefix(mimeLow, "video/mp4") {
				continue
			}
			height := 0
			if hv, ok := item["height"].(float64); ok {
				height = int(hv)
			}
			itag := 0
			if iv, ok := item["itag"].(float64); ok {
				itag = int(iv)
			}
			label := "MP4"
			if height > 0 {
				label = fmt.Sprintf("%dp", height)
			}
			if !seenHeight[height] {
				seenHeight[height] = true
				mp4Qualities = append(mp4Qualities, streamQuality{
					Label:    label,
					Height:   height,
					Itag:     itag,
					MimeType: mime,
					URL:      rawURL,
				})
			}
			score := 50
			if height >= 720 && height <= 1080 {
				score = 300
			} else if height >= 480 {
				score = 200
			} else if height >= 360 {
				score = 100
			}
			if strings.Contains(mimeLow, "avc1") {
				score += 50
			}
			if score > bestScore {
				bestScore = score
				bestURL = rawURL
			}
		}
		sort.Slice(mp4Qualities, func(i, j int) bool {
			return mp4Qualities[i].Height > mp4Qualities[j].Height
		})
		qualities = append(qualities, mp4Qualities...)
	}

	// Extract best direct audio-only track from adaptiveFormats for Background Audio mode.
	if adaptive, ok := sd["adaptiveFormats"].([]any); ok {
		var bestAudioURL string
		var bestAudioMime string
		bestAudioItag := 0
		bestBitrate := -1
		for _, f := range adaptive {
			item, ok := f.(map[string]any)
			if !ok || item["signatureCipher"] != nil {
				continue
			}
			rawURL, _ := item["url"].(string)
			rawURL = strings.TrimSpace(rawURL)
			if rawURL == "" || !isAllowedVideoRedirectURL(rawURL) {
				continue
			}
			mime, _ := item["mimeType"].(string)
			mimeLow := strings.ToLower(mime)
			if !strings.HasPrefix(mimeLow, "audio/mp4") && !strings.HasPrefix(mimeLow, "audio/webm") {
				continue
			}
			br := 0
			if bv, ok := item["bitrate"].(float64); ok {
				br = int(bv)
			}
			// Prefer audio/mp4 (AAC) for universal ExoPlayer/Web/Windows compatibility.
			score := br
			if strings.HasPrefix(mimeLow, "audio/mp4") {
				score += 500000
			}
			if score > bestBitrate {
				bestBitrate = score
				bestAudioURL = rawURL
				bestAudioMime = mime
				if iv, ok := item["itag"].(float64); ok {
					bestAudioItag = int(iv)
				}
			}
		}
		if bestAudioURL != "" {
			meta.AudioURL = bestAudioURL
			qualities = append(qualities, streamQuality{
				Label:     "Audio only",
				Height:    0,
				Itag:      bestAudioItag,
				MimeType:  bestAudioMime,
				URL:       bestAudioURL,
				AudioOnly: true,
			})
		}
	}

	meta.Qualities = qualities
	if meta.Hls != "" {
		if bestURL != "" && !hlsOnly && !meta.Live {
			meta.Mp4 = bestURL
		}
		return meta, nil
	}
	if hlsOnly || meta.Live {
		return nil, fmt.Errorf("no hls manifest")
	}
	if bestURL == "" {
		return nil, fmt.Errorf("no playable muxed mp4")
	}
	meta.Mp4 = bestURL
	return meta, nil
}
