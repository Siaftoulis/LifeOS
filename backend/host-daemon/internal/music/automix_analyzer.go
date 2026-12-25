package music

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"net/http"
	"os"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	automixAnalyzerVersion = 2
	automixSampleRate      = 8000
	automixFrameMs         = 50
	automixFrameSamples    = automixSampleRate * automixFrameMs / 1000 // 400 samples per 50ms
	automixMaxAnalyzeSec   = 600                                       // cap at 10m to protect RAM
)

// TrackAudioFeatures holds lightweight DSP analysis cached per track on the host
// daemon so mobile clients download ~250 bytes of JSON for Smart Automix transitions.
type TrackAudioFeatures struct {
	TrackID       string  `json:"track_id"`
	DurationMs    int64   `json:"duration_ms"`
	BPM           float64 `json:"bpm"`
	BPMConfidence float64 `json:"bpm_confidence"`
	BeatPhaseMs   int64   `json:"beat_phase_ms"`
	IntroCueMs    int64   `json:"intro_cue_ms"`
	OutroCueMs    int64   `json:"outro_cue_ms"`
	SilenceLeadMs int64   `json:"silence_lead_ms"`
	SilenceTailMs int64   `json:"silence_tail_ms"`
	EnergyAvg     float64 `json:"energy_avg"`
	EnergyTail    float64 `json:"energy_tail"`
	CamelotKey    string  `json:"camelot_key,omitempty"`
	LoudnessLUFS  float64 `json:"loudness_lufs"`
	EnergyProfile string  `json:"energy_profile,omitempty"`
	AnalyzerVer   int     `json:"analyzer_ver"`
	AnalyzedAt    int64   `json:"analyzed_at"`
}

type analysisJob struct {
	trackID  string
	filePath string
}

var (
	analysisWorkerOnce sync.Once
	analysisJobs       = make(chan analysisJob, 64)
	analysisPendingMu  sync.Mutex
	analysisPending    = make(map[string]bool)
	ffmpegMissingOnce  sync.Once
)

// StartAutomixAnalyzerWorker starts the single background DSP worker goroutine.
func StartAutomixAnalyzerWorker() {
	analysisWorkerOnce.Do(func() {
		go func() {
			for job := range analysisJobs {
				runTrackAnalysisJob(job)
			}
		}()
	})
}

// EnqueueTrackAnalysis schedules non-blocking background audio analysis for a
// cached or downloaded track. Safe to call even when ffmpeg or DB is unavailable.
func EnqueueTrackAnalysis(trackID, filePath string) {
	trackID = strings.TrimSpace(trackID)
	filePath = strings.TrimSpace(filePath)
	if DB == nil || trackID == "" || filePath == "" || !isValidMediaID(trackID) {
		return
	}
	if _, err := resolveFFmpegBinary(); err != nil {
		ffmpegMissingOnce.Do(func() {
			log.Printf("music automix: ffmpeg not found on PATH; server-side BPM/cue analysis disabled (client uses smart fallback fade)")
		})
		return
	}
	if existing, ok := GetTrackAudioFeatures(trackID); ok && existing.AnalyzerVer >= automixAnalyzerVersion {
		return
	}

	analysisPendingMu.Lock()
	if analysisPending[trackID] {
		analysisPendingMu.Unlock()
		return
	}
	analysisPending[trackID] = true
	analysisPendingMu.Unlock()

	StartAutomixAnalyzerWorker()
	select {
	case analysisJobs <- analysisJob{trackID: trackID, filePath: filePath}:
	default:
		analysisPendingMu.Lock()
		delete(analysisPending, trackID)
		analysisPendingMu.Unlock()
	}
}

func runTrackAnalysisJob(job analysisJob) {
	defer func() {
		analysisPendingMu.Lock()
		delete(analysisPending, job.trackID)
		analysisPendingMu.Unlock()
	}()
	if DB == nil {
		return
	}
	if existing, ok := GetTrackAudioFeatures(job.trackID); ok && existing.AnalyzerVer >= automixAnalyzerVersion {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 18*time.Second)
	defer cancel()

	samples, err := decodeMonoPCM16(ctx, job.filePath)
	if err != nil || len(samples) < automixSampleRate*4 {
		return
	}
	features := AnalyzePCMFeatures(job.trackID, samples, automixSampleRate)
	if err := SaveTrackAudioFeatures(features); err != nil {
		log.Printf("music automix: save features %s failed: %v", job.trackID, err)
	}
}

