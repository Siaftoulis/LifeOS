package youtube

import (
	"context"
	"errors"
	"testing"
)

func TestParseInnerTubeVideoPayload(t *testing.T) {
	hlsPayload := map[string]any{
		"playabilityStatus": map[string]any{"status": "OK"},
		"videoDetails": map[string]any{
			"title":  "Live Test",
			"author": "Channel",
			"isLive": true,
		},
		"streamingData": map[string]any{
			"hlsManifestUrl": "https://manifest.googlevideo.com/api/manifest/hls_variant/index.m3u8",
		},
	}
	meta, err := parseInnerTubeVideoPayload("dQw4w9WgXcQ", hlsPayload, true)
	if err != nil {
		t.Fatalf("expected HLS meta, got error: %v", err)
	}
	if !meta.Live || meta.Hls == "" {
		t.Fatalf("unexpected HLS meta: %+v", meta)
	}

	mp4Payload := map[string]any{
		"playabilityStatus": map[string]any{"status": "OK"},
		"videoDetails":      map[string]any{"title": "VOD Test", "author": "Channel"},
		"streamingData": map[string]any{
			"formats": []any{
				map[string]any{
					"height":          float64(720),
					"mimeType":        `video/mp4; codecs="avc1.64001F, mp4a.40.2"`,
					"signatureCipher": "s=skip",
					"url":             "https://rr1---sn.googlevideo.com/cipher",
				},
				map[string]any{
					"height":   float64(360),
					"mimeType": `video/mp4; codecs="avc1.42001E, mp4a.40.2"`,
					"url":      "https://evil.example.com/bad.mp4",
				},
				map[string]any{
					"height":   float64(360),
					"mimeType": `video/mp4; codecs="avc1.42001E, mp4a.40.2"`,
					"url":      "https://rr2---sn.googlevideo.com/videoplayback?id=ok",
				},
			},
		},
	}
	meta2, err := parseInnerTubeVideoPayload("dQw4w9WgXcQ", mp4Payload, false)
	if err != nil {
		t.Fatalf("expected MP4 meta, got error: %v", err)
	}
	if meta2.Mp4 != "https://rr2---sn.googlevideo.com/videoplayback?id=ok" {
		t.Fatalf("unexpected MP4 url: %s", meta2.Mp4)
	}
}

func TestResolveVideoStreamTriesInnerTubeBeforeYtDlp(t *testing.T) {
	origBridge := bridgeStreamsFn
	origIT := innerTubeVideoFn
	origYt := ytDlpVodStreamFn
	origHls := liveHlsFallbackFn
	defer func() {
		bridgeStreamsFn = origBridge
		innerTubeVideoFn = origIT
		ytDlpVodStreamFn = origYt
		liveHlsFallbackFn = origHls
		evictCachedVideoStream("vidIT000001")
	}()

	evictCachedVideoStream("vidIT000001")
	bridgeStreamsFn = func(id string) (*streamMeta, error) {
		return nil, errors.New("bridge absent")
	}
	ytCalled := false
	innerTubeVideoFn = func(ctx context.Context, id string) (*streamMeta, error) {
		return &streamMeta{ID: id, Title: "IT", Hls: "https://manifest.googlevideo.com/test.m3u8"}, nil
	}
	ytDlpVodStreamFn = func(ctx context.Context, id string) (*streamMeta, error) {
		ytCalled = true
		return nil, errors.New("should not run")
	}
	liveHlsFallbackFn = func(ctx context.Context, id string) (string, error) {
		return "", errors.New("should not run")
	}

	got, err := resolveVideoStream(context.Background(), "vidIT000001", true)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if ytCalled {
		t.Fatalf("expected InnerTube to resolve before yt-dlp")
	}
	if got.Hls == "" {
		t.Fatalf("expected HLS url, got %+v", got)
	}
}
