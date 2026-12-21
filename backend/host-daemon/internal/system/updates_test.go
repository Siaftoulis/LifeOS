package system

import (
	"path/filepath"
	"testing"

	"lifeos/host-daemon/internal/version"
)

func TestSafeAssetTagRejectsTraversal(t *testing.T) {
	bad := []string{"", ".", "..", "../v1.6.8", "v1.6.8/../../etc/passwd", `v1.6.8\evil`, "v1.6.8;rm"}
	for _, s := range bad {
		if _, err := safeAssetTag(s); err == nil {
			t.Errorf("safeAssetTag(%q) expected error, got nil", s)
		}
	}
	good := []string{"v1.6.8", "v2.0.0", "v1.0.1000", "2.100.10000"}
	for _, s := range good {
		if _, err := safeAssetTag(s); err != nil {
			t.Errorf("safeAssetTag(%q) unexpected error: %v", s, err)
		}
	}
}

func TestExtractBuildNumber(t *testing.T) {
	if got := extractBuildNumber("v1.6.8+88", "", ""); got != 88 {
		t.Errorf("expected 88, got %d", got)
	}
	if got := extractBuildNumber("v1.6.8", "LifeOS v1.6.8 (Build #88)", ""); got != 88 {
		t.Errorf("expected 88, got %d", got)
	}
	if got := extractBuildNumber("v1.6.8", "LifeOS v1.6.8", "Notes\nbuild_number: 89"); got != 89 {
		t.Errorf("expected 89, got %d", got)
	}
	if got := extractBuildNumber("v37", "v37", ""); got != 37 {
		t.Errorf("expected 37, got %d", got)
	}
	// SemVer without explicit build number must NOT concatenate digits into 168.
	if got := extractBuildNumber("v1.6.8", "LifeOS v1.6.8", "no build here"); got != 0 {
		t.Errorf("expected 0 for SemVer without build number, got %d", got)
	}
}

func TestEnrichFromLedgerAttachesChecksums(t *testing.T) {
	ledgerPath := filepath.Join("..", "..", "..", "..", "releases", "history.json")
	ledger, err := version.LoadLedger(ledgerPath)
	if err != nil {
		t.Fatalf("LoadLedger(%s) failed: %v", ledgerPath, err)
	}
	rel := &ReleaseInfo{TagName: "v1.6.8"}
	enrichFromLedgerWith(rel, ledger)
	if rel.Version != "1.6.8" {
		t.Errorf("expected version 1.6.8, got %s", rel.Version)
	}
	if len(rel.SHA256Apk) != 64 || len(rel.SHA256Zip) != 64 {
		t.Errorf("expected 64-char SHA-256 digests for v1.6.8, got apk=%q zip=%q", rel.SHA256Apk, rel.SHA256Zip)
	}
}
