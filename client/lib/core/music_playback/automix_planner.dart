import 'dart:math' as math;
import 'playback_models.dart';

/// Compact server-analyzed audio features (~250 bytes JSON) fetched per track
/// for Hybrid Smart Automix (YumaPlayer + BitChord + pyCrossfade design).
class TrackAudioFeatures {
  final String trackId;
  final int durationMs;
  final double bpm;
  final double bpmConfidence;
  final int beatPhaseMs;
  final int introCueMs;
  final int outroCueMs;
  final int silenceLeadMs;
  final int silenceTailMs;
  final double energyAvg;
  final double energyTail;
  final String camelotKey;
  final double loudnessLufs;

  const TrackAudioFeatures({
    required this.trackId,
    this.durationMs = 0,
    this.bpm = 0.0,
    this.bpmConfidence = 0.0,
    this.beatPhaseMs = 0,
    this.introCueMs = 0,
    this.outroCueMs = 0,
    this.silenceLeadMs = 0,
    this.silenceTailMs = 0,
    this.energyAvg = 0.5,
    this.energyTail = 0.5,
    this.camelotKey = '',
    this.loudnessLufs = -14.0,
  });

  factory TrackAudioFeatures.fromJson(Map<String, dynamic> json) {
    return TrackAudioFeatures(
      trackId: json['track_id']?.toString() ?? '',
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      bpm: (json['bpm'] as num?)?.toDouble() ?? 0.0,
      bpmConfidence: (json['bpm_confidence'] as num?)?.toDouble() ?? 0.0,
      beatPhaseMs: (json['beat_phase_ms'] as num?)?.toInt() ?? 0,
      introCueMs: (json['intro_cue_ms'] as num?)?.toInt() ?? 0,
      outroCueMs: (json['outro_cue_ms'] as num?)?.toInt() ?? 0,
      silenceLeadMs: (json['silence_lead_ms'] as num?)?.toInt() ?? 0,
      silenceTailMs: (json['silence_tail_ms'] as num?)?.toInt() ?? 0,
      energyAvg: (json['energy_avg'] as num?)?.toDouble() ?? 0.5,
      energyTail: (json['energy_tail'] as num?)?.toDouble() ?? 0.5,
      camelotKey: json['camelot_key']?.toString() ?? '',
      loudnessLufs: (json['loudness_lufs'] as num?)?.toDouble() ?? -14.0,
    );
  }
}

/// Concrete execution plan for a dual-deck Automix / Crossfade transition.
class AutomixPlan {
  /// Trigger the transition when `outgoingDuration - outgoingPos <= triggerRemainingMs`.
  final int triggerRemainingMs;

  /// Position to seek the incoming deck before playback (skips dead lead silence).
  final int incomingStartMs;

  /// Overlap duration in milliseconds.
  final int blendDurationMs;

  /// True only when both tracks have confident, compatible BPMs (<= 8% delta,
  /// including 2:1 half/double-time). Prevents pitch/tempo artifacts on ballads
  /// and live/free-tempo Greek songs.
  final bool useTempoMatch;

  /// Initial playback speed for incoming deck (`0.92..1.08`), eased to `1.0`.
  final double incomingStartSpeed;

  /// Target end speed for outgoing deck (`0.96..1.04`), eased from `1.0`.
  final double outgoingEndSpeed;

  /// Linear gain factor (`0.70..1.0`) applied to incoming track during the blend
  /// to avoid loud masters overpowering quieter tracks, eased cleanly to `1.0`.
  final double incomingGainFactor;

  /// Enables complementary 3-stage bass swap in the `0.45..0.55` crossover window.
  final bool useBassSwap;

  /// Optional short badge label for the player UI (e.g. `BPM 122→125 · Sync`).
  final String label;

  const AutomixPlan({
    required this.triggerRemainingMs,
    required this.incomingStartMs,
    required this.blendDurationMs,
    required this.useTempoMatch,
    this.incomingStartSpeed = 1.0,
    this.outgoingEndSpeed = 1.0,
    this.incomingGainFactor = 1.0,
    this.useBassSwap = true,
    this.label = 'Automix',
  });
}

