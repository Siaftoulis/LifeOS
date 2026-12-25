import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/music_playback/automix_planner.dart';
import 'package:lifeos_client/core/music_playback/playback_models.dart';

void main() {
  group('AutomixCurves DSP Math', () {
    test('equalPowerGains preserves constant acoustic energy across blend', () {
      for (int i = 0; i <= 20; i++) {
        final t = i / 20.0;
        final g = AutomixCurves.equalPowerGains(t, sCurve: true);
        final power = g.gainOut * g.gainOut + g.gainIn * g.gainIn;
        expect(power, closeTo(1.0, 1e-6));
      }
      final start = AutomixCurves.equalPowerGains(0.0);
      final end = AutomixCurves.equalPowerGains(1.0);
      expect(start.gainOut, closeTo(1.0, 1e-6));
      expect(start.gainIn, closeTo(0.0, 1e-6));
      expect(end.gainOut, closeTo(0.0, 1e-6));
      expect(end.gainIn, closeTo(1.0, 1e-6));
    });

    test('isolatorSwap executes clean sigmoid bass-swap and Gaussian mid dip', () {
      final atStart = AutomixCurves.isolatorSwap(0.0);
      final atMid = AutomixCurves.isolatorSwap(0.5);
      final atEnd = AutomixCurves.isolatorSwap(1.0);

      expect(atStart.outgoing.lowDb, closeTo(0.0, 0.05));
      expect(atStart.incoming.lowDb, lessThan(-24.0));

      // Symmetric crossover midpoint where neither kick dominates
      expect(atMid.outgoing.lowDb, closeTo(atMid.incoming.lowDb, 0.1));
      expect(atMid.outgoing.lowDb, lessThan(-10.0));
      expect(atMid.outgoing.midDb, lessThan(-3.0));

      expect(atEnd.outgoing.lowDb, lessThan(-24.0));
      expect(atEnd.incoming.lowDb, closeTo(0.0, 0.05));
    });

    test('high-pass sweeps are logarithmic and monotonic', () {
      expect(AutomixCurves.outgoingHighPassHz(0.0), equals(40));
      expect(AutomixCurves.outgoingHighPassHz(1.0), equals(680));
      expect(
        AutomixCurves.outgoingHighPassHz(0.75),
        greaterThan(AutomixCurves.outgoingHighPassHz(0.25)),
      );

      expect(AutomixCurves.incomingHighPassHz(0.0), equals(420));
      expect(AutomixCurves.incomingHighPassHz(1.0), equals(28));
    });

    test('camelotCompatibility scores harmonic wheel relationships accurately', () {
      expect(AutomixCurves.camelotCompatibility('8A', '8A').score, equals(1.0));
      expect(AutomixCurves.camelotCompatibility('8A', '8B').score, greaterThan(0.9));
      expect(AutomixCurves.camelotCompatibility('12A', '1A').score, closeTo(0.9, 0.01));
      expect(AutomixCurves.camelotCompatibility('8A', '10A').score, closeTo(0.65, 0.01));
      expect(AutomixCurves.camelotCompatibility('8A', '2B').score, lessThan(0.4));
    });
  });

  group('AutomixPlanner', () {
    test('uses geometric-mean BPM sync and tightens blend on key clash', () {
      const outFeat = TrackAudioFeatures(
        trackId: 'out',
        durationMs: 210000,
        bpm: 120.0,
        bpmConfidence: 0.9,
        camelotKey: '8A',
        loudnessLufs: -10.0,
      );
      const inHarm = TrackAudioFeatures(
        trackId: 'in_h',
        durationMs: 200000,
        bpm: 126.0,
        bpmConfidence: 0.9,
        camelotKey: '9A',
        loudnessLufs: -8.0,
      );
      const inClash = TrackAudioFeatures(
        trackId: 'in_c',
        durationMs: 200000,
        bpm: 126.0,
        bpmConfidence: 0.9,
        camelotKey: '2B',
        loudnessLufs: -14.0,
      );

      final harmPlan = AutomixPlanner.build(
        outgoing: outFeat,
        incoming: inHarm,
        outgoingDurationMs: 210000,
        userDurationSec: 8,
        mode: PlaybackTransitionMode.automix,
      );
      expect(harmPlan.useTempoMatch, isTrue);
      final expectedMeet = math.sqrt(120.0 * 126.0) / 120.0;
      expect(harmPlan.outgoingEndSpeed, closeTo(expectedMeet, 0.005));
      expect(harmPlan.incomingGainFactor, lessThan(1.0)); // attenuated louder master
      expect(harmPlan.label, contains('Harmonic'));

      final clashPlan = AutomixPlanner.build(
        outgoing: outFeat,
        incoming: inClash,
        outgoingDurationMs: 210000,
        userDurationSec: 8,
        mode: PlaybackTransitionMode.automix,
      );
      expect(clashPlan.blendDurationMs, lessThanOrEqualTo(4500));
      expect(clashPlan.incomingGainFactor, greaterThan(1.0)); // gentle boost for quieter master
      expect(clashPlan.label, contains('Filter Swap'));
    });
  });
}
