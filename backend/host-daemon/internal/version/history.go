package version

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// ArtifactRecord captures immutable checksum metadata for a release distributable.
type ArtifactRecord struct {
	Name   string `json:"name"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size,omitempty"`
}

// ReleaseRecord represents a single immutable published release.
type ReleaseRecord struct {
	Version              string                    `json:"version"`
	Tag                  string                    `json:"tag"`
	CommitSHA            string                    `json:"commit_sha"`
	ReleaseDate          string                    `json:"release_date"`
	Channel              string                    `json:"channel"`
	BuildNumber          int                       `json:"build_number"`
	APIVersion           int                       `json:"api_version"`
	ClientDriftSchema    int                       `json:"client_drift_schema"`
	BackendAuthSchema    int                       `json:"backend_auth_schema"`
	MinCompatibleFrom    string                    `json:"min_compatible_from"`
	ReversibleMigrations bool                      `json:"reversible_migrations"`
	Breaking             bool                      `json:"breaking"`
	Summary              string                    `json:"summary"`
	Artifacts            map[string]ArtifactRecord `json:"artifacts"`
}

// Ledger stores the complete ordered history of immutable releases.
type Ledger struct {
	SchemaVersion int             `json:"schema_version"`
	Product       string          `json:"product"`
	Policy        string          `json:"policy,omitempty"`
	Releases      []ReleaseRecord `json:"releases"`
}

// LoadDefaultLedger tries common runtime locations for releases/history.json.
func LoadDefaultLedger() (Ledger, error) {
	candidates := []string{
		filepath.Join("releases", "history.json"),
		filepath.Join(".", "data", "releases_history.json"),
		filepath.Join("..", "..", "releases", "history.json"),
	}
	var lastErr error
	for _, p := range candidates {
		l, err := LoadLedger(p)
		if err == nil {
			return l, nil
		}
		lastErr = err
	}
	return Ledger{}, lastErr
}

// LoadLedger reads and validates an immutable release ledger JSON file.
func LoadLedger(path string) (Ledger, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return Ledger{}, err
	}
	var l Ledger
	if err := json.Unmarshal(data, &l); err != nil {
		return Ledger{}, fmt.Errorf("parse ledger %s: %w", path, err)
	}
	if err := l.Validate(); err != nil {
		return Ledger{}, fmt.Errorf("invalid ledger %s: %w", path, err)
	}
	return l, nil
}

// Validate enforces release immutability and valid SemVer formatting across the ledger.
func (l Ledger) Validate() error {
	seenVersions := make(map[string]string, len(l.Releases))
	seenTags := make(map[string]bool, len(l.Releases))

	for i, rel := range l.Releases {
		v, err := ParseSemVer(rel.Version)
		if err != nil {
			return fmt.Errorf("release[%d] invalid version %q: %w", i, rel.Version, err)
		}
		canonical := v.String()
		if prevSHA, exists := seenVersions[canonical]; exists {
			return fmt.Errorf("duplicate published release version %s (existing SHA %s, duplicate SHA %s)", canonical, prevSHA, rel.CommitSHA)
		}
		if rel.Tag != "" {
			if seenTags[rel.Tag] {
				return fmt.Errorf("duplicate published release tag %s", rel.Tag)
			}
			seenTags[rel.Tag] = true
		}
		if strings.TrimSpace(rel.CommitSHA) == "" {
			return fmt.Errorf("release %s is missing immutable commit_sha", canonical)
		}
		if rel.MinCompatibleFrom != "" {
			if _, err := ParseSemVer(rel.MinCompatibleFrom); err != nil {
				return fmt.Errorf("release %s invalid min_compatible_from %q: %w", canonical, rel.MinCompatibleFrom, err)
			}
		}
		for assetKey, art := range rel.Artifacts {
			if art.SHA256 != "" && len(art.SHA256) != 64 {
				return fmt.Errorf("release %s artifact %s has invalid SHA-256 length %d", canonical, assetKey, len(art.SHA256))
			}
		}
		seenVersions[canonical] = rel.CommitSHA
	}
	return nil
}

// Find returns a release record by version or tag (matching with or without leading "v").
func (l Ledger) Find(versionOrTag string) (ReleaseRecord, bool) {
	norm := strings.TrimPrefix(strings.TrimSpace(versionOrTag), "v")
	for _, rel := range l.Releases {
		if rel.Version == norm || rel.Tag == versionOrTag || strings.TrimPrefix(rel.Tag, "v") == norm {
			return rel, true
		}
	}
	return ReleaseRecord{}, false
}

// CheckImmutableAppend ensures a candidate release does not duplicate or mutate an existing published version.
func (l Ledger) CheckImmutableAppend(candidate ReleaseRecord) error {
	if existing, ok := l.Find(candidate.Version); ok {
		if existing.CommitSHA != candidate.CommitSHA {
			return fmt.Errorf("immutability violation: version %s is already published at %s and cannot point to %s", candidate.Version, existing.CommitSHA, candidate.CommitSHA)
		}
		return fmt.Errorf("duplicate release: version %s is already published at %s", candidate.Version, existing.CommitSHA)
	}
	if candidate.Tag != "" {
		if existing, ok := l.Find(candidate.Tag); ok {
			return fmt.Errorf("duplicate release tag: %s is already bound to %s (%s)", candidate.Tag, existing.Version, existing.CommitSHA)
		}
	}
	return nil
}
