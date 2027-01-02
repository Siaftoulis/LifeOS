package version

import (
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"testing"

	_ "modernc.org/sqlite"
)

func TestSemVerComparisonsStandardAndLarge(t *testing.T) {
	cases := []struct {
		a    string
		b    string
		want int
	}{
		{"1.0.9", "1.0.10", -1},
		{"1.0.999", "1.0.1000", -1},
		{"1.0.9999", "1.0.10000", -1},
		{"1.9.0", "1.10.0", -1},
		{"1.99.99", "2.0.0", -1},
		{"1.15.2500", "1.15.2500", 0},
		{"2.100.10000", "2.99.99999", 1},
		// Beyond uint64 precision test (arbitrary precision via big.Int).
		{"1.0.99999999999999999999999999", "1.0.100000000000000000000000000", -1},
		{"v2.0.0+build.89", "2.0.0+build.999", 0},
		{"2.0.0-alpha.1", "2.0.0-alpha.2", -1},
		{"2.0.0-alpha.2", "2.0.0-alpha.10", -1},
		{"2.0.0-rc.1", "2.0.0", -1},
		{"2.0.0-alpha", "2.0.0-1", 1},
		{"2.3.2", "2.3.2-a", -1},
		{"2.3.2-a", "2.3.2-b", -1},
		{"2.3.2-b", "2.3.2-c", -1},
		{"2.3.2-z", "2.3.3", -1},
		{"2.3.3-alpha.1", "2.3.3", -1},
		{"2.3.3-rc.1", "2.3.3-a", -1},
	}

	for _, tc := range cases {
		got, err := CompareStrings(tc.a, tc.b)
		if err != nil {
			t.Fatalf("CompareStrings(%q, %q) unexpected error: %v", tc.a, tc.b, err)
		}
		if got != tc.want {
			t.Errorf("CompareStrings(%q, %q) = %d, want %d", tc.a, tc.b, got, tc.want)
		}
	}
}

func TestSemVerInvalidFormats(t *testing.T) {
	invalid := []string{
		"",
		"v",
		"1",
		"1.0",
		"1.0.0.0",
		"01.0.0",
		"1.02.0",
		"1.0.003",
		"-1.0.0",
		"1.-2.0",
		"1.0.a",
		"1.0.0-",
		"1.0.0+",
		"1.0.0-01",
		"1.0.0-alpha..1",
		"1.0.0+bad_meta",
	}

	for _, s := range invalid {
		if _, err := ParseSemVer(s); err == nil {
			t.Errorf("ParseSemVer(%q) expected error, got nil", s)
		}
	}
}

func TestValidateTransition(t *testing.T) {
	if err := ValidateTransition("1.6.8", "2.0.0", "major"); err != nil {
		t.Errorf("valid major bump failed: %v", err)
	}
	if err := ValidateTransition("1.0.999", "1.0.1000", "patch"); err != nil {
		t.Errorf("valid large patch bump failed: %v", err)
	}
	if err := ValidateTransition("2.0.0", "1.6.8", "patch"); err == nil {
		t.Errorf("expected downgrade bump to fail ValidateTransition")
	}
	if err := ValidateTransition("1.6.8", "1.6.8", "none"); err == nil {
		t.Errorf("expected duplicate version bump to fail ValidateTransition")
	}
}