func resolveFFmpegBinary() (string, error) {
	if custom := strings.TrimSpace(os.Getenv("MUSIC_FFMPEG_PATH")); custom != "" {
		if st, err := os.Stat(custom); err == nil && !st.IsDir() {
			return custom, nil
		}
	}
	return exec.LookPath("ffmpeg")
}

// decodeMonoPCM16 decodes an audio file into mono 8kHz float32 samples in [-1, 1]
// via ffmpeg stdout pipe (zero extra temp files written to disk).
func decodeMonoPCM16(ctx context.Context, filePath string) ([]float32, error) {
	ffmpegBin, err := resolveFFmpegBinary()
	if err != nil {
		return nil, err
	}
	if _, err := os.Stat(filePath); err != nil {
		return nil, err
	}

	cmd := exec.CommandContext(
		ctx,
		ffmpegBin,
		"-v", "error",
		"-t", strconv.Itoa(automixMaxAnalyzeSec),
		"-i", filePath,
		"-vn",
		"-ac", "1",
		"-ar", strconv.Itoa(automixSampleRate),
		"-f", "s16le",
		"pipe:1",
	)
	var out bytes.Buffer
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		return nil, err
	}
	raw := out.Bytes()
	n := len(raw) / 2
	if n == 0 {
		return nil, fmt.Errorf("empty pcm output")
	}
	samples := make([]float32, n)
	for i := 0; i < n; i++ {
		v := int16(binary.LittleEndian.Uint16(raw[i*2 : i*2+2]))
		samples[i] = float32(v) / 32768.0
	}
	return samples, nil
}

