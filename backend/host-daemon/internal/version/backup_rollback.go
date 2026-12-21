package version

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	_ "modernc.org/sqlite"
)

const (
	defaultSnapshotDir = "./data/release_snapshots"
	defaultStateFile   = "./data/release_state.json"
)

var snapshotMu sync.Mutex

// ReleaseState tracks installed, previous, and rollback release pointers on disk.
type ReleaseState struct {
	InstalledVersion string `json:"installed_version"`
	InstalledBuild   int    `json:"installed_build"`
	PreviousVersion  string `json:"previous_version,omitempty"`
	PreviousBuild    int    `json:"previous_build,omitempty"`
	RollbackSnapshot string `json:"rollback_snapshot,omitempty"`
	UpdatedAt        string `json:"updated_at"`
}

// SnapshotManifest records SHA-256 checksums for every file inside a snapshot.
type SnapshotManifest struct {
	ID            string            `json:"id"`
	Version       string            `json:"version"`
	BuildNumber   int               `json:"build_number"`
	Reason        string            `json:"reason"`
	CreatedAt     string            `json:"created_at"`
	SchemaVersion int               `json:"schema_version"`
	Databases     map[string]string `json:"databases"` // filename -> sha256
	Configs       map[string]string `json:"configs"`   // filename -> sha256
	Binaries      map[string]string `json:"binaries,omitempty"`
}

// SnapshotManager performs safe online SQLite backups, checksum verification,
// release state persistence, and atomic rollback with pre-rollback safety copies.
type SnapshotManager struct {
	DataDir     string
	SnapshotDir string
	StateFile   string
}

// NewSnapshotManager constructs a manager rooted at dataDir (defaults to ./data).
func NewSnapshotManager(dataDir string) *SnapshotManager {
	if dataDir == "" {
		dataDir = "./data"
	}
	return &SnapshotManager{
		DataDir:     dataDir,
		SnapshotDir: filepath.Join(dataDir, "release_snapshots"),
		StateFile:   filepath.Join(dataDir, "release_state.json"),
	}
}

