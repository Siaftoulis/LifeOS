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

func TestReleaseFromGitHubSplitAbiAndDeltaAssets(t *testing.T) {
	gh := GitHubReleaseResponse{
		TagName:     "v2.2.3",
		Name:        "LifeOS v2.2.3 (Build #99)",
		PublishedAt: "2026-12-24T22:00:00Z",
		Assets: []ReleaseAsset{
			{Name: "app-armeabi-v7a-release.apk", BrowserDownloadURL: "https://example/v7a.apk"},
			{Name: "app-x86_64-release.apk", BrowserDownloadURL: "https://example/x64.apk"},
			{Name: "app-arm64-v8a-release.apk", BrowserDownloadURL: "https://example/arm64.apk"},
			{Name: "delta-manifest.json", BrowserDownloadURL: "https://example/delta-manifest.json"},
			{Name: "lifeos-patch-v2.2.2-to-v2.2.3-arm64-v8a.ldp", BrowserDownloadURL: "https://example/p.ldp"},
			{Name: "../evil.ldp", BrowserDownloadURL: "https://example/evil.ldp"},
			{Name: "lifeos-windows-release.zip", BrowserDownloadURL: "https://example/win.zip"},
		},
	}
	rel := releaseFromGitHub(gh)
	if rel.ApkURL != "https://example/arm64.apk" {
		t.Fatalf("expected default ApkURL to prefer arm64-v8a, got %q", rel.ApkURL)
	}
	if len(rel.AbiApkURLs) != 3 {
		t.Fatalf("expected 3 ABI APKs, got %+v", rel.AbiApkURLs)
	}
	if rel.DeltaManifestURL != "https://example/delta-manifest.json" {
		t.Fatalf("unexpected delta manifest URL: %q", rel.DeltaManifestURL)
	}
	if len(rel.DeltaPatchURLs) != 1 || rel.DeltaPatchURLs["lifeos-patch-v2.2.2-to-v2.2.3-arm64-v8a.ldp"] == "" {
		t.Fatalf("unexpected delta patch URLs: %+v", rel.DeltaPatchURLs)
	}
}

func TestNormalizeAbiAndSafeDeltaFilename(t *testing.T) {
	if NormalizeAbi("arm64-v8a") != "arm64-v8a" || NormalizeAbi("aarch64") != "arm64-v8a" {
		t.Errorf("arm64 normalization failed")
	}
	if NormalizeAbi("armeabi-v7a") != "armeabi-v7a" || NormalizeAbi("x86_64") != "x86_64" {
		t.Errorf("v7a/x86_64 normalization failed")
	}
	if NormalizeAbi("mips") != "" {
		t.Errorf("expected empty string for unsupported ABI")
	}
	if _, err := safeDeltaFilename("lifeos-patch-v2.2.2-to-v2.2.3-arm64-v8a.ldp"); err != nil {
		t.Errorf("expected valid delta filename, got %v", err)
	}
	for _, bad := range []string{"", "../patch.ldp", "lifeos-patch-v1-to-v2-mips.ldp", "a/b.ldp", "patch.apk"} {
		if _, err := safeDeltaFilename(bad); err == nil {
			t.Errorf("expected error for invalid delta filename %q", bad)
		}
	}
}

