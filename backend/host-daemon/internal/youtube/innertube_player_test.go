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

func TestParsePlayabilityReasonMembersOnly(t *testing.T) {
	payload := map[string]any{
		"playabilityStatus": map[string]any{
			"status": "UNPLAYABLE",
			"reason": "This video is available to this channel's members on level: Legend (or any higher level).",
		},
	}
	_, err := parseInnerTubeVideoPayload("X21-LqHPk64", payload, false)
	if err == nil {
		t.Fatalf("expected playability error")
	}
	var pe *innerTubePlayabilityError
	if !errors.As(err, &pe) {
		t.Fatalf("expected *innerTubePlayabilityError, got %T (%v)", err, err)
	}
	if !pe.isTerminal() {
		t.Fatalf("expected members-only error to be terminal: %+v", pe)
	}
	if pe.Error() != "This video is available to this channel's members on level: Legend (or any higher level)." {
		t.Fatalf("unexpected error text: %q", pe.Error())
	}

	// Ensure resolveVideoStream surfaces clean playability error and skips liveHlsFallback.
	origBridge := bridgeStreamsFn
	origIT := innerTubeVideoFn
	origYt := ytDlpVodStreamFn
	origHls := liveHlsFallbackFn
	defer func() {
		bridgeStreamsFn = origBridge
		innerTubeVideoFn = origIT
		ytDlpVodStreamFn = origYt
		liveHlsFallbackFn = origHls
		evictCachedVideoStream("X21-LqHPk64")
	}()
	evictCachedVideoStream("X21-LqHPk64")
	bridgeStreamsFn = func(id string) (*streamMeta, error) {
		return nil, errors.New("bridge /streams?id=X21-LqHPk64: 500 Internal Server Error")
	}
	innerTubeVideoFn = func(ctx context.Context, id string) (*streamMeta, error) {
		return nil, pe
	}
	ytDlpVodStreamFn = func(ctx context.Context, id string) (*streamMeta, error) {
		return nil, errors.New("join this channel to get access")
	}
	liveCalled := false
	liveHlsFallbackFn = func(ctx context.Context, id string) (string, error) {
		liveCalled = true
		return "", errors.New("should not run")
	}
	_, rErr := resolveVideoStream(context.Background(), "X21-LqHPk64", true)
	if rErr == nil || rErr.Error() != pe.Error() {
		t.Fatalf("expected clean playability error %q, got %v", pe.Error(), rErr)
	}
	if liveCalled {
		t.Fatalf("expected liveHlsFallback to be skipped for terminal members-only error")
	}
}

func TestInnerTubeClientsDropDeadEmbedAndIncludeIOS(t *testing.T) {
	hasIOS := false
	for _, c := range ytInnerTubeVideoClients {
		if c.name == "TVHTML5_SIMPLY_EMBEDDED_PLAYER" {
			t.Fatalf("dead TVHTML5_SIMPLY_EMBEDDED_PLAYER client should be removed")
		}
		if c.name == "IOS" {
			hasIOS = true
		}
	}
	if !hasIOS {
		t.Fatalf("expected IOS client to be present")
	}
}

