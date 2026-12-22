package music

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func writeTestStreamFile(t *testing.T, dir, name string, head []byte, size int) string {
	t.Helper()
	path := filepath.Join(dir, name)
	data := make([]byte, size)
	copy(data, head)
	if err := os.WriteFile(path, data, 0644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
	return path
}

// mp4WithLeadingBox builds the head of an MP4 whose first box is "free" and
// whose "ftyp" box starts at byte 16. The ftyp marker is outside the first 16
// bytes, so a 16-byte sniff would wrongly reject the file.
func mp4WithLeadingBox() []byte {
	head := make([]byte, 32)
	copy(head[4:8], "free")
	copy(head[16:20], []byte{0x00, 0x00, 0x00, 0x18})
	copy(head[20:24], "ftyp")
	copy(head[24:28], "isom")
	return head
}

// A cached stream file must only be served while it is a whole, fresh audio
// file. Anything else has to fall back to a fresh resolve.
func TestCachedStreamFileUsable(t *testing.T) {
	dir := t.TempDir()
	webmHead := []byte{0x1a, 0x45, 0xdf, 0xa3, 0x01, 0x02, 0x03, 0x04}

	cases := []struct {
		name    string
		head    []byte
		size    int
		ageDays int
		want    bool
	}{
		{name: "whole webm file", head: webmHead, size: 60000, want: true},
		{name: "too small", head: webmHead, size: 40000, want: false},
		{name: "html error page", head: []byte("<!DOCTYPE html><html>"), size: 60000, want: false},
		{name: "json error page", head: []byte(`{"error":"expired"}`), size: 60000, want: false},
		{name: "old file", head: webmHead, size: 60000, ageDays: 30, want: false},
		{name: "mp4 with free box before ftyp", head: mp4WithLeadingBox(), size: 60000, want: true},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			path := writeTestStreamFile(t, dir, tc.name+".mp4", tc.head, tc.size)
			if tc.ageDays > 0 {
				old := time.Now().Add(-time.Duration(tc.ageDays) * 24 * time.Hour)
				if err := os.Chtimes(path, old, old); err != nil {
					t.Fatalf("chtimes: %v", err)
				}
			}
			if _, ok := cachedStreamFileUsable(path); ok != tc.want {
				t.Fatalf("cachedStreamFileUsable = %v, want %v", ok, tc.want)
			}
		})
	}

	if _, ok := cachedStreamFileUsable(filepath.Join(dir, "missing.mp4")); ok {
		t.Fatal("missing file must not be usable")
	}
}
