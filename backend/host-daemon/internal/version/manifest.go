package version

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"sync"
)

// Build-time variables overridden via -ldflags:
//
//	-X lifeos/host-daemon/internal/version.BuildVersion=2.0.0
//	-X lifeos/host-daemon/internal/version.BuildNumberStr=89
//	-X lifeos/host-daemon/internal/version.BuildCommitSHA=<sha>
//	-X lifeos/host-daemon/internal/version.BuildDate=<rfc3339>
//	-X lifeos/host-daemon/internal/version.BuildChannel=stable
var (
	BuildVersion   = ""
	BuildNumberStr = ""
	BuildCommitSHA = ""
	BuildDate      = ""
	BuildChannel   = ""
)

// ComponentVersions distinguishes product version from independent schema/component versions.
type ComponentVersions struct {
	ClientDriftSchema    int    `json:"client_drift_schema"`
	BackendAuthSchema    int    `json:"backend_auth_schema"`
	BackendSystemSchema  int    `json:"backend_system_schema"`
	NewpipeBridgeVersion string `json:"newpipe_bridge_version"`
}

// PublishedRef points to the latest immutable published release recorded in version.json.
type PublishedRef struct {
	Version     string `json:"version"`
	Tag         string `json:"tag"`
	BuildNumber int    `json:"build_number"`
	CommitSHA   string `json:"commit_sha"`
	ReleaseDate string `json:"release_date"`
}

// Manifest mirrors the single authoritative root version.json file.
type Manifest struct {
	Product              string            `json:"product"`
	Version              string            `json:"version"`
	BuildNumber          int               `json:"build_number"`
	Channel              string            `json:"channel"`
	APIVersion           int               `json:"api_version"`
	MinCompatibleVersion string            `json:"min_compatible_version"`
	Components           ComponentVersions `json:"components"`
	LastPublishedRelease *PublishedRef     `json:"last_published_release,omitempty"`
	CommitSHA            string            `json:"commit_sha,omitempty"`
	BuildDate            string            `json:"build_date,omitempty"`
}

var (
	currentOnce     sync.Once
	currentManifest Manifest
)

// Current returns the authoritative runtime version information for this daemon process.
// Priority order: build-time -ldflags -> runtime version.json discovery -> safe unknown sentinel.
// There is intentionally NO stale hardcoded product version fallback.
func Current() Manifest {
	currentOnce.Do(func() {
		currentManifest = resolveManifest()
	})
	return currentManifest
}

// ResetCache clears the cached manifest (used in tests).
func ResetCache() {
	currentOnce = sync.Once{}
	currentManifest = Manifest{}
}

func resolveManifest() Manifest {
	m := Manifest{
		Product: "LifeOS",
		Channel: "stable",
	}

	// Attempt to load authoritative version.json from common runtime locations.
	candidates := []string{
		"version.json",
		filepath.Join("..", "..", "version.json"),
		filepath.Join(".", "data", "version.json"),
		filepath.Join(".", ".agent", "version.json"),
		filepath.Join("..", "..", ".agent", "version.json"),
	}
	for _, p := range candidates {
		if loaded, err := LoadManifest(p); err == nil {
			m = loaded
			break
		}
	}

	// Build-time ldflags always win over disk files for binary accuracy.
	if BuildVersion != "" {
		if _, err := ParseSemVer(BuildVersion); err == nil {
			m.Version = BuildVersion
		}
	}
	if BuildNumberStr != "" {
		if n, err := strconv.Atoi(BuildNumberStr); err == nil && n > 0 {
			m.BuildNumber = n
		}
	}
	if BuildChannel != "" {
		m.Channel = BuildChannel
	}
	if BuildCommitSHA != "" {
		m.CommitSHA = BuildCommitSHA
	}
	if BuildDate != "" {
		m.BuildDate = BuildDate
	}

	if m.Version == "" {
		m.Version = "0.0.0-unknown"
	}
	if m.Channel == "" {
		m.Channel = "stable"
	}
	return m
}

// LoadManifest reads and strictly validates a version.json file.
func LoadManifest(path string) (Manifest, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return Manifest{}, err
	}
	data = bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF})
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return Manifest{}, fmt.Errorf("parse manifest %s: %w", path, err)
	}
	if err := m.Validate(); err != nil {
		return Manifest{}, fmt.Errorf("invalid manifest %s: %w", path, err)
	}
	return m, nil
}

// Validate checks format and internal consistency of the manifest.
func (m Manifest) Validate() error {
	if m.Version == "" {
		return fmt.Errorf("version is required")
	}
	if _, err := ParseSemVer(m.Version); err != nil {
		return fmt.Errorf("invalid version: %w", err)
	}
	if m.BuildNumber < 0 {
		return fmt.Errorf("build_number must be non-negative, got %d", m.BuildNumber)
	}
	if m.MinCompatibleVersion != "" {
		if _, err := ParseSemVer(m.MinCompatibleVersion); err != nil {
			return fmt.Errorf("invalid min_compatible_version: %w", err)
		}
	}
	if m.Components.ClientDriftSchema < 0 || m.Components.BackendAuthSchema < 0 || m.Components.BackendSystemSchema < 0 {
		return fmt.Errorf("schema versions must be non-negative")
	}
	return nil
}
