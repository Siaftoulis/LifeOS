package system

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"lifeos/host-daemon/internal/version"
)

const (
	githubRepo     = "Siaftoulis/LifeOS"
	cacheDuration  = 15 * time.Minute
	updatesDataDir = "./data/updates"
)

type ReleaseAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
}

type GitHubReleaseResponse struct {
	TagName     string         `json:"tag_name"`
	Name        string         `json:"name"`
	Body        string         `json:"body"`
	PublishedAt string         `json:"published_at"`
	TargetSHA   string         `json:"target_commitish,omitempty"`
	Draft       bool           `json:"draft"`
	Prerelease  bool           `json:"prerelease"`
	Assets      []ReleaseAsset `json:"assets"`
}

type ReleaseInfo struct {
	TagName              string    `json:"tag_name"`
	Version              string    `json:"version"`
	Title                string    `json:"title"`
	Body                 string    `json:"body"`
	PublishedAt          time.Time `json:"published_at"`
	BuildNumber          int       `json:"build_number"`
	Channel              string    `json:"channel"`
	CommitSHA            string    `json:"commit_sha,omitempty"`
	APIVersion           int       `json:"api_version,omitempty"`
	ClientDriftSchema    int       `json:"client_drift_schema,omitempty"`
	BackendAuthSchema    int       `json:"backend_auth_schema,omitempty"`
	MinCompatibleFrom    string    `json:"min_compatible_from,omitempty"`
	ReversibleMigrations bool      `json:"reversible_migrations"`
	Breaking             bool      `json:"breaking"`
	ApkURL               string            `json:"apk_url,omitempty"`
	AbiApkURLs           map[string]string `json:"abi_apk_urls,omitempty"`
	DeltaManifestURL     string            `json:"delta_manifest_url,omitempty"`
	DeltaPatchURLs       map[string]string `json:"delta_patch_urls,omitempty"`
	ZipURL               string            `json:"zip_url,omitempty"`
	SHA256Apk            string            `json:"sha256_apk,omitempty"`
	SHA256Zip            string            `json:"sha256_zip,omitempty"`
	CachedApk            bool              `json:"cached_apk"`
	CachedZip            bool              `json:"cached_zip"`
}

var (
	cachedRelease     *ReleaseInfo
	cachedReleaseTime time.Time
	releaseMutex      sync.RWMutex
	downloadMutex     sync.Mutex
)

// extractBuildNumber parses build number from tag, body, or title.
func extractBuildNumber(tag, title, body string) int {
	if strings.Contains(tag, "+") {
		parts := strings.Split(tag, "+")
		if n, err := strconv.Atoi(parts[len(parts)-1]); err == nil {
			return n
		}
	}

	buildRegex := regexp.MustCompile(`(?i)(?:Build\s*#|build_number[\s:]+)(\d+)`)
	if match := buildRegex.FindStringSubmatch(body); len(match) > 1 {
		if n, err := strconv.Atoi(match[1]); err == nil {
			return n
		}
	}

	titleRegex := regexp.MustCompile(`(?i)Build\s*#(\d+)`)
	if match := titleRegex.FindStringSubmatch(title); len(match) > 1 {
		if n, err := strconv.Atoi(match[1]); err == nil {
			return n
		}
	}

	if regexp.MustCompile(`^v?\d+$`).MatchString(strings.TrimSpace(tag)) {
		digitsOnly := regexp.MustCompile(`\D`).ReplaceAllString(tag, "")
		if n, err := strconv.Atoi(digitsOnly); err == nil && n > 0 {
			return n
		}
	}

	return 0
}

func safeAssetTag(tag string) (string, error) {
	clean := filepath.Base(strings.TrimSpace(tag))
	if clean == "" || clean == "." || clean == ".." || clean != strings.TrimSpace(tag) {
		return "", fmt.Errorf("invalid release tag %q", tag)
	}
	if !regexp.MustCompile(`^[A-Za-z0-9._+-]+$`).MatchString(clean) {
		return "", fmt.Errorf("release tag %q contains disallowed characters", tag)
	}
	return clean, nil
}

