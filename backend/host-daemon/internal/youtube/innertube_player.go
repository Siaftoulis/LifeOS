package youtube

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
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
}

// resolveViaInnerTubeVideo queries InnerTube directly in pure Go (no JVM bridge
// or yt-dlp subprocess required) for HLS master manifests or progressive muxed MP4.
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

	body, err := json.Marshal(map[string]any{
		"videoId":        id,
		"contentCheckOk": true,
		"racyCheckOk":    true,
		"context":        map[string]any{"client": clientMap},
	})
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

	meta := &streamMeta{ID: id}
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
	}

	// Prefer HLS master manifest (.m3u8) first when available.
	if rawHls, ok := sd["hlsManifestUrl"].(string); ok {
		hls := strings.TrimSpace(rawHls)
		if hls != "" && isAllowedVideoRedirectURL(hls) {
			meta.Hls = hls
			return meta, nil
		}
	}
	if hlsOnly || meta.Live {
		return nil, fmt.Errorf("no hls manifest")
	}

	// Fall back to best progressive muxed MP4 without signatureCipher.
	formats, ok := sd["formats"].([]any)
	if !ok {
		return nil, fmt.Errorf("no progressive formats")
	}
	var bestURL string
	bestScore := -1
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
	if bestURL == "" {
		return nil, fmt.Errorf("no playable muxed mp4")
	}
	meta.Mp4 = bestURL
	return meta, nil
}