/// Pure-Dart Smart Automix planner combining:
/// - YumaPlayer intro/outro energy-cliff cues & complementary bass-swap
/// - BitChord BPM/tempo compatibility gate (`<= 8%` incl. half/double-time)
/// - pyCrossfade quantized beat durations & silence skipping
class AutomixPlanner {
  static const double minBpmConfidence = 0.55;
  static const double maxTempoDeltaRatio = 0.08; // ±8% safe tempo stretch gate

  static AutomixPlan build({
    TrackAudioFeatures? outgoing,
    TrackAudioFeatures? incoming,
    required int outgoingDurationMs,
    required int userDurationSec,
    required PlaybackTransitionMode mode,
  }) {
    final baseBlendMs = (userDurationSec.clamp(0, 15)) * 1000;
    if (mode == PlaybackTransitionMode.gapless || baseBlendMs <= 0) {
      final leadTrim = _safeLeadTrimMs(incoming, isAutomix: false, useTempoMatch: false);
      return AutomixPlan(
        triggerRemainingMs: _safeTailTrimMs(outgoing, outgoingDurationMs) + 150,
        incomingStartMs: leadTrim,
        blendDurationMs: 0,
        useTempoMatch: false,
        incomingGainFactor: 1.0,
        useBassSwap: false,
        label: 'Gapless',
      );
    }

    final isAutomix = mode == PlaybackTransitionMode.automix;
    int blendMs = baseBlendMs;
    bool useTempoMatch = false;
    double inStartSpeed = 1.0;
    double outEndSpeed = 1.0;
    String label = isAutomix ? 'Smooth Automix' : 'Smooth Crossfade';

    // Check BPM compatibility gate (including 0.5x / 2.0x half/double-time).
    if (isAutomix &&
        outgoing != null &&
        incoming != null &&
        outgoing.bpm >= 60 &&
        incoming.bpm >= 60 &&
        outgoing.bpmConfidence >= minBpmConfidence &&
        incoming.bpmConfidence >= minBpmConfidence) {
      final effectiveInBpm = _matchOctaveBpm(outgoing.bpm, incoming.bpm);
      final ratio = outgoing.bpm / effectiveInBpm;
      final delta = (ratio - 1.0).abs();

      if (delta <= maxTempoDeltaRatio) {
        useTempoMatch = true;
        // Meet halfway at the crossover, then ease incoming smoothly back to 1.0.
        final midBpm = (outgoing.bpm + effectiveInBpm) / 2.0;
        inStartSpeed = (outgoing.bpm / effectiveInBpm).clamp(0.92, 1.08);
        outEndSpeed = (midBpm / outgoing.bpm).clamp(0.96, 1.04);

        // Quantize blend length to nearest 8 or 16 beats (4s..10s) for musical phrasing.
        final beatMs = 60000.0 / outgoing.bpm;
        final beats = (baseBlendMs / beatMs).round();
        final quantizedBeats = beats >= 12 ? 16 : (beats >= 6 ? 8 : 4);
        blendMs = (quantizedBeats * beatMs).round().clamp(3500, 10500);

        final keySuffix = (outgoing.camelotKey.isNotEmpty && incoming.camelotKey.isNotEmpty)
            ? ' · ${outgoing.camelotKey}→${incoming.camelotKey}'
            : '';
        label = 'BPM ${outgoing.bpm.round()}→${incoming.bpm.round()}$keySuffix';
      }
    }

    // Incoming start cue: skip dead lead silence cleanly, prefer clean intro cue,
    // and optionally align to beat phase when tempo-matching.
    final incomingStartMs = _safeLeadTrimMs(
      incoming,
      isAutomix: isAutomix,
      useTempoMatch: useTempoMatch,
    );

    // Gentle loudness attenuation so a much louder incoming master never blasts over outgoing.
    double incomingGainFactor = 1.0;
    if (isAutomix && outgoing != null && incoming != null) {
      final lufsDiff = incoming.loudnessLufs - outgoing.loudnessLufs;
      if (lufsDiff > 1.0 && outgoing.loudnessLufs < 0 && incoming.loudnessLufs < 0) {
        final attenDb = -(lufsDiff - 1.0).clamp(0.0, 3.1);
        incomingGainFactor = math.pow(10.0, attenDb / 20.0).toDouble().clamp(0.70, 1.0);
      }
    }

    // Outgoing trigger: combine tail silence + energy-cliff outro cue (YumaPlayer style).
    final tailTrimMs = _safeTailTrimMs(outgoing, outgoingDurationMs);
    int energyCliffLeadMs = 0;
    if (isAutomix && outgoing != null && outgoingDurationMs > 30000 && outgoing.outroCueMs > 0) {
      final cliffRemaining = outgoingDurationMs - outgoing.outroCueMs;
      if (cliffRemaining > tailTrimMs && cliffRemaining <= 16000) {
        energyCliffLeadMs = ((cliffRemaining - tailTrimMs) * 0.55).round().clamp(0, 4500);
      }
    } else if (isAutomix && outgoingDurationMs > 45000) {
      energyCliffLeadMs = 800; // gentle trailing-silence trim when unanalyzed
    }

    final triggerRemainingMs = (blendMs + tailTrimMs + energyCliffLeadMs)
        .clamp(blendMs, (outgoingDurationMs * 0.35).round().clamp(blendMs, 22000));

    return AutomixPlan(
      triggerRemainingMs: triggerRemainingMs,
      incomingStartMs: incomingStartMs,
      blendDurationMs: blendMs,
      useTempoMatch: useTempoMatch,
      incomingStartSpeed: inStartSpeed,
      outgoingEndSpeed: outEndSpeed,
      incomingGainFactor: incomingGainFactor,
      useBassSwap: isAutomix,
      label: label,
    );
  }

