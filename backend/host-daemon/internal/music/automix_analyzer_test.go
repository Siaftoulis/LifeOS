package music

import (
	"bytes"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAnalyzePCMFeaturesDetectsBPMAndSilences(t *testing.T) {
	const sr = 8000
	const totalSec = 24
	const leadSilenceSec = 1.5
	const tailSilenceSec = 2.0
	const targetBPM = 120.0 // 0.5s per beat

	samples := make([]float32, sr*totalSec)
	beatSamples := int(math.Round(float64(sr) * 60.0 / targetBPM))
	startSample := int(leadSilenceSec * sr)
	endSample := int((totalSec - tailSilenceSec) * sr)

	// Synthesize kick-drum pulses (90 Hz exponentially decaying bursts) on every beat
	// plus a subtle sustained pad in the main body, dropping in the final 2s before tail silence.
	for i := startSample; i < endSample; i++ {
		rel := i - startSample
		inBeat := rel % beatSamples
		beatT := float64(inBeat) / float64(sr)
		kick := 0.0
		if beatT < 0.09 {
			kick = 0.75 * math.Exp(-beatT*32.0) * math.Sin(2*math.Pi*90.0*beatT)
		}
		pad := 0.12 * math.Sin(2*math.Pi*220.0*float64(i)/float64(sr))
		// Energy cliff in the last 1.5s before silence
		if i > endSample-int(1.5*sr) {
			kick *= 0.25
			pad *= 0.25
		}
		samples[i] = float32(kick + pad)
	}

	feat := AnalyzePCMFeatures("synth120", samples, sr)
	if feat.DurationMs != totalSec*1000 {
		t.Fatalf("duration_ms = %d, want %d", feat.DurationMs, totalSec*1000)
	}
	if math.Abs(feat.BPM-targetBPM) > 2.5 {
		t.Fatalf("BPM = %.1f, want %.1f (±2.5)", feat.BPM, targetBPM)
	}
	if feat.BPMConfidence < 0.55 {
		t.Fatalf("BPMConfidence = %.2f, want >= 0.55", feat.BPMConfidence)
	}
	if feat.SilenceLeadMs < 1300 || feat.SilenceLeadMs > 1700 {
		t.Fatalf("SilenceLeadMs = %d, want ~1500", feat.SilenceLeadMs)
	}
	if feat.SilenceTailMs < 1800 || feat.SilenceTailMs > 2200 {
		t.Fatalf("SilenceTailMs = %d, want ~2000", feat.SilenceTailMs)
	}
	if feat.OutroCueMs >= int64((totalSec-tailSilenceSec)*1000)-500 {
		t.Fatalf("OutroCueMs = %d did not detect energy cliff before tail silence", feat.OutroCueMs)
	}
	if feat.EnergyProfile == "" {
		t.Fatalf("expected non-empty EnergyProfile")
	}
}

func TestAutomixAnalysisEndpointsAndPersistence(t *testing.T) {
	if err := InitDB(t.TempDir()); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	t.Cleanup(func() { DB.Close() })

	want := TrackAudioFeatures{
		TrackID:       "vidAuto1234",
		DurationMs:    210000,
		BPM:           124.0,
		BPMConfidence: 0.82,
		BeatPhaseMs:   120,
		IntroCueMs:    1400,
		OutroCueMs:    196000,
		SilenceLeadMs: 650,
		SilenceTailMs: 2200,
		EnergyAvg:     0.64,
		EnergyTail:    0.28,
		CamelotKey:    "8A",
		LoudnessLUFS:  -11.5,
		EnergyProfile: "10,45,80,90",
		AnalyzerVer:   automixAnalyzerVersion,
		AnalyzedAt:    1700000000000,
	}
	if err := SaveTrackAudioFeatures(want); err != nil {
		t.Fatalf("SaveTrackAudioFeatures: %v", err)
	}

	mux := http.NewServeMux()
	RegisterRoutes(mux)

	// 1. Single GET
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/v1/music/analysis/vidAuto1234", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET analysis expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var got TrackAudioFeatures
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("decode failed: %v", err)
	}
	if got.BPM != want.BPM || got.OutroCueMs != want.OutroCueMs || got.CamelotKey != "8A" {
		t.Fatalf("mismatch: got %+v, want %+v", got, want)
	}

	// 2. Batch POST
	body := bytes.NewBufferString(`{"ids":["vidAuto1234","missing1234"]}`)
	rec2 := httptest.NewRecorder()
	mux.ServeHTTP(rec2, httptest.NewRequest(http.MethodPost, "/api/v1/music/analysis/batch", body))
	if rec2.Code != http.StatusOK {
		t.Fatalf("POST batch expected 200, got %d: %s", rec2.Code, rec2.Body.String())
	}
	var batch struct {
		Features map[string]TrackAudioFeatures `json:"features"`
	}
	if err := json.Unmarshal(rec2.Body.Bytes(), &batch); err != nil {
		t.Fatalf("decode batch failed: %v", err)
	}
	if _, ok := batch.Features["vidAuto1234"]; !ok {
		t.Fatalf("expected vidAuto1234 in batch features: %+v", batch)
	}
}

func TestEstimateCamelotKey(t *testing.T) {
	const sr = 8000
	const secs = 8
	synthChord := func(freqs []float64) []float32 {
		buf := make([]float32, sr*secs)
		for i := range buf {
			var v float64
			for _, f := range freqs {
				v += math.Sin(2.0 * math.Pi * f * float64(i) / float64(sr))
			}
			buf[i] = float32(v / float64(len(freqs)) * 0.7)
		}
		return buf
	}

	cMaj := synthChord([]float64{261.63, 329.63, 392.00}) // C4, E4, G4 -> 8B
	if got := estimateCamelotKey(cMaj, sr, 0, len(cMaj)); got != "8B" {
		t.Fatalf("C major chord key = %q, want 8B", got)
	}

	aMin := synthChord([]float64{220.00, 261.63, 329.63}) // A3, C4, E4 -> 8A
	if got := estimateCamelotKey(aMin, sr, 0, len(aMin)); got != "8A" {
		t.Fatalf("A minor chord key = %q, want 8A", got)
	}
}