// AnalyzePCMFeatures runs pure-Go DSP analysis inspired by YumaPlayer, BitChord,
// and pyCrossfade:
//  1. 50ms RMS envelope for lead/tail silence trimming and intro/outro energy cliffs
//  2. Half-wave onset-flux autocorrelation for BPM, confidence, and beat phase
//  3. 32-bucket quantized energy profile and simplified loudness LUFS
func AnalyzePCMFeatures(trackID string, samples []float32, sampleRate int) TrackAudioFeatures {
	if sampleRate <= 0 {
		sampleRate = automixSampleRate
	}
	totalSamples := len(samples)
	durationMs := int64(float64(totalSamples) * 1000.0 / float64(sampleRate))

	feat := TrackAudioFeatures{
		TrackID:      trackID,
		DurationMs:   durationMs,
		EnergyAvg:    0.5,
		EnergyTail:   0.5,
		LoudnessLUFS: -14.0,
		AnalyzerVer:  automixAnalyzerVersion,
		AnalyzedAt:   time.Now().UnixMilli(),
	}
	if totalSamples < sampleRate*2 {
		return feat
	}

	frameSize := sampleRate * automixFrameMs / 1000
	if frameSize < 1 {
		frameSize = 1
	}
	numFrames := totalSamples / frameSize
	if numFrames < 4 {
		return feat
	}

	rms := make([]float64, numFrames)
	peakRMS := 0.0
	sumSqAll := 0.0
	for f := 0; f < numFrames; f++ {
		start := f * frameSize
		end := start + frameSize
		sumSq := 0.0
		for i := start; i < end; i++ {
			s := float64(samples[i])
			sumSq += s * s
		}
		v := math.Sqrt(sumSq / float64(frameSize))
		rms[f] = v
		sumSqAll += sumSq
		if v > peakRMS {
			peakRMS = v
		}
	}

	if peakRMS < 1e-6 {
		return feat
	}

	// Simplified integrated loudness in dBFS/LUFS range [-32, -4]
	overallRMS := math.Sqrt(sumSqAll / float64(numFrames*frameSize))
	if overallRMS > 1e-6 {
		lufs := 20.0*math.Log10(overallRMS) - 0.691
		feat.LoudnessLUFS = math.Round(clampFloat(lufs, -32.0, -4.0)*10.0) / 10.0
	}

	// 1. Lead & tail silence detection (-42 dB relative to track peak = ~0.008 * peak)
	silenceThresh := peakRMS * 0.012
	firstAudible := 0
	for f := 0; f < numFrames; f++ {
		if rms[f] >= silenceThresh {
			firstAudible = f
			break
		}
	}
	lastAudible := numFrames - 1
	for f := numFrames - 1; f >= firstAudible; f-- {
		if rms[f] >= silenceThresh {
			lastAudible = f
			break
		}
	}

	feat.SilenceLeadMs = int64(firstAudible * automixFrameMs)
	feat.SilenceTailMs = int64((numFrames - 1 - lastAudible) * automixFrameMs)

	// 2. Body average energy and Intro / Outro energy-cliff cue points
	bodyStart := min(numFrames-1, firstAudible+(numFrames/10))
	bodyEnd := max(bodyStart+1, lastAudible-(numFrames/10))
	bodySum := 0.0
	for f := bodyStart; f < bodyEnd; f++ {
		bodySum += rms[f]
	}
	bodyAvg := bodySum / float64(bodyEnd-bodyStart)
	feat.EnergyAvg = math.Round(clampFloat(bodyAvg/peakRMS, 0.0, 1.0)*1000.0) / 1000.0

	// Intro cue: first frame where energy reaches 40% of bodyAvg (cap at 20s)
	introThresh := bodyAvg * 0.40
	introFrame := firstAudible
	maxIntroFrame := min(lastAudible, 20000/automixFrameMs)
	for f := firstAudible; f <= maxIntroFrame; f++ {
		if rms[f] >= introThresh {
			introFrame = f
			break
		}
	}
	feat.IntroCueMs = int64(introFrame * automixFrameMs)

	// Outro cue (YumaPlayer energy cliff): scan backwards up to 22s from lastAudible
	// using a 500ms moving average so sparse outro transients do not mask the energy drop.
	outroThresh := bodyAvg * 0.55
	outroFrame := lastAudible
	minOutroFrame := max(introFrame+20, lastAudible-(22000/automixFrameMs))
	const smoothWin = 10 // 500ms
	for f := lastAudible; f >= minOutroFrame; f-- {
		lo := max(firstAudible, f-smoothWin/2)
		hi := min(lastAudible, f+smoothWin/2)
		sum := 0.0
		for j := lo; j <= hi; j++ {
			sum += rms[j]
		}
		avg := sum / float64(hi-lo+1)
		if avg >= outroThresh {
			outroFrame = f
			break
		}
	}
	feat.OutroCueMs = int64(outroFrame * automixFrameMs)

	// Tail energy ratio (last 10 seconds before tail silence)
	tailFrames := min(lastAudible-firstAudible+1, 10000/automixFrameMs)
	if tailFrames > 0 {
		tailSum := 0.0
		for f := lastAudible - tailFrames + 1; f <= lastAudible; f++ {
			tailSum += rms[f]
		}
		feat.EnergyTail = math.Round(clampFloat((tailSum/float64(tailFrames))/peakRMS, 0.0, 1.0)*1000.0) / 1000.0
	}

	// 3. BPM, confidence & beat phase from onset envelope (10ms hop = 100 Hz)
	bpm, conf, phaseMs := estimateBPMAndPhase(samples, sampleRate, firstAudible*frameSize, (lastAudible+1)*frameSize)
	feat.BPM = bpm
	feat.BPMConfidence = conf
	feat.BeatPhaseMs = phaseMs

	// 4. Harmonic key estimation (Goertzel 12-bin chroma + Temperley profiles -> Camelot wheel)
	feat.CamelotKey = estimateCamelotKey(samples, sampleRate, firstAudible*frameSize, (lastAudible+1)*frameSize)

	// 5. 32-bucket quantized energy profile for compact UI visualization
	feat.EnergyProfile = buildEnergyProfile(rms, peakRMS, 32)

	return feat
}

