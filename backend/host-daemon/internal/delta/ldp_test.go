package delta

import (
	"bytes"
	"math/rand"
	"os"
	"path/filepath"
	"testing"
)

func roundTrip(t *testing.T, name string, oldData, newData []byte) Stats {
	t.Helper()
	dir := t.TempDir()
	oldPath := filepath.Join(dir, "old.bin")
	newPath := filepath.Join(dir, "new.bin")
	patchPath := filepath.Join(dir, "patch.ldp")
	outPath := filepath.Join(dir, "out.bin")

	if err := os.WriteFile(oldPath, oldData, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(newPath, newData, 0644); err != nil {
		t.Fatal(err)
	}
	stats, err := GenerateFiles(oldPath, newPath, patchPath)
	if err != nil {
		t.Fatalf("%s: GenerateFiles failed: %v", name, err)
	}
	if err := ApplyFiles(oldPath, patchPath, outPath); err != nil {
		t.Fatalf("%s: ApplyFiles failed: %v", name, err)
	}
	got, err := os.ReadFile(outPath)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, newData) {
		t.Fatalf("%s: reconstructed bytes mismatch (got %d bytes, want %d bytes)", name, len(got), len(newData))
	}
	return stats
}

func TestRoundTripEdgeCases(t *testing.T) {
	roundTrip(t, "both-empty", nil, nil)
	roundTrip(t, "empty-to-small", nil, []byte("hello lifeos"))
	roundTrip(t, "small-to-empty", []byte("hello lifeos"), nil)
	roundTrip(t, "identical", bytes.Repeat([]byte("ABCDEF0123456789"), 200), bytes.Repeat([]byte("ABCDEF0123456789"), 200))
	roundTrip(t, "single-byte-change", []byte("A"), []byte("B"))
	roundTrip(t, "small-diff", []byte("hello world"), []byte("hello lifeos!"))
}

func TestRoundTripApkLikePayloadHugeSavings(t *testing.T) {
	rng := rand.New(rand.NewSource(42))
	// Simulate a 4 MB APK: 3 MB unchanged native libs + 1 MB libapp.so with
	// shifted section and scattered code/offset modifications.
	unchangedA := make([]byte, 1536*1024)
	rng.Read(unchangedA)
	libApp := make([]byte, 1024*1024)
	rng.Read(libApp)
	unchangedB := make([]byte, 1536*1024)
	rng.Read(unchangedB)

	var oldBuf bytes.Buffer
	oldBuf.Write(unchangedA)
	oldBuf.Write(libApp)
	oldBuf.Write(unchangedB)

	// Build new APK: insert 512 bytes near start of libApp and tweak scattered offsets.
	newLibApp := make([]byte, 0, len(libApp)+512)
	newLibApp = append(newLibApp, libApp[:4096]...)
	ins := make([]byte, 512)
	rng.Read(ins)
	newLibApp = append(newLibApp, ins...)
	rest := append([]byte(nil), libApp[4096:]...)
	for i := 1000; i < len(rest); i += 12000 {
		rest[i] = rest[i] + 3
		if i+1 < len(rest) {
			rest[i+1] ^= 0x0f
		}
	}
	newLibApp = append(newLibApp, rest...)

	var newBuf bytes.Buffer
	newBuf.Write(unchangedA)
	newBuf.Write(newLibApp)
	newBuf.Write(unchangedB)

	stats := roundTrip(t, "apk-like-4mb", oldBuf.Bytes(), newBuf.Bytes())
	t.Logf("apk-like: base=%d target=%d patch=%d (%.2f%%)",
		stats.BaseSize, stats.TargetSize, stats.PatchSize,
		float64(stats.PatchSize)*100/float64(stats.TargetSize))

	if stats.PatchSize > stats.TargetSize/20 {
		t.Fatalf("expected patch < 5%% of target size, got %d / %d", stats.PatchSize, stats.TargetSize)
	}
}

func TestApplyRejectsCorruptBaseAndPatch(t *testing.T) {
	dir := t.TempDir()
	oldData := make([]byte, 4096)
	newData := make([]byte, 4096)
	for i := range oldData {
		oldData[i] = byte(i * 37)
		newData[i] = byte(i*37 + 1)
	}
	oldPath := filepath.Join(dir, "old.bin")
	newPath := filepath.Join(dir, "new.bin")
	patchPath := filepath.Join(dir, "patch.ldp")
	outPath := filepath.Join(dir, "out.bin")
	wrongBase := filepath.Join(dir, "wrong.bin")
	corruptPatch := filepath.Join(dir, "corrupt.ldp")

	_ = os.WriteFile(oldPath, oldData, 0644)
	_ = os.WriteFile(newPath, newData, 0644)
	if _, err := GenerateFiles(oldPath, newPath, patchPath); err != nil {
		t.Fatal(err)
	}

	// Wrong base must fail.
	badBase := append([]byte(nil), oldData...)
	badBase[10] ^= 0xff
	_ = os.WriteFile(wrongBase, badBase, 0644)
	if err := ApplyFiles(wrongBase, patchPath, outPath); err == nil {
		t.Fatalf("expected error on mismatched base SHA-256")
	}

	// Corrupt patch byte must fail.
	patchBytes, _ := os.ReadFile(patchPath)
	patchBytes[len(patchBytes)-1] ^= 0x55
	_ = os.WriteFile(corruptPatch, patchBytes, 0644)
	if err := ApplyFiles(oldPath, corruptPatch, outPath); err == nil {
		t.Fatalf("expected error on corrupted patch")
	}

	// Bad magic must fail.
	badMagic := append([]byte(nil), patchBytes...)
	copy(badMagic[0:4], "NOPE")
	_ = os.WriteFile(corruptPatch, badMagic, 0644)
	if err := ApplyFiles(oldPath, corruptPatch, outPath); err == nil {
		t.Fatalf("expected error on bad magic")
	}
}