func enrichFromLedger(rel *ReleaseInfo) {
	ledger, err := version.LoadDefaultLedger()
	if err != nil {
		enrichFromLedgerWith(rel, version.Ledger{})
		return
	}
	enrichFromLedgerWith(rel, ledger)
}

func enrichFromLedgerWith(rel *ReleaseInfo, ledger version.Ledger) {
	if rel == nil {
		return
	}
	if v, err := version.ParseSemVer(rel.TagName); err == nil {
		rel.Version = v.CoreString()
	} else {
		rel.Version = strings.TrimPrefix(rel.TagName, "v")
	}
	if rel.Channel == "" {
		rel.Channel = "stable"
	}

	if rec, ok := ledger.Find(rel.TagName); ok {
		if rec.CommitSHA != "" {
			rel.CommitSHA = rec.CommitSHA
		}
		if rec.BuildNumber > 0 && rel.BuildNumber == 0 {
			rel.BuildNumber = rec.BuildNumber
		}
		if rec.Channel != "" {
			rel.Channel = rec.Channel
		}
		rel.APIVersion = rec.APIVersion
		rel.ClientDriftSchema = rec.ClientDriftSchema
		rel.BackendAuthSchema = rec.BackendAuthSchema
		rel.MinCompatibleFrom = rec.MinCompatibleFrom
		rel.ReversibleMigrations = rec.ReversibleMigrations
		rel.Breaking = rec.Breaking
		if apk, ok := rec.Artifacts["apk"]; ok && apk.SHA256 != "" {
			rel.SHA256Apk = apk.SHA256
		}
		if zip, ok := rec.Artifacts["zip"]; ok && zip.SHA256 != "" {
			rel.SHA256Zip = zip.SHA256
		}
	}
}

var validDeltaFilenameRe = regexp.MustCompile(`^lifeos-patch-[A-Za-z0-9._+-]+-to-[A-Za-z0-9._+-]+-(arm64-v8a|armeabi-v7a|x86_64)\.ldp$`)

// NormalizeAbi maps raw ABI strings to supported Flutter Android split-per-abi names.
func NormalizeAbi(abi string) string {
	switch strings.ToLower(strings.TrimSpace(abi)) {
	case "arm64-v8a", "arm64", "aarch64":
		return "arm64-v8a"
	case "armeabi-v7a", "armeabi", "arm32", "armv7":
		return "armeabi-v7a"
	case "x86_64", "amd64", "x64":
		return "x86_64"
	default:
		return ""
	}
}

func safeDeltaFilename(name string) (string, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" || filepath.Base(trimmed) != trimmed || !validDeltaFilenameRe.MatchString(trimmed) {
		return "", fmt.Errorf("invalid delta patch filename %q", name)
	}
	return trimmed, nil
}