func TestEvaluateTransitionUpgradeAndDowngrade(t *testing.T) {
	// Valid upgrade with breaking changes triggers backup + explicit confirmation warnings.
	up, err := EvaluateTransition(TransitionRequest{
		CurrentVersion:      "1.6.8",
		TargetVersion:       "2.0.0",
		Platform:            "windows",
		CurrentDriftSchema:  4,
		TargetDriftSchema:   4,
		CurrentAuthSchema:   1,
		TargetAuthSchema:    2,
		CurrentAPIVersion:   1,
		TargetAPIVersion:    1,
		TargetAvailable:     true,
		TargetHasChecksum:   true,
		TargetBreaking:      true,
		TargetMinCompatFrom: "2.0.0",
	})
	if err != nil {
		t.Fatal(err)
	}
	if !up.Allowed || up.Direction != DirectionUpgrade || !up.RequiresBackup || !up.RequiresExplicitConfirm {
		t.Errorf("unexpected upgrade report: %+v", up)
	}

	// Cross-major downgrade without explicit backup confirmation is BLOCKED.
	downBlocked, err := EvaluateTransition(TransitionRequest{
		CurrentVersion:        "2.0.0",
		TargetVersion:         "1.6.8",
		Platform:              "windows",
		CurrentDriftSchema:    4,
		TargetDriftSchema:     4,
		CurrentAuthSchema:     2,
		TargetAuthSchema:      1,
		CurrentAPIVersion:     1,
		TargetAPIVersion:      1,
		TargetAvailable:       true,
		TargetHasChecksum:     true,
		ReversibleMigrations:  false,
		ExplicitConfirmBackup: false,
	})
	if err != nil {
		t.Fatal(err)
	}
	if downBlocked.Allowed || downBlocked.Direction != DirectionDowngrade || !downBlocked.DatabaseRollbackRequired {
		t.Errorf("expected blocked downgrade report, got: %+v", downBlocked)
	}

	// Android downgrade flags PlatformReinstallRequired.
	androidDown, err := EvaluateTransition(TransitionRequest{
		CurrentVersion:        "2.5.100",
		TargetVersion:         "2.5.50",
		Platform:              "android",
		CurrentDriftSchema:    4,
		TargetDriftSchema:     4,
		CurrentAuthSchema:     2,
		TargetAuthSchema:      2,
		CurrentAPIVersion:     1,
		TargetAPIVersion:      1,
		TargetAvailable:       true,
		TargetHasChecksum:     true,
		ReversibleMigrations:  true,
		ExplicitConfirmBackup: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !androidDown.Allowed || !androidDown.PlatformReinstallRequired {
		t.Errorf("expected allowed android downgrade with PlatformReinstallRequired, got: %+v", androidDown)
	}

	// API version mismatch blocks transition in either direction.
	apiMismatch, err := EvaluateTransition(TransitionRequest{
		CurrentVersion:    "2.0.0",
		TargetVersion:     "3.0.0",
		CurrentAPIVersion: 1,
		TargetAPIVersion:  2,
		TargetAvailable:   true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if apiMismatch.Allowed {
		t.Errorf("expected API mismatch to block transition, got: %+v", apiMismatch)
	}
}

func TestRepositoryManifestAndImmutableLedger(t *testing.T) {
	root := filepath.Join("..", "..", "..", "..")
	manifestPath := filepath.Join(root, "version.json")
	ledgerPath := filepath.Join(root, "releases", "history.json")

	m, err := LoadManifest(manifestPath)
	if err != nil {
		t.Fatalf("LoadManifest(%s) failed: %v", manifestPath, err)
	}
	if _, err := ParseSemVer(m.Version); err != nil {
		t.Errorf("expected valid SemVer in version.json, got %q: %v", m.Version, err)
	}

	ledger, err := LoadLedger(ledgerPath)
	if err != nil {
		t.Fatalf("LoadLedger(%s) failed: %v", ledgerPath, err)
	}
	if len(ledger.Releases) == 0 {
		t.Fatal("expected non-empty release ledger")
	}

	// Immutability check: appending existing version with different SHA must fail.
	if err := ledger.CheckImmutableAppend(ReleaseRecord{
		Version:   "1.6.8",
		Tag:       "v1.6.8",
		CommitSHA: "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef",
	}); err == nil {
		t.Errorf("expected immutability violation for mutated v1.6.8")
	}

	// Latest recorded release must not exceed current HEAD version (equal right after publishing).
	last := ledger.Releases[len(ledger.Releases)-1]
	cmp, err := CompareStrings(last.Version, m.Version)
	if err != nil || cmp > 0 {
		t.Errorf("expected last published %s <= current %s (cmp=%d, err=%v)", last.Version, m.Version, cmp, err)
	}
}

func TestSnapshotRollbackAndCorruptRefusal(t *testing.T) {
	tmpDir := t.TempDir()
	dbPath := filepath.Join(tmpDir, "lifeos.db")

	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`PRAGMA journal_mode=WAL; CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT); INSERT INTO notes VALUES(1, 'original-v2');`); err != nil {
		t.Fatal(err)
	}
	_ = db.Close()

	sm := NewSnapshotManager(tmpDir)
	snap, err := sm.CreateSnapshot("test-before-change")
	if err != nil {
		t.Fatalf("CreateSnapshot failed: %v", err)
	}
	if _, ok := snap.Databases["lifeos.db"]; !ok {
		t.Fatalf("expected lifeos.db in snapshot manifest")
	}

	// Mutate live DB to simulate post-upgrade data.
	db, err = sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`UPDATE notes SET body='mutated-after-upgrade' WHERE id=1;`); err != nil {
		t.Fatal(err)
	}
	_ = db.Close()

	// Roll back to valid snapshot.
	restored, safetyID, err := sm.RollbackToSnapshot(snap.ID)
	if err != nil {
		t.Fatalf("RollbackToSnapshot failed: %v", err)
	}
	if restored.ID != snap.ID || safetyID == "" {
		t.Fatalf("unexpected rollback result: restored=%s safety=%s", restored.ID, safetyID)
	}

	// Confirm original content was restored.
	db, err = sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	var body string
	if err := db.QueryRow(`SELECT body FROM notes WHERE id=1`).Scan(&body); err != nil {
		t.Fatal(err)
	}
	_ = db.Close()
	if body != "original-v2" {
		t.Errorf("expected restored body 'original-v2', got %q", body)
	}

	// Corrupt snapshot DB file and verify rollback REFUSES without touching live data.
	corruptTarget := filepath.Join(sm.SnapshotDir, snap.ID, "dbs", "lifeos.db")
	if err := os.WriteFile(corruptTarget, []byte("corrupted"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, _, err := sm.RollbackToSnapshot(snap.ID); err == nil || !strings.Contains(err.Error(), "checksum mismatch") {
		t.Fatalf("expected checksum mismatch refusal on corrupted snapshot, got: %v", err)
	}

	// Verify live DB still intact.
	db, err = sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`SELECT body FROM notes WHERE id=1`).Scan(&body); err != nil {
		t.Fatal(err)
	}
	_ = db.Close()
	if body != "original-v2" {
		t.Errorf("live DB was altered after refused rollback: got %q", body)
	}
}

func TestVerifyFileSHA256(t *testing.T) {
	f := filepath.Join(t.TempDir(), "artifact.bin")
	if err := os.WriteFile(f, []byte("lifeos-release-payload"), 0600); err != nil {
		t.Fatal(err)
	}
	sum, err := ComputeFileSHA256(f)
	if err != nil {
		t.Fatal(err)
	}
	if err := VerifyFileSHA256(f, sum); err != nil {
		t.Errorf("expected valid checksum verification, got: %v", err)
	}
	if err := VerifyFileSHA256(f, strings.Repeat("0", 64)); err == nil {
		t.Errorf("expected checksum mismatch error for tampered digest")
	}
}
