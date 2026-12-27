import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/automix_planner.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';

void main() {
  group('AutomixPlanner', () {
    test('enables beat-matched tempo ramp when BPMs are within 8%', () {
      const outTrack = TrackAudioFeatures(
        trackId: 'a',
        durationMs: 210000,
        bpm: 120.0,
        bpmConfidence: 0.85,
        outroCueMs: 199000,
        silenceTailMs: 1800,
      );
      const inTrack = TrackAudioFeatures(
        trackId: 'b',
        durationMs: 195000,
        bpm: 125.0,
        bpmConfidence: 0.80,
        silenceLeadMs: 1400,
      );

      final plan = AutomixPlanner.build(
        outgoing: outTrack,
        incoming: inTrack,
        outgoingDurationMs: 210000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.automix,
      );

      expect(plan.useTempoMatch, isTrue);
      expect(plan.useBassSwap, isTrue);
      expect(plan.incomingStartSpeed, closeTo(120.0 / 125.0, 0.005));
      expect(plan.incomingStartMs, 1250); // skips 1400ms dead silence minus 150ms buffer
      expect(plan.triggerRemainingMs, greaterThan(plan.blendDurationMs + 1500));
    });

    test('matches half/double-time BPM pairs cleanly (70 -> 140)', () {
      const outTrack = TrackAudioFeatures(
        trackId: 'a',
        durationMs: 200000,
        bpm: 70.0,
        bpmConfidence: 0.78,
      );
      const inTrack = TrackAudioFeatures(
        trackId: 'b',
        durationMs: 200000,
        bpm: 140.0,
        bpmConfidence: 0.82,
      );

      final plan = AutomixPlanner.build(
        outgoing: outTrack,
        incoming: inTrack,
        outgoingDurationMs: 200000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.automix,
      );

      expect(plan.useTempoMatch, isTrue);
      expect(plan.incomingStartSpeed, closeTo(1.0, 0.01));
    });

    test('disables tempo stretching for incompatible BPMs (ballad -> dance)', () {
      const ballad = TrackAudioFeatures(
        trackId: 'ballad',
        durationMs: 240000,
        bpm: 78.0,
        bpmConfidence: 0.75,
        silenceTailMs: 2500,
      );
      const dance = TrackAudioFeatures(
        trackId: 'dance',
        durationMs: 190000,
        bpm: 128.0,
        bpmConfidence: 0.90,
        silenceLeadMs: 800,
      );

      final plan = AutomixPlanner.build(
        outgoing: ballad,
        incoming: dance,
        outgoingDurationMs: 240000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.automix,
      );

      expect(plan.useTempoMatch, isFalse);
      expect(plan.incomingStartSpeed, 1.0);
      expect(plan.outgoingEndSpeed, 1.0);
      expect(plan.useBassSwap, isTrue);
      expect(plan.incomingStartMs, 650);
    });

    test('handles gapless mode with silence trimming only', () {
      const outTrack = TrackAudioFeatures(
        trackId: 'a',
        durationMs: 180000,
        silenceTailMs: 1200,
      );
      const inTrack = TrackAudioFeatures(
        trackId: 'b',
        durationMs: 180000,
        silenceLeadMs: 900,
      );

      final plan = AutomixPlanner.build(
        outgoing: outTrack,
        incoming: inTrack,
        outgoingDurationMs: 180000,
        userDurationSec: 0,
        mode: PlaybackTransitionMode.gapless,
      );

      expect(plan.blendDurationMs, 0);
      expect(plan.useTempoMatch, isFalse);
      expect(plan.useBassSwap, isFalse);
      expect(plan.incomingStartMs, 750);
    });

    test('uses introCueMs, beatPhaseMs snapping, and loudness gain matching', () {
      const outTrack = TrackAudioFeatures(
        trackId: 'quiet-out',
        durationMs: 210000,
        bpm: 120.0,
        bpmConfidence: 0.90,
        loudnessLufs: -16.0,
      );
      const inTrack = TrackAudioFeatures(
        trackId: 'loud-in',
        durationMs: 200000,
        bpm: 120.0,
        bpmConfidence: 0.90,
        silenceLeadMs: 400,
        introCueMs: 2200,
        beatPhaseMs: 100,
        loudnessLufs: -11.0,
      );

      final plan = AutomixPlanner.build(
        outgoing: outTrack,
        incoming: inTrack,
        outgoingDurationMs: 210000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.automix,
      );

      expect(plan.useTempoMatch, isTrue);
      // Intro cue (2200 - 150 = 2050) snaps cleanly to 120 BPM (500ms) + 100ms phase -> 2100ms
      expect(plan.incomingStartMs, 2100);
      // Loud incoming track attenuated gently toward outgoing LUFS (clamped -4.0 dB -> 0.63..1.0)
      expect(plan.incomingGainFactor, lessThan(0.85));
      expect(plan.incomingGainFactor, greaterThanOrEqualTo(0.63));
    });

    test('applies ~1800ms conservative outro lead for un-analyzed >60s tracks', () {
      final longPlan = AutomixPlanner.build(
        outgoing: null,
        incoming: null,
        outgoingDurationMs: 210000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.automix,
      );
      expect(longPlan.blendDurationMs, 5000);
      expect(longPlan.triggerRemainingMs, 6800); // 5000 + 1800ms conservative lead
      expect(longPlan.useBassSwap, isTrue);
      expect(longPlan.useTempoMatch, isFalse);

      final midPlan = AutomixPlanner.build(
        outgoing: null,
        incoming: null,
        outgoingDurationMs: 55000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.automix,
      );
      expect(midPlan.triggerRemainingMs, 5800); // 5000 + 800ms for 45..60s track

      final smoothPlan = AutomixPlanner.build(
        outgoing: null,
        incoming: null,
        outgoingDurationMs: 210000,
        userDurationSec: 5,
        mode: PlaybackTransitionMode.smooth,
      );
      expect(smoothPlan.triggerRemainingMs, 5000);
      expect(smoothPlan.useBassSwap, isFalse);
    });

    test('clamps blendDurationMs cleanly on late triggers to avoid EOF mid-fade', () {
      expect(AutomixPlanner.clampBlendForRemainingMs(5000, 8000), 5000);
      expect(AutomixPlanner.clampBlendForRemainingMs(5000, 2000), 1750);
      expect(AutomixPlanner.clampBlendForRemainingMs(5000, 750), 500);
      expect(AutomixPlanner.clampBlendForRemainingMs(5000, 600), 350);
      expect(AutomixPlanner.clampBlendForRemainingMs(5000, 400), 0);

      const outTrack = TrackAudioFeatures(
        trackId: 'a',
        durationMs: 210000,
        bpm: 120.0,
        bpmConfidence: 0.90,
      );
      const inTrack = TrackAudioFeatures(
        trackId: 'b',
        durationMs: 200000,
        bpm: 124.0,
        bpmConfidence: 0.90,
      );

      final latePlan = AutomixPlanner.build(
        outgoing: outTrack,
        incoming: inTrack,
        outgoingDurationMs: 210000,
        userDurationSec: 6,
        mode: PlaybackTransitionMode.automix,
        remainingMs: 1400,
      );
      expect(latePlan.blendDurationMs, 1150); // 1400 - 250ms safety margin
      expect(latePlan.useTempoMatch, isFalse); // disabled on short <1500ms late blend
      expect(latePlan.incomingStartSpeed, 1.0);
      expect(latePlan.outgoingEndSpeed, 1.0);
      expect(latePlan.useBassSwap, isTrue);

      final veryLatePlan = latePlan.clampedToRemainingMs(400);
      expect(veryLatePlan.blendDurationMs, 0);
      expect(veryLatePlan.useBassSwap, isFalse);
    });
  });
}