func estimateBPMAndPhase(samples []float32, sampleRate, startIdx, endIdx int) (float64, float64, int64) {
	if endIdx > len(samples) {
		endIdx = len(samples)
	}
	if startIdx < 0 {
		startIdx = 0
	}
	// Analyze up to 90s from the middle of the track for steady tempo estimation
	span := endIdx - startIdx
	if span < sampleRate*6 {
		return 0, 0, 0
	}
	maxSpan := sampleRate * 90
	winStart := startIdx
	if span > maxSpan {
		winStart = startIdx + (span-maxSpan)/2
		span = maxSpan
	}
	winEnd := winStart + span

	hop := sampleRate / 100 // 10ms hop -> 100 Hz onset envelope
	if hop < 1 {
		hop = 1
	}
	nEnv := (winEnd - winStart) / hop
	if nEnv < 400 {
		return 0, 0, 0
	}

	// Low-pass filtered energy emphasizes kick/percussion transients.
	alpha := 0.18 // ~250 Hz lowpass at 8kHz
	lp := 0.0
	env := make([]float64, nEnv)
	for i := 0; i < nEnv; i++ {
		off := winStart + i*hop
		sum := 0.0
		for j := 0; j < hop; j++ {
			x := float64(samples[off+j])
			lp += alpha * (x - lp)
			sum += lp * lp
		}
		env[i] = math.Sqrt(sum / float64(hop))
	}

	// Half-wave rectified first difference (onset strength)
	onset := make([]float64, nEnv)
	meanOnset := 0.0
	for i := 1; i < nEnv; i++ {
		d := env[i] - env[i-1]
		if d > 0 {
			onset[i] = d
			meanOnset += d
		}
	}
	meanOnset /= float64(nEnv)
	for i := range onset {
		onset[i] -= meanOnset
		if onset[i] < 0 {
			onset[i] = 0
		}
	}

	// Autocorrelation across BPM 65..180 (lags in 10ms steps: 33..92)
	const envRate = 100.0
	minLag := int(math.Floor(envRate * 60.0 / 180.0)) // 33
	maxLag := int(math.Ceil(envRate * 60.0 / 65.0))   // 93
	if maxLag >= nEnv/2 {
		return 0, 0, 0
	}

	lagCount := maxLag - minLag + 1
	scores := make([]float64, lagCount)
	rawScores := make([]float64, lagCount)
	bestIdx := 0
	bestWeighted := -1.0

	for k := 0; k < lagCount; k++ {
		lag := minLag + k
		corr := 0.0
		limit := nEnv - lag
		for i := 0; i < limit; i++ {
			corr += onset[i] * onset[i+lag]
		}
		corr /= float64(limit)
		rawScores[k] = corr

		// Subtle perceptual octave prior favoring 85..155 BPM (prevents 65 BPM half-tempo traps)
		bpm := envRate * 60.0 / float64(lag)
		prior := 1.0
		if bpm >= 85 && bpm <= 155 {
			prior = 1.12
		}
		weighted := corr * prior
		scores[k] = weighted
		if weighted > bestWeighted {
			bestWeighted = weighted
			bestIdx = k
		}
	}

	if bestWeighted <= 1e-9 {
		return 0, 0, 0
	}

	// Parabolic interpolation around best lag for sub-10ms BPM accuracy
	bestLag := float64(minLag + bestIdx)
	if bestIdx > 0 && bestIdx < lagCount-1 {
		y0 := rawScores[bestIdx-1]
		y1 := rawScores[bestIdx]
		y2 := rawScores[bestIdx+1]
		denom := (y0 - 2*y1 + y2)
		if math.Abs(denom) > 1e-12 {
			delta := clampFloat(0.5*(y0-y2)/denom, -0.5, 0.5)
			bestLag += delta
		}
	}

	bpm := envRate * 60.0 / bestLag
	bpm = math.Round(bpm*10.0) / 10.0

	// Confidence = ratio of peak correlation over median background correlation
	sorted := make([]float64, len(rawScores))
	copy(sorted, rawScores)
	sort.Float64s(sorted)
	median := sorted[len(sorted)/2]
	peakRaw := rawScores[bestIdx]
	conf := 0.0
	if peakRaw > 1e-9 {
		ratio := (peakRaw - median) / peakRaw
		conf = clampFloat(ratio*1.25, 0.0, 1.0)
	}
	conf = math.Round(conf*100.0) / 100.0

	// Beat phase offset inside one beat interval [0, beatMs)
	periodSteps := int(math.Round(bestLag))
	if periodSteps < 1 {
		return bpm, conf, 0
	}
	bestPhaseStep := 0
	bestPhaseSum := -1.0
	for p := 0; p < periodSteps; p++ {
		s := 0.0
		for i := p; i < nEnv; i += periodSteps {
			s += onset[i]
		}
		if s > bestPhaseSum {
			bestPhaseSum = s
			bestPhaseStep = p
		}
	}
	winStartMs := int64(float64(winStart) * 1000.0 / float64(sampleRate))
	beatPeriodMs := int64(math.Round(60000.0 / bpm))
	if beatPeriodMs <= 0 {
		return bpm, conf, 0
	}
	phaseMs := (winStartMs + int64(bestPhaseStep*10)) % beatPeriodMs
	return bpm, conf, phaseMs
}

