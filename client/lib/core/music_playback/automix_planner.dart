import 'dart:math' as math;
import 'playback_models.dart';

/// Compact server-analyzed audio features (~250 bytes JSON) fetched per track
/// for Hybrid Smart Automix (Mixxx + YumaPlayer + pyCrossfade + Temperley key).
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

/// Instantaneous 3-band DJ Isolator EQ attenuation (in dB) for one deck.
class DjIsolatorState {
  final double lowDb;
  final double midDb;
  final double highDb;

  const DjIsolatorState({
    this.lowDb = 0.0,
    this.midDb = 0.0,
    this.highDb = 0.0,
  });

  static const zero = DjIsolatorState();
}

/// Psychoacoustic DJ mixer curves modeled after Mixxx equal-power crossfades,
/// Linkwitz-Riley 3-band isolator swaps, and logarithmic filter sweeps.
class AutomixCurves {
  const AutomixCurves._();

  /// Smooth raised-cosine S-curve mapping `t in [0, 1] -> [0, 1]` with zero
  /// derivative at both endpoints for click-free automation.
  static double raisedCosineSCurve(double t) {
    final c = t.clamp(0.0, 1.0);
    return 0.5 - 0.5 * math.cos(c * math.pi);
  }

  /// Constant-power crossfade gains satisfying `gOut^2 + gIn^2 = 1.0` so
  /// perceived acoustic energy stays flat with zero dip at `t = 0.5`.
  static ({double gainOut, double gainIn}) equalPowerGains(
    double t, {
    bool sCurve = true,
  }) {
    final u = sCurve ? raisedCosineSCurve(t) : t.clamp(0.0, 1.0);
    final angle = u * (math.pi / 2.0);
    return (
      gainOut: math.cos(angle),
      gainIn: math.sin(angle),
    );
  }

  /// Continuous logistic sigmoid normalized to exactly `[0, 1]` on `t in [0, 1]`.
  static double _normalizedSigmoid(double t, {double center = 0.5, double k = 14.0}) {
    double raw(double x) => 1.0 / (1.0 + math.exp(-k * (x - center)));
    final y0 = raw(0.0);
    final y1 = raw(1.0);
    return ((raw(t.clamp(0.0, 1.0)) - y0) / (y1 - y0)).clamp(0.0, 1.0);
  }

  /// Continuous 3-band DJ EQ Isolator curves:
  /// - **Low (`<= 250 Hz`)**: steep sigmoid swap centered at `t = 0.50` (`-26 dB..0 dB`)
  ///   so two kick drums never clash or cancel phase.
  /// - **Mid (`250–3200 Hz`)**: gentle Gaussian pocket dip (`-3.8 dB` peak at `t = 0.50`)
  ///   leaving clarity for overlapping vocals and snares.
  /// - **High (`3.2–20 kHz`)**: incoming air opens over `t in [0, 0.45]`; outgoing
  ///   rolls off highs gently over `t in [0.62, 1.0]`.
  static ({DjIsolatorState outgoing, DjIsolatorState incoming}) isolatorSwap(
    double t, {
    double maxLowCutDb = 26.0,
    double midDipDb = 3.8,
    double highSweepDb = 9.0,
  }) {
    final u = t.clamp(0.0, 1.0);
    final sig = _normalizedSigmoid(u, center: 0.50, k: 14.0);

    final outLowDb = -maxLowCutDb * sig;
    final inLowDb = -maxLowCutDb * (1.0 - sig);

    final midBell = math.exp(-math.pow((u - 0.50) / 0.22, 2));
    final pocketDb = -midDipDb * midBell;

    final inHighProgress = (u / 0.45).clamp(0.0, 1.0);
    final inHighDb = -highSweepDb * (1.0 - raisedCosineSCurve(inHighProgress));

    final outHighProgress = ((u - 0.62) / 0.38).clamp(0.0, 1.0);
    final outHighDb = -(highSweepDb * 0.85) * raisedCosineSCurve(outHighProgress);

    return (
      outgoing: DjIsolatorState(
        lowDb: outLowDb,
        midDb: pocketDb,
        highDb: outHighDb,
      ),
      incoming: DjIsolatorState(
        lowDb: inLowDb,
        midDb: pocketDb * 0.8,
        highDb: inHighDb,
      ),
    );
  }

  /// Logarithmic high-pass sweep for outgoing deck on Desktop `mpv` (`40 -> 680 Hz`).
  static int outgoingHighPassHz(double t) {
    final s = raisedCosineSCurve(t);
    const f0 = 40.0;
    const f1 = 680.0;
    return (f0 * math.pow(f1 / f0, s)).round().clamp(40, 720);
  }

  /// Logarithmic high-pass opening for incoming deck on Desktop `mpv` (`420 -> 28 Hz`).
  static int incomingHighPassHz(double t) {
    final openProgress = (t / 0.52).clamp(0.0, 1.0);
    final s = raisedCosineSCurve(openProgress);
    const f0 = 420.0;
    const f1 = 28.0;
    return (f0 * math.pow(f1 / f0, s)).round().clamp(28, 460);
  }