  static double _matchOctaveBpm(double refBpm, double candidateBpm) {
    final candidates = [candidateBpm, candidateBpm * 2.0, candidateBpm / 2.0];
    double best = candidateBpm;
    double bestErr = (candidateBpm - refBpm).abs();
    for (final c in candidates) {
      final err = (c - refBpm).abs();
      if (err < bestErr) {
        bestErr = err;
        best = c;
      }
    }
    return best;
  }

  static int _safeLeadTrimMs(
    TrackAudioFeatures? feat, {
    required bool isAutomix,
    required bool useTempoMatch,
  }) {
    if (feat == null) return 0;
    int startMs = 0;
    // Prefer intro cue when it sits cleanly past digital lead silence (<= 15s).
    if (isAutomix &&
        feat.introCueMs > feat.silenceLeadMs &&
        feat.introCueMs <= 15000) {
      startMs = (feat.introCueMs - 150).clamp(0, 12000);
    } else if (feat.silenceLeadMs > 350) {
      // Skip dead digital silence at start; leave ~150ms breathing room before first transient.
      startMs = (feat.silenceLeadMs - 150).clamp(0, 12000);
    }

    // Snap incoming start within ±0.5 beat of detected beat phase when tempo-matching.
    if (useTempoMatch && feat.bpm >= 60 && feat.beatPhaseMs > 0) {
      final beatMs = 60000.0 / feat.bpm;
      final phase = feat.beatPhaseMs % beatMs;
      final curPhase = startMs % beatMs;
      double diff = phase - curPhase;
      if (diff > beatMs / 2) diff -= beatMs;
      if (diff < -beatMs / 2) diff += beatMs;
      if (diff.abs() <= beatMs * 0.5) {
        final snapped = (startMs + diff).round();
        if (snapped >= 0 && snapped <= 12000) {
          startMs = snapped;
        }
      }
    }
    return startMs;
  }

  static int _safeTailTrimMs(TrackAudioFeatures? feat, int durationMs) {
    if (feat == null || durationMs <= 15000) return 0;
    if (feat.silenceTailMs > 300) {
      return (feat.silenceTailMs - 150).clamp(0, 10000);
    }
    return 0;
  }
}