// Temperley (1999) major/minor key profiles (higher accuracy than classic Krumhansl-Schmuckler).
var (
	temperleyMajor = [12]float64{5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0}
	temperleyMinor = [12]float64{5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 1.5, 4.0}
	// Pitch class index 0=C .. 11=B -> Camelot Wheel notation.
	camelotMajor = [12]string{"8B", "3B", "10B", "5B", "12B", "7B", "2B", "9B", "4B", "11B", "6B", "1B"}
	camelotMinor = [12]string{"5A", "12A", "7A", "2A", "9A", "4A", "11A", "6A", "1A", "8A", "3A", "10A"}
)

// estimateCamelotKey extracts a 12-bin chromagram across octaves C3..B5 (130.8..987.8 Hz)
// via Hann-windowed Goertzel resonators, correlates against all 24 Temperley major/minor
// key profiles, and maps the winning key to Camelot Wheel notation (e.g. "8A", "9B").
func estimateCamelotKey(samples []float32, sampleRate, startIdx, endIdx int) string {
	if endIdx > len(samples) {
		endIdx = len(samples)
	}
	if startIdx < 0 {
		startIdx = 0
	}
	span := endIdx - startIdx
	if span < sampleRate*4 {
		return ""
	}
	maxSpan := sampleRate * 45
	if span > maxSpan {
		startIdx += (span - maxSpan) / 2
		endIdx = startIdx + maxSpan
	}

	const winSize = 2048
	if endIdx-startIdx < winSize {
		return ""
	}
	hop := sampleRate / 2 // 2 windows/sec keeps CPU cost tiny (~90 frames for 45s)
	if hop < winSize/2 {
		hop = winSize / 2
	}

	// Precompute Hann window and Goertzel coefficients for MIDI 48 (C3) .. 83 (B5).
	hann := make([]float64, winSize)
	for n := 0; n < winSize; n++ {
		hann[n] = 0.5 * (1.0 - math.Cos(2.0*math.Pi*float64(n)/float64(winSize-1)))
	}
	const minMidi = 48
	const numNotes = 36
	var coeffs [numNotes]float64
	var nyquist = float64(sampleRate) * 0.48
	for m := 0; m < numNotes; m++ {
		freq := 440.0 * math.Pow(2.0, float64(minMidi+m-69)/12.0)
		if freq >= nyquist {
			continue
		}
		omega := 2.0 * math.Pi * freq / float64(sampleRate)
		coeffs[m] = 2.0 * math.Cos(omega)
	}

	var chroma [12]float64
	frames := 0
	for off := startIdx; off+winSize <= endIdx; off += hop {
		for m := 0; m < numNotes; m++ {
			c := coeffs[m]
			if c == 0 {
				continue
			}
			var s1, s2 float64
			for n := 0; n < winSize; n++ {
				s0 := float64(samples[off+n])*hann[n] + c*s1 - s2
				s2 = s1
				s1 = s0
			}
			power := s1*s1 + s2*s2 - c*s1*s2
			if power > 0 {
				chroma[(minMidi+m)%12] += math.Sqrt(power)
			}
		}
		frames++
	}
	if frames == 0 {
		return ""
	}
	total := 0.0
	for i := 0; i < 12; i++ {
		total += chroma[i]
	}
	if total < 1e-6 {
		return ""
	}

	bestCorr := -2.0
	bestKey := ""
	for root := 0; root < 12; root++ {
		var rotated [12]float64
		for i := 0; i < 12; i++ {
			rotated[i] = chroma[(root+i)%12]
		}
		if r := pearsonCorr12(rotated, temperleyMajor); r > bestCorr {
			bestCorr = r
			bestKey = camelotMajor[root]
		}
		if r := pearsonCorr12(rotated, temperleyMinor); r > bestCorr {
			bestCorr = r
			bestKey = camelotMinor[root]
		}
	}
	if bestCorr < 0.35 {
		return ""
	}
	return bestKey
}