  /// Harmonic compatibility score on the Camelot Wheel (`1A..12A`, `1B..12B`).
  static ({double score, String label}) camelotCompatibility(String keyA, String keyB) {
    final a = _parseCamelot(keyA);
    final b = _parseCamelot(keyB);
    if (a == null || b == null) return (score: 0.7, label: '');
    if (a.num == b.num && a.letter == b.letter) {
      return (score: 1.0, label: 'Key Match');
    }
    final dist = _circularDist(a.num, b.num, 12);
    if (a.num == b.num && a.letter != b.letter) {
      return (score: 0.92, label: 'Relative Key');
    }
    if (dist == 1 && a.letter == b.letter) {
      return (score: 0.90, label: 'Harmonic');
    }
    if (dist == 2 && a.letter == b.letter) {
      return (score: 0.65, label: 'Energy Shift');
    }
    return (score: 0.30, label: 'Filter Swap');
  }

  static ({int num, String letter})? _parseCamelot(String raw) {
    final m = RegExp(r'^(1[0-2]|[1-9])([ABab])$').firstMatch(raw.trim());
    if (m == null) return null;
    return (num: int.parse(m.group(1)!), letter: m.group(2)!.toUpperCase());
  }

  static int _circularDist(int a, int b, int mod) {
    final d = (a - b).abs();
    return math.min(d, mod - d);
  }
}

/// Concrete execution plan for a dual-deck Automix / Crossfade transition.
class AutomixPlan {
  final int triggerRemainingMs;
  final int incomingStartMs;
  final int blendDurationMs;
  final bool useTempoMatch;
  final double incomingStartSpeed;
  final double outgoingEndSpeed;
  final double incomingGainFactor;
  final bool useBassSwap;
  final double harmonicScore;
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
    this.harmonicScore = 0.7,
    this.label = 'Automix',
  });

  /// Returns a copy whose [blendDurationMs] is safely clamped to the actual
  /// remaining time on the outgoing track so late triggers blend smoothly
  /// instead of letting the outgoing track hit EOF mid-fade.
  AutomixPlan clampedToRemainingMs(int remainingMs) {
    final clamped =
        AutomixPlanner.clampBlendForRemainingMs(blendDurationMs, remainingMs);
    if (clamped == blendDurationMs) return this;
    final allowTempo = clamped >= 1500 && useTempoMatch;
    return AutomixPlan(
      triggerRemainingMs: triggerRemainingMs,
      incomingStartMs: incomingStartMs,
      blendDurationMs: clamped,
      useTempoMatch: allowTempo,
      incomingStartSpeed: allowTempo ? incomingStartSpeed : 1.0,
      outgoingEndSpeed: allowTempo ? outgoingEndSpeed : 1.0,
      incomingGainFactor: incomingGainFactor,
      useBassSwap: clamped >= 500 ? useBassSwap : false,
      harmonicScore: harmonicScore,
      label: label,
    );
  }
}

/// Pure-Dart Smart Automix planner combining Mixxx equal-power + isolator math,
/// geometric-mean BPM beatmatching, Temperley Camelot harmony, and LUFS matching.
class AutomixPlanner {
  static const double minBpmConfidence = 0.55;
  static const double maxTempoDeltaRatio = 0.08; // +-8% safe tempo stretch gate
  static const int lateTriggerSafetyMarginMs = 250;
  static const int minLateBlendMs = 500;

  /// Clamps a planned crossfade duration to `min(plannedBlendMs, remainingMs - 250)`
  /// with a `>= 500ms` floor whenever remaining time permits (and graceful short-fade
  /// or 0ms gapless fallback when `< 500ms` remains).
  static int clampBlendForRemainingMs(int plannedBlendMs, int remainingMs) {
    if (plannedBlendMs <= 0 || remainingMs <= 0) return 0;
    final availableMs = remainingMs - lateTriggerSafetyMarginMs;
    if (availableMs < minLateBlendMs) {
      return availableMs >= lateTriggerSafetyMarginMs ? availableMs : 0;
    }
    return math.min(plannedBlendMs, availableMs);
  }

