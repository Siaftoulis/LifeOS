import 'package:flutter_test/flutter_test.dart';
import 'package:lifeos_client/core/audio_dsp_service.dart';
import 'package:lifeos_client/core/repositories/models/music_models.dart';
import 'package:lifeos_client/presentation/widgets/media_hub/music_library/waveform_seekbar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('DownloadQueueItem UX helpers & copyWith', () {
    test('copyWith preserves qualityMode and stage during metadata enrichment', () {
      const item = DownloadQueueItem(
        id: 'dl-1',
        trackId: 'dQw4w9WgXcQ',
        url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        status: 'downloading',
        qualityMode: 'fast',
        stage: 'tagging',
        createdAt: 1000,
      );
      final enriched = item.copyWith(
        customTitle: 'Test Song',
        customArtist: 'Test Artist',
      );
      expect(enriched.qualityMode, 'fast');
      expect(enriched.stage, 'tagging');
      expect(enriched.friendlyQualityLabel, 'Quick Save');
      expect(enriched.friendlyStatusLabel, 'Adding cover & info...');
    });

    test('friendlyStatusLabel formats pending, progress percentage, and completion', () {
      const pending = DownloadQueueItem(
        id: 'dl-2',
        trackId: 'abc',
        url: 'https://example.com',
        status: 'pending',
        createdAt: 1,
      );
      expect(pending.friendlyStatusLabel, 'Waiting in line');

      const downloading = DownloadQueueItem(
        id: 'dl-3',
        trackId: 'abc',
        url: 'https://example.com',
        status: 'downloading',
        stage: 'downloading',
        downloadedBytes: 50,
        totalBytes: 100,
        createdAt: 1,
      );
      expect(downloading.friendlyStatusLabel, 'Downloading 50%...');

      const done = DownloadQueueItem(
        id: 'dl-4',
        trackId: 'abc',
        url: 'https://example.com',
        status: 'completed',
        createdAt: 1,
      );
      expect(done.friendlyStatusLabel, 'Saved to Library');
    });

    test('friendlyErrorMessage translates raw backend errors into plain text', () {
      expect(
        DownloadQueueItem.friendlyErrorMessage('HTTP Error 403: Forbidden'),
        contains('blocked this request'),
      );
      expect(
        DownloadQueueItem.friendlyErrorMessage('yt-dlp exit status 1'),
        contains('Could not extract audio'),
      );
      expect(
        DownloadQueueItem.friendlyErrorMessage('context deadline exceeded'),
        contains('too long'),
      );
      expect(
        DownloadQueueItem.friendlyErrorMessage('Cancelled by user'),
        contains('cancelled'),
      );
    });

    test('DownloadQueueCreate includes quality_mode in JSON payload', () {
      final json = DownloadQueueCreate(
        trackId: 'abc',
        url: 'https://www.youtube.com/watch?v=abc',
        qualityMode: 'fast',
      ).toJson();
      expect(json['quality_mode'], 'fast');
    });
  });

  group('WaveformSeekbar deterministic generation', () {
    test('generates 70 deterministic normalized bars per track ID', () {
      final a = WaveformSeekbar.generateDeterministicWaveform('track_alpha');
      final b = WaveformSeekbar.generateDeterministicWaveform('track_alpha');
      final c = WaveformSeekbar.generateDeterministicWaveform('track_beta');
      expect(a.length, 70);
      expect(a, equals(b));
      expect(a, isNot(equals(c)));
      for (final v in a) {
        expect(v, inInclusiveRange(0.1, 1.0));
      }
    });
  });

  group('AudioDspService reverbPreDelayMix & resetReverb', () {
    test('reverbPreDelayMix affects generated mpv aecho early-reflection gains', () {
      final dsp = AudioDspService.instance;
      dsp.updateSettings(
        enabled: true,
        reverbEnabled: true,
        reverbMix: 0.6,
        reverbFade: 0.5,
        reverbSize: 0.5,
        reverbDamp: 0.3,
        reverbPreDelay: 0.2,
        reverbPreDelayMix: 0.0,
      );
      final low = dsp.buildMpvFilterString();
      dsp.updateSettings(reverbPreDelayMix: 1.0);
      final high = dsp.buildMpvFilterString();
      expect(low, contains('aecho='));
      expect(high, contains('aecho='));
      expect(low, isNot(equals(high)));

      dsp.resetReverb();
      expect(dsp.reverbEnabled, isFalse);
      expect(dsp.reverbMix, 0.0);
      expect(dsp.buildMpvFilterString(), isNot(contains('aecho=')));
    });
  });
}