func releaseFromGitHub(ghResp GitHubReleaseResponse) *ReleaseInfo {
	var apkURL, zipURL, deltaManifestURL string
	abiApkURLs := make(map[string]string)
	deltaPatchURLs := make(map[string]string)

	for _, asset := range ghResp.Assets {
		name := strings.ToLower(asset.Name)
		switch {
		case strings.HasSuffix(name, ".apk"):
			switch {
			case strings.Contains(name, "arm64-v8a"):
				abiApkURLs["arm64-v8a"] = asset.BrowserDownloadURL
			case strings.Contains(name, "armeabi-v7a") || strings.Contains(name, "arm32"):
				abiApkURLs["armeabi-v7a"] = asset.BrowserDownloadURL
			case strings.Contains(name, "x86_64"):
				abiApkURLs["x86_64"] = asset.BrowserDownloadURL
			}
			if name == "app-release.apk" || strings.Contains(name, "universal") {
				apkURL = asset.BrowserDownloadURL
			} else if apkURL == "" {
				apkURL = asset.BrowserDownloadURL
			}
		case strings.HasSuffix(name, ".zip"):
			zipURL = asset.BrowserDownloadURL
		case name == "delta-manifest.json":
			deltaManifestURL = asset.BrowserDownloadURL
		case strings.HasSuffix(name, ".ldp"):
			if safeName, err := safeDeltaFilename(asset.Name); err == nil {
				deltaPatchURLs[safeName] = asset.BrowserDownloadURL
			}
		}
	}

	// Prefer arm64-v8a for legacy callers when no universal APK is published.
	if apkURL == "" || (!strings.Contains(strings.ToLower(apkURL), "universal") && !strings.HasSuffix(strings.ToLower(apkURL), "/app-release.apk")) {
		if arm64, ok := abiApkURLs["arm64-v8a"]; ok {
			apkURL = arm64
		}
	}

	pubTime, _ := time.Parse(time.RFC3339, ghResp.PublishedAt)
	if pubTime.IsZero() {
		pubTime = time.Now().UTC()
	}

	title := ghResp.Name
	if title == "" {
		title = ghResp.TagName
	}

	channel := "stable"
	if ghResp.Prerelease {
		lowTag := strings.ToLower(ghResp.TagName)
		switch {
		case strings.Contains(lowTag, "beta"):
			channel = "beta"
		case strings.Contains(lowTag, "rc"):
			channel = "rc"
		default:
			channel = "alpha"
		}
	} else if sv, err := version.ParseSemVer(ghResp.TagName); err == nil && len(sv.Prerelease) == 1 && len(sv.Prerelease[0]) == 1 && sv.Prerelease[0][0] >= 'a' && sv.Prerelease[0][0] <= 'z' {
		channel = "patch"
	}

	rel := &ReleaseInfo{
		TagName:          ghResp.TagName,
		Version:          strings.TrimPrefix(ghResp.TagName, "v"),
		Title:            title,
		Body:             ghResp.Body,
		PublishedAt:      pubTime,
		BuildNumber:      extractBuildNumber(ghResp.TagName, title, ghResp.Body),
		Channel:          channel,
		CommitSHA:        ghResp.TargetSHA,
		ApkURL:           apkURL,
		DeltaManifestURL: deltaManifestURL,
		ZipURL:           zipURL,
	}
	if len(abiApkURLs) > 0 {
		rel.AbiApkURLs = abiApkURLs
	}
	if len(deltaPatchURLs) > 0 {
		rel.DeltaPatchURLs = deltaPatchURLs
	}
	enrichFromLedger(rel)
	updateCacheFlags(rel)
	return rel
}

func sortReleasesDesc(releases []ReleaseInfo) {
	sort.SliceStable(releases, func(i, j int) bool {
		cmp, err := version.CompareStrings(releases[i].TagName, releases[j].TagName)
		if err == nil && cmp != 0 {
			return cmp > 0
		}
		if releases[i].BuildNumber != releases[j].BuildNumber {
			return releases[i].BuildNumber > releases[j].BuildNumber
		}
		return releases[i].PublishedAt.After(releases[j].PublishedAt)
	})
}

func pickLatestFromGitHubList(ghList []GitHubReleaseResponse) *ReleaseInfo {
	candidates := make([]ReleaseInfo, 0, len(ghList))
	for _, gh := range ghList {
		if gh.Draft || strings.TrimSpace(gh.TagName) == "" {
			continue
		}
		candidates = append(candidates, *releaseFromGitHub(gh))
	}
	if len(candidates) == 0 {
		return nil
	}
	sortReleasesDesc(candidates)
	best := candidates[0]
	return &best
}