// ComputeFileSHA256 returns the lowercase hex SHA-256 digest of a file.
func ComputeFileSHA256(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()

	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// VerifyFileSHA256 verifies a file matches an expected SHA-256 hex digest.
func VerifyFileSHA256(path, expected string) error {
	exp := strings.ToLower(strings.TrimSpace(expected))
	if exp == "" {
		return fmt.Errorf("expected SHA-256 checksum is empty")
	}
	if len(exp) != 64 {
		return fmt.Errorf("expected SHA-256 checksum has invalid length %d", len(exp))
	}
	actual, err := ComputeFileSHA256(path)
	if err != nil {
		return fmt.Errorf("failed to hash %s: %w", path, err)
	}
	if actual != exp {
		return fmt.Errorf("checksum mismatch for %s: expected %s, got %s", filepath.Base(path), exp, actual)
	}
	return nil
}

// LoadState reads release_state.json, initializing it from Current() if absent.
func (sm *SnapshotManager) LoadState() ReleaseState {
	data, err := os.ReadFile(sm.StateFile)
	if err == nil {
		var st ReleaseState
		if json.Unmarshal(data, &st) == nil && st.InstalledVersion != "" {
			return st
		}
	}
	cur := Current()
	return ReleaseState{
		InstalledVersion: cur.Version,
		InstalledBuild:   cur.BuildNumber,
		UpdatedAt:        time.Now().UTC().Format(time.RFC3339),
	}
}

// SaveState atomically persists release_state.json.
func (sm *SnapshotManager) SaveState(st ReleaseState) error {
	if err := os.MkdirAll(filepath.Dir(sm.StateFile), 0700); err != nil {
		return err
	}
	st.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
	data, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	tmp := sm.StateFile + ".tmp"
	if err := os.WriteFile(tmp, data, 0600); err != nil {
		return err
	}
	return os.Rename(tmp, sm.StateFile)
}

// RecordTransition updates installed/previous/rollback pointers after a completed transition.
func (sm *SnapshotManager) RecordTransition(targetVersion string, targetBuild int, snapshotID string) error {
	if _, err := ParseSemVer(targetVersion); err != nil {
		return fmt.Errorf("invalid target version: %w", err)
	}
	prev := sm.LoadState()
	next := ReleaseState{
		InstalledVersion: strings.TrimPrefix(targetVersion, "v"),
		InstalledBuild:   targetBuild,
		PreviousVersion:  prev.InstalledVersion,
		PreviousBuild:    prev.InstalledBuild,
		RollbackSnapshot: snapshotID,
	}
	return sm.SaveState(next)
}

// CreateSnapshot creates a consistent online backup of all top-level SQLite databases
// in DataDir using SQLite VACUUM INTO (WAL-safe), plus selected config files and metadata.
func (sm *SnapshotManager) CreateSnapshot(reason string) (SnapshotManifest, error) {
	snapshotMu.Lock()
	defer snapshotMu.Unlock()

	cur := Current()
	now := time.Now().UTC()
	id := fmt.Sprintf("snap-%s-b%d-%d", strings.ReplaceAll(cur.Version, "+", "_"), cur.BuildNumber, now.UnixNano())
	snapPath := filepath.Join(sm.SnapshotDir, id)
	dbOutDir := filepath.Join(snapPath, "dbs")
	cfgOutDir := filepath.Join(snapPath, "config")

	if err := os.MkdirAll(dbOutDir, 0700); err != nil {
		return SnapshotManifest{}, err
	}
	if err := os.MkdirAll(cfgOutDir, 0700); err != nil {
		return SnapshotManifest{}, err
	}

	manifest := SnapshotManifest{
		ID:            id,
		Version:       cur.Version,
		BuildNumber:   cur.BuildNumber,
		Reason:        reason,
		CreatedAt:     now.Format(time.RFC3339),
		SchemaVersion: cur.Components.BackendAuthSchema,
		Databases:     make(map[string]string),
		Configs:       make(map[string]string),
		Binaries:      make(map[string]string),
	}

	entries, err := os.ReadDir(sm.DataDir)
	if err != nil && !os.IsNotExist(err) {
		return SnapshotManifest{}, err
	}

	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		srcPath := filepath.Join(sm.DataDir, name)
		switch {
		case strings.HasSuffix(name, ".db"):
			dstPath := filepath.Join(dbOutDir, name)
			if err := backupSQLiteFile(srcPath, dstPath); err != nil {
				_ = os.RemoveAll(snapPath)
				return SnapshotManifest{}, fmt.Errorf("backup database %s: %w", name, err)
			}
			sum, err := ComputeFileSHA256(dstPath)
			if err != nil {
				_ = os.RemoveAll(snapPath)
				return SnapshotManifest{}, err
			}
			manifest.Databases[name] = sum
		case name == "version.json" || name == "release_state.json":
			dstPath := filepath.Join(cfgOutDir, name)
			if err := copyFile(srcPath, dstPath, 0600); err != nil {
				_ = os.RemoveAll(snapPath)
				return SnapshotManifest{}, fmt.Errorf("backup config %s: %w", name, err)
			}
			sum, err := ComputeFileSHA256(dstPath)
			if err != nil {
				_ = os.RemoveAll(snapPath)
				return SnapshotManifest{}, err
			}
			manifest.Configs[name] = sum
		}
	}

	manifestBytes, err := json.MarshalIndent(manifest, "", "  ")
	if err != nil {
		return SnapshotManifest{}, err
	}
	if err := os.WriteFile(filepath.Join(snapPath, "manifest.json"), manifestBytes, 0600); err != nil {
		return SnapshotManifest{}, err
	}

	st := sm.LoadState()
	st.RollbackSnapshot = id
	_ = sm.SaveState(st)

	return manifest, nil
}

// ListSnapshots returns all valid snapshots sorted newest-first.
func (sm *SnapshotManager) ListSnapshots() ([]SnapshotManifest, error) {
	entries, err := os.ReadDir(sm.SnapshotDir)
	if err != nil {
		if os.IsNotExist(err) {
			return []SnapshotManifest{}, nil
		}
		return nil, err
	}

	var list []SnapshotManifest
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		m, err := sm.LoadSnapshot(e.Name())
		if err != nil {
			continue
		}
		list = append(list, m)
	}
	sort.Slice(list, func(i, j int) bool {
		return list[i].CreatedAt > list[j].CreatedAt
	})
	return list, nil
}

// LoadSnapshot reads a snapshot manifest by ID, rejecting path traversal.
func (sm *SnapshotManager) LoadSnapshot(snapshotID string) (SnapshotManifest, error) {
	cleanID := filepath.Base(snapshotID)
	if cleanID == "." || cleanID == ".." || cleanID != snapshotID {
		return SnapshotManifest{}, fmt.Errorf("invalid snapshot id %q", snapshotID)
	}
	data, err := os.ReadFile(filepath.Join(sm.SnapshotDir, cleanID, "manifest.json"))
	if err != nil {
		return SnapshotManifest{}, err
	}
	var m SnapshotManifest
	if err := json.Unmarshal(data, &m); err != nil {
		return SnapshotManifest{}, err
	}
	return m, nil
}