func pearsonCorr12(a, b [12]float64) float64 {
	var sumA, sumB float64
	for i := 0; i < 12; i++ {
		sumA += a[i]
		sumB += b[i]
	}
	meanA := sumA / 12.0
	meanB := sumB / 12.0
	var num, denA, denB float64
	for i := 0; i < 12; i++ {
		da := a[i] - meanA
		db := b[i] - meanB
		num += da * db
		denA += da * da
		denB += db * db
	}
	den := math.Sqrt(denA * denB)
	if den < 1e-12 {
		return 0
	}
	return num / den
}

func buildEnergyProfile(rms []float64, peak float64, buckets int) string {
	if len(rms) == 0 || peak <= 0 || buckets <= 0 {
		return ""
	}
	out := make([]string, buckets)
	for b := 0; b < buckets; b++ {
		lo := b * len(rms) / buckets
		hi := (b + 1) * len(rms) / buckets
		if hi <= lo {
			hi = min(len(rms), lo+1)
		}
		sum := 0.0
		for i := lo; i < hi; i++ {
			sum += rms[i]
		}
		norm := clampFloat((sum/float64(hi-lo))/peak, 0.0, 1.0)
		out[b] = strconv.Itoa(int(math.Round(norm * 100.0)))
	}
	return strings.Join(out, ",")
}

func clampFloat(v, lo, hi float64) float64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// GetTrackAudioFeatures loads cached Automix features from SQLite.
func GetTrackAudioFeatures(trackID string) (TrackAudioFeatures, bool) {
	if DB == nil || trackID == "" {
		return TrackAudioFeatures{}, false
	}
	var f TrackAudioFeatures
	var key, profile sql.NullString
	err := DB.QueryRow(`
		SELECT track_id, duration_ms, bpm, bpm_confidence, beat_phase_ms,
		       intro_cue_ms, outro_cue_ms, silence_lead_ms, silence_tail_ms,
		       energy_avg, energy_tail, camelot_key, loudness_lufs, energy_profile,
		       analyzer_ver, analyzed_at
		FROM track_audio_features
		WHERE track_id = ?`, trackID).Scan(
		&f.TrackID, &f.DurationMs, &f.BPM, &f.BPMConfidence, &f.BeatPhaseMs,
		&f.IntroCueMs, &f.OutroCueMs, &f.SilenceLeadMs, &f.SilenceTailMs,
		&f.EnergyAvg, &f.EnergyTail, &key, &f.LoudnessLUFS, &profile,
		&f.AnalyzerVer, &f.AnalyzedAt,
	)
	if err != nil {
		return TrackAudioFeatures{}, false
	}
	f.CamelotKey = key.String
	f.EnergyProfile = profile.String
	return f, true
}