// GetLatestRelease returns cached or freshly fetched GitHub release metadata,
// including prerelease/alpha and single-letter batch updates (a < b < c).
func GetLatestRelease(forceRefresh bool) (*ReleaseInfo, error) {
	releaseMutex.RLock()
	if !forceRefresh && cachedRelease != nil && time.Since(cachedReleaseTime) < cacheDuration {
		rel := *cachedRelease
		releaseMutex.RUnlock()
		updateCacheFlags(&rel)
		return &rel, nil
	}
	releaseMutex.RUnlock()

	releaseMutex.Lock()
	defer releaseMutex.Unlock()

	if !forceRefresh && cachedRelease != nil && time.Since(cachedReleaseTime) < cacheDuration {
		rel := *cachedRelease
		updateCacheFlags(&rel)
		return &rel, nil
	}

	url := fmt.Sprintf("https://api.github.com/repos/%s/releases?per_page=20", githubRepo)
	client := &http.Client{Timeout: 15 * time.Second}
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		if cachedRelease != nil {
			return cachedRelease, nil
		}
		return nil, err
	}
	req.Header.Set("Accept", "application/vnd.github.v3+json")
	req.Header.Set("User-Agent", "LifeOS-HostDaemon")

	resp, err := client.Do(req)
	if err != nil {
		if cachedRelease != nil {
			log.Printf("[Updates] GitHub fetch failed, serving stale cache: %v", err)
			return cachedRelease, nil
		}
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		if cachedRelease != nil {
			log.Printf("[Updates] GitHub returned %d, serving stale cache", resp.StatusCode)
			return cachedRelease, nil
		}
		return nil, fmt.Errorf("GitHub API returned status %d", resp.StatusCode)
	}

	var ghList []GitHubReleaseResponse
	if err := json.NewDecoder(resp.Body).Decode(&ghList); err != nil {
		return nil, err
	}
	rel := pickLatestFromGitHubList(ghList)
	if rel == nil {
		if cachedRelease != nil {
			return cachedRelease, nil
		}
		return nil, fmt.Errorf("no published releases found on GitHub")
	}

	cachedRelease = rel
	cachedReleaseTime = time.Now()
	return rel, nil
}

// GetReleaseByTag fetches a specific immutable release tag (for upgrade or downgrade).
func GetReleaseByTag(tag string) (*ReleaseInfo, error) {
	safeTag, err := safeAssetTag(tag)
	if err != nil {
		return nil, err
	}
	if !strings.HasPrefix(safeTag, "v") {
		safeTag = "v" + safeTag
	}

	url := fmt.Sprintf("https://api.github.com/repos/%s/releases/tags/%s", githubRepo, safeTag)
	client := &http.Client{Timeout: 15 * time.Second}
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/vnd.github.v3+json")
	req.Header.Set("User-Agent", "LifeOS-HostDaemon")

	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("release %s not found on GitHub (status %d)", safeTag, resp.StatusCode)
	}

	var ghResp GitHubReleaseResponse
	if err := json.NewDecoder(resp.Body).Decode(&ghResp); err != nil {
		return nil, err
	}
	return releaseFromGitHub(ghResp), nil
}

// ListReleases returns available immutable releases (including alpha/prerelease
// and lettered batch updates sorted newest-first) merged with the local ledger.
func ListReleases() ([]ReleaseInfo, error) {
	url := fmt.Sprintf("https://api.github.com/repos/%s/releases?per_page=50", githubRepo)
	client := &http.Client{Timeout: 15 * time.Second}
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err == nil {
		req.Header.Set("Accept", "application/vnd.github.v3+json")
		req.Header.Set("User-Agent", "LifeOS-HostDaemon")
		if resp, doErr := client.Do(req); doErr == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				var ghList []GitHubReleaseResponse
				if decErr := json.NewDecoder(resp.Body).Decode(&ghList); decErr == nil && len(ghList) > 0 {
					out := make([]ReleaseInfo, 0, len(ghList))
					for _, gh := range ghList {
						if gh.Draft || strings.TrimSpace(gh.TagName) == "" {
							continue
						}
						out = append(out, *releaseFromGitHub(gh))
					}
					if len(out) > 0 {
						sortReleasesDesc(out)
						return out, nil
					}
				}
			}
		}
	}

	// Offline fallback: serve verified local immutable ledger.
	ledger, err := version.LoadDefaultLedger()
	if err != nil {
		return nil, err
	}
	out := make([]ReleaseInfo, 0, len(ledger.Releases))
	for i := len(ledger.Releases) - 1; i >= 0; i-- {
		rec := ledger.Releases[i]
		pub, _ := time.Parse("2006-01-02", rec.ReleaseDate)
		rel := ReleaseInfo{
			TagName:              rec.Tag,
			Version:              rec.Version,
			Title:                "LifeOS " + rec.Tag,
			Body:                 rec.Summary,
			PublishedAt:          pub,
			BuildNumber:          rec.BuildNumber,
			Channel:              rec.Channel,
			CommitSHA:            rec.CommitSHA,
			APIVersion:           rec.APIVersion,
			ClientDriftSchema:    rec.ClientDriftSchema,
			BackendAuthSchema:    rec.BackendAuthSchema,
			MinCompatibleFrom:    rec.MinCompatibleFrom,
			ReversibleMigrations: rec.ReversibleMigrations,
			Breaking:             rec.Breaking,
		}
		if apk, ok := rec.Artifacts["apk"]; ok {
			rel.SHA256Apk = apk.SHA256
		}
		if zip, ok := rec.Artifacts["zip"]; ok {
			rel.SHA256Zip = zip.SHA256
		}
		updateCacheFlags(&rel)
		out = append(out, rel)
	}
	return out, nil
}