  static AutomixPlan build({
    TrackAudioFeatures? outgoing,
    TrackAudioFeatures? incoming,
    required int outgoingDurationMs,
    required int userDurationSec,
    required PlaybackTransitionMode mode,
    int? remainingMs,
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
    final harmony = AutomixCurves.camelotCompatibility(
      outgoing?.camelotKey ?? '',
      incoming?.camelotKey ?? '',
    );
    String label = isAutomix ? 'Automix DJ · Bass-Swap' : 'Equal-Power Crossfade';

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
        // Meet at geometric mean BPM so neither deck bends more than half the tempo gap.
        final meetBpm = math.sqrt(outgoing.bpm * effectiveInBpm);
        inStartSpeed = (outgoing.bpm / effectiveInBpm).clamp(0.92, 1.08);
        outEndSpeed = (meetBpm / outgoing.bpm).clamp(0.96, 1.04);

        // Quantize blend length to musical phrases (4 / 8 / 16 beats).
        // Harmonic matches get fuller blends; key clashes tighten to avoid dissonance.
        final beatMs = 60000.0 / outgoing.bpm;
        final beats = (baseBlendMs / beatMs).round();
        int quantizedBeats = beats >= 12 ? 16 : (beats >= 6 ? 8 : 4);
        if (harmony.score <= 0.35 && quantizedBeats > 8) {
          quantizedBeats = 8;
        }
        blendMs = (quantizedBeats * beatMs).round().clamp(3500, 11000);

        final keySuffix = (outgoing.camelotKey.isNotEmpty && incoming.camelotKey.isNotEmpty)
            ? ' · ${outgoing.camelotKey}->${incoming.camelotKey}${harmony.label.isNotEmpty ? ' (${harmony.label})' : ''}'
            : '';
        label = 'BPM ${outgoing.bpm.round()}->${incoming.bpm.round()}$keySuffix';
      }
    } else if (isAutomix &&
        outgoing != null &&
        incoming != null &&
        outgoing.camelotKey.isNotEmpty &&
        incoming.camelotKey.isNotEmpty) {
      label = '${outgoing.camelotKey}->${incoming.camelotKey} · ${harmony.label}';
      if (harmony.score <= 0.35 && blendMs > 5500) {
        blendMs = 5500;
      }
    }

    final incomingStartMs = _safeLeadTrimMs(
      incoming,
      isAutomix: isAutomix,
      useTempoMatch: useTempoMatch,
    );

    // Bidirectional LUFS loudness compensation (guarded <= +1.5 dB / >= -4.0 dB).
    double incomingGainFactor = 1.0;
    if (isAutomix && outgoing != null && incoming != null) {
      if (outgoing.loudnessLufs < 0 && incoming.loudnessLufs < 0) {
        final lufsDiff = incoming.loudnessLufs - outgoing.loudnessLufs;
        if (lufsDiff > 0.8) {
          final attenDb = -(lufsDiff - 0.8).clamp(0.0, 4.0);
          incomingGainFactor = math.pow(10.0, attenDb / 20.0).toDouble().clamp(0.63, 1.0);
        } else if (lufsDiff < -2.0) {
          final boostDb = (-lufsDiff - 2.0).clamp(0.0, 1.5);
          incomingGainFactor = math.pow(10.0, boostDb / 20.0).toDouble().clamp(1.0, 1.19);
        }
      }
    }

    final tailTrimMs = _safeTailTrimMs(outgoing, outgoingDurationMs);
    int energyCliffLeadMs = 0;
    if (isAutomix && outgoing != null && outgoingDurationMs > 30000 && outgoing.outroCueMs > 0) {
      final cliffRemaining = outgoingDurationMs - outgoing.outroCueMs;
      if (cliffRemaining > tailTrimMs && cliffRemaining <= 16000) {
        energyCliffLeadMs = ((cliffRemaining - tailTrimMs) * 0.55).round().clamp(0, 4500);
      }
    } else if (isAutomix && outgoing == null && outgoingDurationMs > 60000) {
      // Un-analyzed streamed tracks (e.g. fresh YouTube streams before server
      // ffmpeg DSP finishes) frequently end with a quiet 2-4s fadeout; start
      // ~1.8s earlier so AutoMix overlaps actual music instead of dead air.
      energyCliffLeadMs = 1800;
    } else if (isAutomix && outgoingDurationMs > 45000) {
      energyCliffLeadMs = 800;
    }

    final triggerRemainingMs = (blendMs + tailTrimMs + energyCliffLeadMs)
        .clamp(blendMs, (outgoingDurationMs * 0.35).round().clamp(blendMs, 24000));

    final plan = AutomixPlan(
      triggerRemainingMs: triggerRemainingMs,
      incomingStartMs: incomingStartMs,
      blendDurationMs: blendMs,
      useTempoMatch: useTempoMatch,
      incomingStartSpeed: inStartSpeed,
      outgoingEndSpeed: outEndSpeed,
      incomingGainFactor: incomingGainFactor,
      useBassSwap: isAutomix,
      harmonicScore: harmony.score,
      label: label,
    );

    if (remainingMs != null) {
      return plan.clampedToRemainingMs(remainingMs);
    }
    return plan;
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
    if (isAutomix &&
        feat.introCueMs > feat.silenceLeadMs &&
        feat.introCueMs <= 15000) {
      startMs = (feat.introCueMs - 150).clamp(0, 12000);
    } else if (feat.silenceLeadMs > 350) {
      startMs = (feat.silenceLeadMs - 150).clamp(0, 12000);
    }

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