// VerifySnapshotIntegrity verifies SHA-256 checksums of every DB and config file in the snapshot.
func (sm *SnapshotManager) VerifySnapshotIntegrity(snapshotID string) (SnapshotManifest, error) {
	m, err := sm.LoadSnapshot(snapshotID)
	if err != nil {
		return SnapshotManifest{}, fmt.Errorf("snapshot %q not found: %w", snapshotID, err)
	}
	snapPath := filepath.Join(sm.SnapshotDir, m.ID)
	for name, expected := range m.Databases {
		if err := VerifyFileSHA256(filepath.Join(snapPath, "dbs", name), expected); err != nil {
			return SnapshotManifest{}, fmt.Errorf("snapshot integrity failed for db %s: %w", name, err)
		}
	}
	for name, expected := range m.Configs {
		if err := VerifyFileSHA256(filepath.Join(snapPath, "config", name), expected); err != nil {
			return SnapshotManifest{}, fmt.Errorf("snapshot integrity failed for config %s: %w", name, err)
		}
	}
	return m, nil
}

// RollbackToSnapshot validates snapshot checksums FIRST, takes a safety snapshot
// of the current live DBs so failed/unwanted rollbacks are reversible, and
// atomically restores every backed-up DB and config file.
func (sm *SnapshotManager) RollbackToSnapshot(snapshotID string) (restored SnapshotManifest, safetySnapshotID string, err error) {
	// 1. Validate snapshot integrity BEFORE touching any live file.
	restored, err = sm.VerifySnapshotIntegrity(snapshotID)
	if err != nil {
		return SnapshotManifest{}, "", err
	}

	// 2. Take a safety snapshot of current state before overwriting anything.
	safety, err := sm.CreateSnapshot("pre-rollback-safety:" + restored.ID)
	if err != nil {
		return SnapshotManifest{}, "", fmt.Errorf("aborting rollback: failed to create pre-rollback safety snapshot: %w", err)
	}
	safetySnapshotID = safety.ID

	snapshotMu.Lock()
	defer snapshotMu.Unlock()

	snapPath := filepath.Join(sm.SnapshotDir, restored.ID)
	for name := range restored.Databases {
		src := filepath.Join(snapPath, "dbs", name)
		dst := filepath.Join(sm.DataDir, name)
		tmp := dst + ".rollback.tmp"
		if err := copyFile(src, tmp, 0600); err != nil {
			_ = os.Remove(tmp)
			return SnapshotManifest{}, safetySnapshotID, fmt.Errorf("restore db %s failed (safety snapshot %s preserved): %w", name, safetySnapshotID, err)
		}
		// Remove stale WAL/SHM sidecars after replacing main DB file.
		_ = os.Remove(dst + "-wal")
		_ = os.Remove(dst + "-shm")
		if err := os.Rename(tmp, dst); err != nil {
			_ = os.Remove(tmp)
			return SnapshotManifest{}, safetySnapshotID, fmt.Errorf("atomic replace db %s failed (safety snapshot %s preserved): %w", name, safetySnapshotID, err)
		}
	}

	for name := range restored.Configs {
		src := filepath.Join(snapPath, "config", name)
		dst := filepath.Join(sm.DataDir, name)
		tmp := dst + ".rollback.tmp"
		if err := copyFile(src, tmp, 0600); err != nil {
			_ = os.Remove(tmp)
			return SnapshotManifest{}, safetySnapshotID, fmt.Errorf("restore config %s failed (safety snapshot %s preserved): %w", name, safetySnapshotID, err)
		}
		if err := os.Rename(tmp, dst); err != nil {
			_ = os.Remove(tmp)
			return SnapshotManifest{}, safetySnapshotID, fmt.Errorf("atomic replace config %s failed (safety snapshot %s preserved): %w", name, safetySnapshotID, err)
		}
	}

	// Update state pointer after restore so rollback target reflects safety snapshot.
	prev := sm.LoadState()
	_ = sm.SaveState(ReleaseState{
		InstalledVersion: restored.Version,
		InstalledBuild:   restored.BuildNumber,
		PreviousVersion:  prev.InstalledVersion,
		PreviousBuild:    prev.InstalledBuild,
		RollbackSnapshot: safetySnapshotID,
	})

	return restored, safetySnapshotID, nil
}

// backupSQLiteFile creates a consistent online SQLite backup via VACUUM INTO.
// Falls back to direct copy only if the source DB cannot execute VACUUM INTO (e.g., empty/locked fixture).
func backupSQLiteFile(srcPath, dstPath string) error {
	_ = os.Remove(dstPath)
	db, err := sql.Open("sqlite", srcPath)
	if err != nil {
		return err
	}
	defer db.Close()

	_, _ = db.Exec("PRAGMA busy_timeout = 5000;")
	escaped := strings.ReplaceAll(filepath.ToSlash(dstPath), "'", "''")
	if _, err := db.Exec(fmt.Sprintf("VACUUM INTO '%s'", escaped)); err != nil {
		return err
	}
	return nil
}

func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()

	out, err := os.OpenFile(dst, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}