func updateCacheFlags(rel *ReleaseInfo) {
	if rel == nil {
		return
	}
	safeTag, err := safeAssetTag(rel.TagName)
	if err != nil {
		rel.CachedApk = false
		rel.CachedZip = false
		return
	}
	apkFile := filepath.Join(updatesDataDir, fmt.Sprintf("lifeos-%s.apk", safeTag))
	if info, err := os.Stat(apkFile); err == nil && info.Size() > 1000000 {
		rel.CachedApk = true
	} else {
		rel.CachedApk = false
	}

	zipFile := filepath.Join(updatesDataDir, fmt.Sprintf("lifeos-%s.zip", safeTag))
	if info, err := os.Stat(zipFile); err == nil && info.Size() > 1000000 {
		rel.CachedZip = true
	} else {
		rel.CachedZip = false
	}
}

// DownloadAndCacheAsset ensures the specified asset (apk or zip) for a release is cached locally.
// When the release ledger records a SHA-256 checksum, integrity is strictly verified before returning.
func DownloadAndCacheAsset(rel *ReleaseInfo, assetType string) (string, error) {
	downloadMutex.Lock()
	defer downloadMutex.Unlock()

	if rel == nil {
		return "", fmt.Errorf("release info is nil")
	}
	safeTag, err := safeAssetTag(rel.TagName)
	if err != nil {
		return "", err
	}

	if err := os.MkdirAll(updatesDataDir, 0755); err != nil {
		return "", err
	}

	ext := "apk"
	downloadURL := rel.ApkURL
	expectedSHA := rel.SHA256Apk
	if assetType == "zip" || assetType == "windows" {
		ext = "zip"
		downloadURL = rel.ZipURL
		expectedSHA = rel.SHA256Zip
	}

	targetPath := filepath.Join(updatesDataDir, fmt.Sprintf("lifeos-%s.%s", safeTag, ext))
	if info, err := os.Stat(targetPath); err == nil && info.Size() > 1000000 {
		if expectedSHA != "" {
			if err := version.VerifyFileSHA256(targetPath, expectedSHA); err == nil {
				return targetPath, nil
			}
			_ = os.Remove(targetPath)
		} else {
			return targetPath, nil
		}
	}

	if downloadURL == "" {
		return "", fmt.Errorf("no download URL found for asset type %s on release %s", assetType, safeTag)
	}

	partPath := targetPath + ".part"
	_ = os.Remove(partPath)

	log.Printf("[Updates] Downloading %s asset from GitHub: %s", assetType, downloadURL)
	client := &http.Client{Timeout: 10 * time.Minute}
	req, err := http.NewRequest(http.MethodGet, downloadURL, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", "LifeOS-HostDaemon")

	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("GitHub download returned status %d", resp.StatusCode)
	}

	out, err := os.Create(partPath)
	if err != nil {
		return "", err
	}

	_, err = io.Copy(out, resp.Body)
	_ = out.Close()
	if err != nil {
		_ = os.Remove(partPath)
		return "", err
	}

	if info, err := os.Stat(partPath); err != nil || info.Size() < 1000000 {
		_ = os.Remove(partPath)
		return "", fmt.Errorf("downloaded file is invalid or too small")
	}

	if expectedSHA != "" {
		if err := version.VerifyFileSHA256(partPath, expectedSHA); err != nil {
			_ = os.Remove(partPath)
			return "", fmt.Errorf("artifact integrity check failed: %w", err)
		}
	}

	_ = os.Remove(targetPath)
	if err := os.Rename(partPath, targetPath); err != nil {
		return "", err
	}

	log.Printf("[Updates] Successfully cached %s at %s", assetType, targetPath)
	return targetPath, nil
}