// SaveTrackAudioFeatures upserts computed Automix DSP features into SQLite.
func SaveTrackAudioFeatures(f TrackAudioFeatures) error {
	if DB == nil || f.TrackID == "" {
		return fmt.Errorf("db unavailable or empty track_id")
	}
	_, err := DB.Exec(`
		INSERT INTO track_audio_features (
			track_id, duration_ms, bpm, bpm_confidence, beat_phase_ms,
			intro_cue_ms, outro_cue_ms, silence_lead_ms, silence_tail_ms,
			energy_avg, energy_tail, camelot_key, loudness_lufs, energy_profile,
			analyzer_ver, analyzed_at
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(track_id) DO UPDATE SET
			duration_ms = excluded.duration_ms,
			bpm = excluded.bpm,
			bpm_confidence = excluded.bpm_confidence,
			beat_phase_ms = excluded.beat_phase_ms,
			intro_cue_ms = excluded.intro_cue_ms,
			outro_cue_ms = excluded.outro_cue_ms,
			silence_lead_ms = excluded.silence_lead_ms,
			silence_tail_ms = excluded.silence_tail_ms,
			energy_avg = excluded.energy_avg,
			energy_tail = excluded.energy_tail,
			camelot_key = excluded.camelot_key,
			loudness_lufs = excluded.loudness_lufs,
			energy_profile = excluded.energy_profile,
			analyzer_ver = excluded.analyzer_ver,
			analyzed_at = excluded.analyzed_at`,
		f.TrackID, f.DurationMs, f.BPM, f.BPMConfidence, f.BeatPhaseMs,
		f.IntroCueMs, f.OutroCueMs, f.SilenceLeadMs, f.SilenceTailMs,
		f.EnergyAvg, f.EnergyTail, f.CamelotKey, f.LoudnessLUFS, f.EnergyProfile,
		f.AnalyzerVer, f.AnalyzedAt,
	)
	return err
}

func locateLocalOrCachedAudioFile(trackID string) string {
	if !isValidMediaID(trackID) {
		return ""
	}
	if DB != nil {
		var fp string
		_ = DB.QueryRow("SELECT file_path FROM music_tracks WHERE id = ? OR yt_dlp_id = ? LIMIT 1", trackID, trackID).Scan(&fp)
		if fp != "" {
			if st, err := os.Stat(fp); err == nil && !st.IsDir() {
				return fp
			}
		}
	}
	if cachePath, err := safeCacheFilePath(getCacheDir(), trackID); err == nil {
		if _, usable := cachedStreamFileUsable(cachePath); usable {
			return cachePath
		}
	}
	return ""
}

// HandleGetTrackAnalysis serves GET /api/v1/music/analysis/{id}.
func HandleGetTrackAnalysis(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		id = strings.TrimSpace(r.URL.Query().Get("id"))
	}
	if !isValidMediaID(id) {
		http.Error(w, `{"error":"invalid track id"}`, http.StatusBadRequest)
		return
	}

	if feat, ok := GetTrackAudioFeatures(id); ok {
		_ = json.NewEncoder(w).Encode(feat)
		return
	}

	if fp := locateLocalOrCachedAudioFile(id); fp != "" {
		EnqueueTrackAnalysis(id, fp)
		w.WriteHeader(http.StatusAccepted)
		_ = json.NewEncoder(w).Encode(map[string]any{"track_id": id, "status": "queued"})
		return
	}

	http.Error(w, `{"error":"analysis not available"}`, http.StatusNotFound)
}

// HandleBatchTrackAnalysis serves POST /api/v1/music/analysis/batch with up to 5 IDs.
func HandleBatchTrackAnalysis(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusOK)
		return
	}

	var req struct {
		IDs []string `json:"ids"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, `{"error":"invalid json"}`, http.StatusBadRequest)
		return
	}
	if len(req.IDs) > 5 {
		req.IDs = req.IDs[:5]
	}

	features := make(map[string]TrackAudioFeatures)
	queued := make([]string, 0)
	for _, rawID := range req.IDs {
		id := strings.TrimSpace(rawID)
		if !isValidMediaID(id) {
			continue
		}
		if feat, ok := GetTrackAudioFeatures(id); ok {
			features[id] = feat
			continue
		}
		if fp := locateLocalOrCachedAudioFile(id); fp != "" {
			EnqueueTrackAnalysis(id, fp)
			queued = append(queued, id)
		}
	}

	_ = json.NewEncoder(w).Encode(map[string]any{
		"features": features,
		"queued":   queued,
	})
}