// DownloadAndCacheAbiApk downloads and caches the split APK for the requested ABI,
// falling back to the release's default ApkURL if no ABI-specific APK exists.
func DownloadAndCacheAbiApk(rel *ReleaseInfo, abi string) (string, error) {
	if rel == nil {
		return "", fmt.Errorf("release info is nil")
	}
	normABI := NormalizeAbi(abi)
	if normABI == "" {
		return DownloadAndCacheAsset(rel, "apk")
	}
	abiURL, ok := rel.AbiApkURLs[normABI]
	if !ok || abiURL == "" {
		return DownloadAndCacheAsset(rel, "apk")
	}
	safeTag, err := safeAssetTag(rel.TagName)
	if err != nil {
		return "", err
	}
	targetPath := filepath.Join(updatesDataDir, fmt.Sprintf("lifeos-%s-%s.apk", safeTag, normABI))
	return downloadFileToCache(abiURL, targetPath, 1000000, "")
}

// DownloadAndCacheDeltaManifest downloads and caches delta-manifest.json for rel.
func DownloadAndCacheDeltaManifest(rel *ReleaseInfo) (string, error) {
	if rel == nil {
		return "", fmt.Errorf("release info is nil")
	}
	if rel.DeltaManifestURL == "" {
		return "", fmt.Errorf("delta manifest not found for release %s", rel.TagName)
	}
	safeTag, err := safeAssetTag(rel.TagName)
	if err != nil {
		return "", err
	}
	targetPath := filepath.Join(updatesDataDir, fmt.Sprintf("delta-manifest-%s.json", safeTag))
	return downloadFileToCache(rel.DeltaManifestURL, targetPath, 16, "")
}

// DownloadAndCacheDeltaFile downloads and caches a validated .ldp delta patch for rel.
func DownloadAndCacheDeltaFile(rel *ReleaseInfo, filename string) (string, error) {
	if rel == nil {
		return "", fmt.Errorf("release info is nil")
	}
	safeName, err := safeDeltaFilename(filename)
	if err != nil {
		return "", err
	}
	patchURL, ok := rel.DeltaPatchURLs[safeName]
	if !ok || patchURL == "" {
		return "", fmt.Errorf("delta patch %q not found on release %s", safeName, rel.TagName)
	}
	targetPath := filepath.Join(updatesDataDir, safeName)
	return downloadFileToCache(patchURL, targetPath, 88, "")
}

func downloadFileToCache(downloadURL, targetPath string, minSize int64, expectedSHA string) (string, error) {
	downloadMutex.Lock()
	defer downloadMutex.Unlock()

	if err := os.MkdirAll(updatesDataDir, 0755); err != nil {
		return "", err
	}
	if info, err := os.Stat(targetPath); err == nil && info.Size() >= minSize {
		if expectedSHA == "" || version.VerifyFileSHA256(targetPath, expectedSHA) == nil {
			return targetPath, nil
		}
		_ = os.Remove(targetPath)
	}

	partPath := targetPath + ".part"
	_ = os.Remove(partPath)

	log.Printf("[Updates] Downloading update asset: %s", downloadURL)
	client := &http.Client{Timeout: 10 * time.Minute}
	req, err := http.NewRequest(http.MethodGet, downloadURL, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("User-Agent", "LifeOS-HostDaemon")

	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("GitHub download returned status %d", resp.StatusCode)
	}

	out, err := os.Create(partPath)
	if err != nil {
		return "", err
	}
	_, err = io.Copy(out, resp.Body)
	_ = out.Close()
	if err != nil {
		_ = os.Remove(partPath)
		return "", err
	}

	if info, err := os.Stat(partPath); err != nil || info.Size() < minSize {
		_ = os.Remove(partPath)
		return "", fmt.Errorf("downloaded file is invalid or too small")
	}
	if expectedSHA != "" {
		if err := version.VerifyFileSHA256(partPath, expectedSHA); err != nil {
			_ = os.Remove(partPath)
			return "", fmt.Errorf("artifact integrity check failed: %w", err)
		}
	}

	_ = os.Remove(targetPath)
	if err := os.Rename(partPath, targetPath); err != nil {
		return "", err
	}
	return targetPath, nil
}

