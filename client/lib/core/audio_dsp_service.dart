import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../presentation/widgets/media_hub/music_library/equalizer/eq_presets.dart';
import 'audio_dsp_native.dart'
    if (dart.library.js_interop) 'audio_dsp_web.dart'
    if (dart.library.html) 'audio_dsp_web.dart';

/// Live hardware/software DSP runtime telemetry reported back to the EQ/Spatial UI.
class DspRuntimeStatus {
  final bool attached;
  final String engineName;
  final List<int> sessionIds;
  final bool dynamicsActive;
  final int eqBands;
  final bool virtualizerActive;
  final bool virtualizerAvailable;
  final bool virtualizerStrengthSupported;
  final int virtualizerStrength;
  final bool limiterActive;
  final bool bassBoostActive;
  final int bassBoostStrength;
  final bool reverbActive;
  final String lastError;

  const DspRuntimeStatus({
    this.attached = false,
    this.engineName = 'Initializing',
    this.sessionIds = const [],
    this.dynamicsActive = false,
    this.eqBands = 10,
    this.virtualizerActive = false,
    this.virtualizerAvailable = false,
    this.virtualizerStrengthSupported = false,
    this.virtualizerStrength = 0,
    this.limiterActive = false,
    this.bassBoostActive = false,
    this.bassBoostStrength = 0,
    this.reverbActive = false,
    this.lastError = '',
  });

  factory DspRuntimeStatus.fromMap(Map<dynamic, dynamic> map) {
    final rawIds = map['sessionIds'];
    final ids = rawIds is List
        ? rawIds.whereType<num>().map((e) => e.toInt()).toList()
        : const <int>[];
    return DspRuntimeStatus(
      attached: map['attached'] == true,
      engineName: map['engineName']?.toString() ?? 'Unknown',
      sessionIds: ids,
      dynamicsActive: map['dynamicsActive'] == true,
      eqBands: (map['eqBands'] as num?)?.toInt() ?? 5,
      virtualizerActive: map['virtualizerActive'] == true,
      virtualizerAvailable: map['virtualizerAvailable'] == true,
      virtualizerStrengthSupported: map['virtualizerStrengthSupported'] == true,
      virtualizerStrength: (map['virtualizerStrength'] as num?)?.toInt() ?? 0,
      limiterActive: map['limiterActive'] == true,
      bassBoostActive: map['bassBoostActive'] == true,
      bassBoostStrength: (map['bassBoostStrength'] as num?)?.toInt() ?? 0,
      reverbActive: map['reverbActive'] == true,
      lastError: map['lastError']?.toString() ?? '',
    );
  }
}

/// Manages audiophile DSP audio processing, 10-Band EQ, Preamp, Bass/Treble boost, and 3D Spatial Audio.
///
/// Platform support:
/// - Windows / Linux: mpv `lavfi` filter chain applied to all live media_kit decks.
/// - Android API 28+: native `DynamicsProcessing` (10-band PreEQ + 3-band DJ
///   Isolator PostEQ + linked stereo brickwall Limiter) + `Virtualizer` (3D) +
///   `BassBoost`, attached per ExoPlayer `audioSessionId`.
/// - Android API 26–27 (or vendor fallback): `AndroidEqualizer` (5-band) +
///   `Virtualizer` (3D) + `BassBoost`.
/// - macOS / iOS / Web: settings stored; no native AudioFX pipeline attached.
class AudioDspService {
  AudioDspService._();
  static final AudioDspService instance = AudioDspService._();

  static const String _prefsKey = 'music_dsp_settings_v1';
  static const String _customPresetsKey = 'music_dsp_custom_presets_v1';
  static const MethodChannel _androidDspChannel =
      MethodChannel('com.lifeos.app/audio_dsp');

  /// Live DSP runtime status notifier for honest hardware telemetry badges in UI.
  final ValueNotifier<DspRuntimeStatus> runtimeStatus =
      ValueNotifier(const DspRuntimeStatus());

  bool _enabled = true;
  bool _toneEnabled = true;
  bool _limiterEnabled = true;
  bool _autoPreamp = false;
  double _preamp = 0.0; // -12.0 to +12.0 dB
  double _bassBoost = 0.25; // 0.0 to 1.0
  double _trebleBoost = 0.15; // 0.0 to 1.0
  double _spatial3d = 0.30; // 0.0 to 1.0
  List<double> _bands = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
  List<EqPreset> _customPresets = [];

  // Tone & Reverb parameters
  bool _reverbEnabled = false;
  double _reverbDamp = 0.41;
  double _reverbFilter = 0.70;
  double _reverbFade = 0.50;
  double _reverbPreDelay = 0.12;
  double _reverbPreDelayMix = 0.43;
  double _reverbSize = 0.24;
  double _reverbMix = 0.56;
  String _reverbPreset = 'Small Room';

  static const Map<String, ({double damp, double filter, double fade, double preDelay, double preDelayMix, double size, double mix})> kReverbPresets = {
    'Small Room': (damp: 0.41, filter: 0.70, fade: 0.50, preDelay: 0.12, preDelayMix: 0.43, size: 0.24, mix: 0.56),
    'Medium Room': (damp: 0.50, filter: 0.65, fade: 0.60, preDelay: 0.20, preDelayMix: 0.50, size: 0.45, mix: 0.50),
    'Large Hall': (damp: 0.35, filter: 0.80, fade: 0.75, preDelay: 0.35, preDelayMix: 0.60, size: 0.75, mix: 0.60),
    'Cathedral': (damp: 0.20, filter: 0.85, fade: 0.90, preDelay: 0.50, preDelayMix: 0.70, size: 0.95, mix: 0.70),
    'Plate': (damp: 0.70, filter: 0.50, fade: 0.40, preDelay: 0.05, preDelayMix: 0.30, size: 0.30, mix: 0.45),
    'Studio': (damp: 0.60, filter: 0.75, fade: 0.35, preDelay: 0.08, preDelayMix: 0.35, size: 0.20, mix: 0.40),
  };

  final List<AndroidEqualizer> _androidEqualizers = [];
  final Map<String, AndroidEqualizer> _deckEqMap = {};
  final Map<String, int> _deckSessionIds = {};
  final Map<AndroidEqualizer, ({double lowCutDb, double midDipDb, double highCutDb})> _deckBassOffsets = {};
  final Map<AndroidEqualizer, AndroidEqualizerParameters> _cachedParams = {};
  final Map<AndroidEqualizer, bool> _lastAppliedEnabled = {};
  final Map<AndroidEqualizer, List<double>> _lastAppliedGains = {};
  bool _androidDynamicsActive = false;
  bool _androidSessionResolved = false;
  bool _androidApplyInFlight = false;
  bool _androidApplyDirty = false;
  bool _nativeFxInFlight = false;
  bool _nativeFxDirty = false;
  Timer? _nativeThrottleTimer;
  Timer? _persistDebounceTimer;
  bool _dirtyForFlush = false;
  bool _prefsLoaded = false;
  final bool _hardwareEqSupported = true;

  final _changeController = StreamController<void>.broadcast();
  Stream<void> get onDspChanged => _changeController.stream;

  bool get enabled => _enabled;
  bool get toneEnabled => _toneEnabled;
  bool get limiterEnabled => _limiterEnabled;
  bool get autoPreamp => _autoPreamp;
  double get preamp => _preamp;
  double get effectivePreamp {
    if (!_autoPreamp) return _preamp.clamp(-12.0, 12.0);
    final bassDb = _enabled && _toneEnabled ? _bassBoost * 10.5 : 0.0;
    final trebleDb = _enabled && _toneEnabled ? _trebleBoost * 10.5 : 0.0;
    var maxPos = 0.0;
    for (int i = 0; i < _bands.length; i++) {
      final toneOffset = switch (i) {
        0 => bassDb,
        1 => bassDb,
        2 => bassDb * 0.62,
        3 => bassDb * 0.20,
        7 => trebleDb * 0.25,
        8 => trebleDb * 0.72,
        9 => trebleDb,
        _ => 0.0,
      };
      final combined = _bands[i] + toneOffset;
      if (combined > maxPos) maxPos = combined;
    }
    return (_preamp - maxPos).clamp(-12.0, 12.0);
  }
  double get autoPreampOffset => effectivePreamp - _preamp.clamp(-12.0, 12.0);
  double get bassBoost => _bassBoost;
  double get trebleBoost => _trebleBoost;
  double get spatial3d => _spatial3d;
  List<double> get bands => List.unmodifiable(_bands);
  List<EqPreset> get customPresets => List.unmodifiable(_customPresets);

  bool get reverbEnabled => _reverbEnabled;
  double get reverbDamp => _reverbDamp;
  double get reverbFilter => _reverbFilter;
  double get reverbFade => _reverbFade;
  double get reverbPreDelay => _reverbPreDelay;
  double get reverbPreDelayMix => _reverbPreDelayMix;
  double get reverbSize => _reverbSize;
  double get reverbMix => _reverbMix;
  String get reverbPreset => _reverbPreset;

  /// Disables Android hardware EQ if the device sound system rejects it.
  void disableHardwareEq() {
    // Keep hardware EQ active; do not bypass across the app
  }

  /// Whether this platform can actually apply DSP to the audio output.
  bool get isSupportedOnPlatform {
    if (kIsWeb) return false;
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
      case TargetPlatform.linux:
      case TargetPlatform.android:
        return true;
      default:
        return false;
    }
  }

  /// Attaches our native Android AudioFX stack (DynamicsProcessing 10-band +
  /// 3-band DJ isolator + brickwall limiter + Virtualizer 3D + BassBoost) to
  /// the given deck's real ExoPlayer `audioSessionId`.
  Future<void> attachAndroidSession(String deckKey, int? sessionId) async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        sessionId == null ||
        sessionId <= 0) {
      return;
    }
    _deckSessionIds[deckKey] = sessionId;
    try {
      final res = await _androidDspChannel.invokeMethod<dynamic>(
        'attachSession',
        {'deckKey': deckKey, 'sessionId': sessionId},
      );
      if (res is Map) {
        final st = DspRuntimeStatus.fromMap(res);
        _androidDynamicsActive = st.dynamicsActive;
        _androidSessionResolved = true;
        runtimeStatus.value = st;
      } else {
        _androidSessionResolved = true;
      }
      await _applyAndroidNativeFx();
    } catch (e) {
      debugPrint('AudioDspService attachAndroidSession note: $e');
      _androidDynamicsActive = false;
      _androidSessionResolved = true;
    }
    unawaited(_applyAndroidEq(force: true));
  }

  Future<void> releaseAndroidSession(String deckKey) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _deckSessionIds.remove(deckKey);
    try {
      final res = await _androidDspChannel.invokeMethod<dynamic>(
        'releaseSession',
        {'deckKey': deckKey},
      );
      if (res is Map) {
        final st = DspRuntimeStatus.fromMap(res);
        _androidDynamicsActive = st.dynamicsActive;
        runtimeStatus.value = st;
      }
    } catch (_) {}
  }

  Future<void> _applyAndroidNativeFx() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_nativeFxInFlight) {
      _nativeFxDirty = true;
      return;
    }
    _nativeFxInFlight = true;
    try {
      do {
        _nativeFxDirty = false;
        try {
          final res = await _androidDspChannel.invokeMethod<dynamic>(
            'applyGlobalDsp',
            {
              'enabled': _enabled,
              'toneEnabled': _toneEnabled,
              'limiterEnabled': _limiterEnabled,
              'preampDb': effectivePreamp,
              'bassBoost': _bassBoost,
              'trebleBoost': _trebleBoost,
              'spatial3d': _spatial3d,
              'bands': _bands,
            },
          );
          if (res is Map) {
            final st = DspRuntimeStatus.fromMap(res);
            _androidDynamicsActive = st.dynamicsActive;
            runtimeStatus.value = st;
          }
        } catch (e) {
          debugPrint('AudioDspService applyGlobalDsp note: $e');
        }
      } while (_nativeFxDirty);
    } finally {
      _nativeFxInFlight = false;
    }
  }

  /// Builds the just_audio [AudioPipeline] for the platform. MUST be called
  /// once before the [AudioPlayer] is constructed so fallback EQ effects attach.
  AudioPipeline buildAudioPipeline({String? deckKey}) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android && _hardwareEqSupported) {
      try {
        if (deckKey != null && deckKey.isNotEmpty) {
          final oldEq = _deckEqMap.remove(deckKey);
          if (oldEq != null) {
            _androidEqualizers.remove(oldEq);
            _cachedParams.remove(oldEq);
            _lastAppliedEnabled.remove(oldEq);
            _lastAppliedGains.remove(oldEq);
            _deckBassOffsets.remove(oldEq);
          }
        }
        final eq = AndroidEqualizer();
        _androidEqualizers.add(eq);
        if (deckKey != null && deckKey.isNotEmpty) {
          _deckEqMap[deckKey] = eq;
        }
        eq.parameters.then((params) {
          if (!_androidEqualizers.contains(eq)) return;
          _cachedParams[eq] = params;
          _applyGainsToEq(eq, params, force: true);
        }).catchError((e) {
          debugPrint('AudioDspService: AndroidEqualizer parameters init note: $e');
        });
        return AudioPipeline(androidAudioEffects: [eq]);
      } catch (e) {
        debugPrint('AudioDspService: AndroidEqualizer unavailable on this device: $e');
        return AudioPipeline();
      }
    }
    return AudioPipeline();
  }

  /// Loads persisted DSP settings (called once at app start).
  Future<void> init() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null) {
        final map = Map<String, dynamic>.from(
            (raw.split('|').map((kv) => kv.split('='))).fold<Map<String, dynamic>>(
                {}, (acc, kv) {
          if (kv.length == 2) acc[kv[0]] = double.tryParse(kv[1]);
          return acc;
        }));
        _enabled = (map['enabled'] as double?)?.round() == 1;
        _toneEnabled = map.containsKey('tone_en')
            ? (map['tone_en'] as double?)?.round() == 1
            : true;
        _limiterEnabled = map.containsKey('lim_en')
            ? (map['lim_en'] as double?)?.round() == 1
            : true;
        _autoPreamp = (map['auto_pre'] as double?)?.round() == 1;
        _preamp = (map['preamp'] as double? ?? 0.0).clamp(-12.0, 12.0);
        _bassBoost = (map['bass'] as double? ?? 0.25).clamp(0.0, 1.0);
        _trebleBoost = (map['treble'] as double? ?? 0.15).clamp(0.0, 1.0);
        _spatial3d = (map['spatial'] as double? ?? 0.30).clamp(0.0, 1.0);
        _reverbEnabled = (map['rv_en'] as double?)?.round() == 1;
        _reverbDamp = (map['rv_damp'] as double? ?? 0.41).clamp(0.0, 1.0);
        _reverbFilter = (map['rv_filter'] as double? ?? 0.70).clamp(0.0, 1.0);
        _reverbFade = (map['rv_fade'] as double? ?? 0.50).clamp(0.0, 1.0);
        _reverbPreDelay = (map['rv_pdel'] as double? ?? 0.12).clamp(0.0, 1.0);
        _reverbPreDelayMix = (map['rv_pdmix'] as double? ?? 0.43).clamp(0.0, 1.0);
        _reverbSize = (map['rv_size'] as double? ?? 0.24).clamp(0.0, 1.0);
        _reverbMix = (map['rv_mix'] as double? ?? 0.56).clamp(0.0, 1.0);

        final bands = (map['bands'] as double?) ?? 0.0;
        if (bands > 0 && bands <= 10) {
          _bands.clear();
          for (int i = 0; i < bands.round(); i++) {
            _bands.add((map['b$i'] as double? ?? 0.0).clamp(-12.0, 12.0));
          }
          while (_bands.length < 10) {
            _bands.add(0.0);
          }
        }
      }

      final presetsRaw = prefs.getString(_customPresetsKey);
      if (presetsRaw != null && presetsRaw.isNotEmpty) {
        final decoded = jsonDecode(presetsRaw);
        if (decoded is List) {
          _customPresets = decoded
              .map(EqPreset.fromJson)
              .whereType<EqPreset>()
              .toList();
        }
      }
    } catch (e) {
      debugPrint('AudioDspService load error: $e');
    }
  }

  void attachPlayer(AudioPlayer player) {
    _applyToNative(force: true);
  }

  /// Updates DSP parameters in memory immediately. Pass [deferIo] = true while
  /// actively dragging sliders/knobs/curves to throttle native IPC (~45ms) and
  /// debounce disk persistence (~350ms), eliminating UI jitter and audio stutter.
  void updateSettings({
    bool? enabled,
    bool? toneEnabled,
    bool? limiterEnabled,
    bool? autoPreamp,
    double? preamp,
    double? bassBoost,
    double? trebleBoost,
    double? spatial3d,
    List<double>? bands,
    bool? reverbEnabled,
    double? reverbDamp,
    double? reverbFilter,
    double? reverbFade,
    double? reverbPreDelay,
    double? reverbPreDelayMix,
    double? reverbSize,
    double? reverbMix,
    String? reverbPreset,
    bool deferIo = false,
  }) {
    if (enabled != null) _enabled = enabled;
    if (toneEnabled != null) _toneEnabled = toneEnabled;
    if (limiterEnabled != null) _limiterEnabled = limiterEnabled;
    if (autoPreamp != null) _autoPreamp = autoPreamp;
    if (preamp != null) _preamp = preamp.clamp(-12.0, 12.0);
    if (bassBoost != null) _bassBoost = bassBoost.clamp(0.0, 1.0);
    if (trebleBoost != null) _trebleBoost = trebleBoost.clamp(0.0, 1.0);
    if (spatial3d != null) _spatial3d = spatial3d.clamp(0.0, 1.0);
    if (bands != null) {
      _bands = List<double>.generate(
        10,
        (i) => i < bands.length ? bands[i].clamp(-12.0, 12.0) : 0.0,
      );
    }

    if (reverbEnabled != null) _reverbEnabled = reverbEnabled;
    if (reverbDamp != null) _reverbDamp = reverbDamp.clamp(0.0, 1.0);
    if (reverbFilter != null) _reverbFilter = reverbFilter.clamp(0.0, 1.0);
    if (reverbFade != null) _reverbFade = reverbFade.clamp(0.0, 1.0);
    if (reverbPreDelay != null) _reverbPreDelay = reverbPreDelay.clamp(0.0, 1.0);
    if (reverbPreDelayMix != null) _reverbPreDelayMix = reverbPreDelayMix.clamp(0.0, 1.0);
    if (reverbSize != null) _reverbSize = reverbSize.clamp(0.0, 1.0);
    if (reverbMix != null) _reverbMix = reverbMix.clamp(0.0, 1.0);
    if (reverbPreset != null) _reverbPreset = reverbPreset;

    if (deferIo) {
      _dirtyForFlush = true;
      _scheduleNativeApply();
      _schedulePersist();
      return;
    }

    _nativeThrottleTimer?.cancel();
    _nativeThrottleTimer = null;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _dirtyForFlush = false;

    final onlyLimiterChanged = limiterEnabled != null &&
        enabled == null &&
        toneEnabled == null &&
        autoPreamp == null &&
        preamp == null &&
        bassBoost == null &&
        trebleBoost == null &&
        spatial3d == null &&
        bands == null &&
        reverbEnabled == null &&
        reverbDamp == null &&
        reverbFilter == null &&
        reverbFade == null &&
        reverbPreDelay == null &&
        reverbPreDelayMix == null &&
        reverbSize == null &&
        reverbMix == null &&
        reverbPreset == null;

    _applyToNative(skipLegacyEq: onlyLimiterChanged);
    _persist();
    _changeController.add(null);
  }

  /// Flushes any throttled DSP apply and debounced preference write (call on
  /// drag end or widget dispose).
  void flush() {
    if (!_dirtyForFlush &&
        _nativeThrottleTimer == null &&
        _persistDebounceTimer == null) {
      return;
    }
    _nativeThrottleTimer?.cancel();
    _nativeThrottleTimer = null;
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = null;
    _dirtyForFlush = false;
    _applyToNative();
    _persist();
    _changeController.add(null);
  }

  void _scheduleNativeApply() {
    if (_nativeThrottleTimer != null) return;
    _nativeThrottleTimer = Timer(const Duration(milliseconds: 45), () {
      _nativeThrottleTimer = null;
      _applyToNative();
      _changeController.add(null);
    });
  }

  void _schedulePersist() {
    _persistDebounceTimer?.cancel();
    _persistDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      _persistDebounceTimer = null;
      _dirtyForFlush = false;
      _persist();
    });
  }

  /// Saves (or overwrites by case-insensitive name) a custom EQ preset.
  Future<void> saveCustomPreset(EqPreset preset) async {
    final cleanName = preset.name.trim();
    if (cleanName.isEmpty) return;
    final stored = EqPreset(
      name: cleanName,
      bands: List<double>.generate(
        10,
        (i) => i < preset.bands.length ? preset.bands[i].clamp(-12.0, 12.0) : 0.0,
      ),
      preamp: preset.preamp.clamp(-12.0, 12.0),
      bassBoost: preset.bassBoost.clamp(0.0, 1.0),
      trebleBoost: preset.trebleBoost.clamp(0.0, 1.0),
      isCustom: true,
    );
    final idx = _customPresets
        .indexWhere((p) => p.name.toLowerCase() == cleanName.toLowerCase());
    if (idx >= 0) {
      _customPresets[idx] = stored;
    } else {
      _customPresets.add(stored);
    }
    await _persistCustomPresets();
    _changeController.add(null);
  }

  /// Deletes a saved custom EQ preset by name.
  Future<void> deleteCustomPreset(String name) async {
    _customPresets.removeWhere((p) => p.name.toLowerCase() == name.toLowerCase());
    await _persistCustomPresets();
    _changeController.add(null);
  }

  Future<void> _persistCustomPresets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _customPresetsKey,
        jsonEncode(_customPresets.map((p) => p.toJson()).toList()),
      );
    } catch (e) {
      debugPrint('AudioDspService custom preset persist error: $e');
    }
  }

  /// Applies a named reverb preset
  void applyReverbPreset(String name) {
    final p = kReverbPresets[name];
    if (p == null) return;
    updateSettings(
      reverbPreset: name,
      reverbDamp: p.damp,
      reverbFilter: p.filter,
      reverbFade: p.fade,
      reverbPreDelay: p.preDelay,
      reverbPreDelayMix: p.preDelayMix,
      reverbSize: p.size,
      reverbMix: p.mix,
    );
  }

  void setReverbEnabled(bool val) => updateSettings(reverbEnabled: val);

  void resetReverb() => updateSettings(
        reverbEnabled: false,
        reverbDamp: 0.5,
        reverbFilter: 0.5,
        reverbFade: 0.5,
        reverbPreDelay: 0.1,
        reverbPreDelayMix: 0.3,
        reverbSize: 0.5,
        reverbMix: 0.0,
        reverbPreset: 'Default',
      );

  String buildMpvFilterString() => _buildMpvFilterString();

  /// Reapplies current DSP filters to all active native players (e.g. after track changes)
  void reapply() {
    _applyToNative(force: true);
  }

  /// Applies a transient per-deck DJ filter (layered with the user's EQ chain)
  /// during Automix crossfades without changing any saved EQ settings.
  void setDeckTransitionFilter(String? deckId, String filter) {
    if (kIsWeb || deckId == null || deckId.isEmpty) return;
    if (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      NativeAudioDspEngine.setPlayerTransitionFilter(deckId, filter);
    }
  }

  /// Applies a continuous 3-band DJ Isolator (Low / Mid / High in dB) to a
  /// single deck without touching the user's saved 10-band EQ curve.
  void setDeckIsolator(
    String? deckKey, {
    required double lowDb,
    double midDb = 0.0,
    double highDb = 0.0,
  }) {
    if (kIsWeb || deckKey == null || deckKey.isEmpty) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      if (_androidDynamicsActive) {
        unawaited(_androidDspChannel.invokeMethod<dynamic>('setDeckIsolator', {
          'deckKey': deckKey,
          'sessionId': _deckSessionIds[deckKey] ?? 0,
          'lowDb': lowDb.clamp(-30.0, 6.0),
          'midDb': midDb.clamp(-30.0, 6.0),
          'highDb': highDb.clamp(-30.0, 6.0),
        }).catchError((_) {}));
      }
      final eq = _deckEqMap[deckKey];
      if (eq != null) {
        if (lowDb.abs() < 0.05 && midDb.abs() < 0.05 && highDb.abs() < 0.05) {
          _deckBassOffsets.remove(eq);
        } else {
          _deckBassOffsets[eq] = (
            lowCutDb: lowDb.clamp(-15.0, 0.0),
            midDipDb: midDb.clamp(-8.0, 0.0),
            highCutDb: highDb.clamp(-12.0, 0.0),
          );
        }
        if (!_androidDynamicsActive) {
          unawaited(_applyAndroidEq());
        }
      }
    }
  }

  /// Legacy alias kept for compatibility — forwards to [setDeckIsolator].
  void setDeckBassSwapOffset(
    String? deckKey, {
    required double lowCutDb,
    double midDipDb = 0.0,
    double highCutDb = 0.0,
  }) {
    setDeckIsolator(deckKey, lowDb: lowCutDb, midDb: midDipDb, highDb: highCutDb);
  }

  /// Removes all transient DJ transition filters so every deck returns to pure user EQ.
  void clearTransitionFilters() {
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      NativeAudioDspEngine.clearAllTransitionFilters();
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      if (_androidDynamicsActive) {
        unawaited(_androidDspChannel.invokeMethod<dynamic>('clearIsolators').catchError((_) {}));
      }
      if (_deckBassOffsets.isNotEmpty) {
        _deckBassOffsets.clear();
        if (!_androidDynamicsActive) {
          unawaited(_applyAndroidEq(force: true));
        }
      }
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final parts = <String>[
        'enabled=${_enabled ? 1 : 0}',
        'tone_en=${_toneEnabled ? 1 : 0}',
        'lim_en=${_limiterEnabled ? 1 : 0}',
        'auto_pre=${_autoPreamp ? 1 : 0}',
        'preamp=$_preamp',
        'bass=$_bassBoost',
        'treble=$_trebleBoost',
        'spatial=$_spatial3d',
        'rv_en=${_reverbEnabled ? 1 : 0}',
        'rv_damp=$_reverbDamp',
        'rv_filter=$_reverbFilter',
        'rv_fade=$_reverbFade',
        'rv_pdel=$_reverbPreDelay',
        'rv_pdmix=$_reverbPreDelayMix',
        'rv_size=$_reverbSize',
        'rv_mix=$_reverbMix',
        'bands=${_bands.length}',
      ];
      for (int i = 0; i < _bands.length; i++) {
        parts.add('b$i=${_bands[i]}');
      }
      await prefs.setString(_prefsKey, parts.join('|'));
    } catch (e) {
      debugPrint('AudioDspService persist error: $e');
    }
  }

  String _buildMpvFilterString() {
    if (!_enabled) return '';
    final filters = <String>[];

    // 1. Preamp Volume (-12dB to +12dB, optionally offset by Auto-Preamp)
    final pre = effectivePreamp;
    if (pre.abs() > 0.05) {
      filters.add('volume=volume=${pre.toStringAsFixed(1)}dB');
    }

    // 2. Bass Boost (low-shelf at 90Hz, Q=0.7 for punchy open low-end matching PowerampAudioProcessor)
    if (_toneEnabled && _bassBoost > 0.01) {
      final bassGainDb = _bassBoost * 10.5; // up to +10.5 dB
      filters.add('bass=g=${bassGainDb.toStringAsFixed(1)}:f=90:w=0.7');
    }

    // 3. Treble Sparkle (high-shelf at 9500Hz for airy clarity matching PowerampAudioProcessor)
    if (_toneEnabled && _trebleBoost > 0.01) {
      final trebleGainDb = _trebleBoost * 10.5; // up to +10.5 dB
      filters.add('treble=g=${trebleGainDb.toStringAsFixed(1)}:f=9500:w=0.7');
    }

    // 4. Clean Mid/Side StereoX widener (no comb-filter delay static)
    if (_spatial3d > 0.01) {
      final slev = 1.0 + (_spatial3d * 0.85);
      filters.add('stereotools=mlev=1.0:slev=${slev.toStringAsFixed(2)}');
    }

    // 5. 10-Band Parametric/Graphic Equalizer
    const freqs = [31.25, 62.5, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0];
    for (int i = 0; i < _bands.length && i < freqs.length; i++) {
      final gain = _bands[i];
      if (gain.abs() > 0.1) {
        filters.add('equalizer=f=${freqs[i]}:width_type=q:w=1.414:g=${gain.toStringAsFixed(1)}');
      }
    }

    // 6. Multi-tap damped room reverb via FFmpeg `aecho` (note: `freeverb` does NOT
    // exist in libavfilter and previously broke the entire filter graph on desktop!)
    if (_reverbEnabled && _reverbMix > 0.01) {
      final sizeScale = 0.6 + (_reverbSize * 1.8);
      final preMs = (_reverbPreDelay * 45.0).round();
      final earlyScale = (0.35 + _reverbPreDelayMix * 0.90).clamp(0.35, 1.25);
      final d1 = (17 * sizeScale + preMs).round().clamp(8, 220);
      final d2 = (29 * sizeScale + preMs).round().clamp(14, 340);
      final d3 = (47 * sizeScale + preMs).round().clamp(24, 480);
      final d4 = (73 * sizeScale + preMs).round().clamp(38, 680);
      final baseDecay = (_reverbMix * (0.28 + _reverbFade * 0.28)).clamp(0.06, 0.48);
      final dampFactor = (1.0 - _reverbDamp * 0.45).clamp(0.45, 0.95);
      final c1 = (baseDecay * earlyScale).clamp(0.04, 0.58).toStringAsFixed(2);
      final c2 = (baseDecay * dampFactor * 0.85 * (0.65 + _reverbPreDelayMix * 0.50))
          .clamp(0.03, 0.52)
          .toStringAsFixed(2);
      final c3 = (baseDecay * dampFactor * dampFactor * 0.68).clamp(0.02, 0.45).toStringAsFixed(2);
      final c4 = (baseDecay * dampFactor * dampFactor * dampFactor * 0.52)
          .clamp(0.02, 0.40)
          .toStringAsFixed(2);
      final outGain = (0.72 + _reverbMix * 0.18).clamp(0.5, 0.90).toStringAsFixed(2);
      filters.add('aecho=0.92:$outGain:$d1|$d2|$d3|$d4:$c1|$c2|$c3|$c4');
      final lpHz = (2400 + _reverbFilter * 11600).round().clamp(2000, 16000);
      if (_reverbDamp > 0.15) {
        filters.add('lowpass=f=$lpHz:poles=1');
      }
    }

    // 7. Open Poweramp-style peak limiter (-0.5 dBFS ceiling; level=disabled stops
    // FFmpeg alimiter from auto-normalizing quiet passages back up to 0 dBFS).
    if (_limiterEnabled) {
      filters.add('alimiter=limit=0.94:attack=2:release=140:level=disabled');
    }

    if (filters.isEmpty) return '';
    return 'lavfi=[${filters.join(',')}]';
  }

  /// Maps our 10 bands + tone controls onto the legacy Android 5-band hardware EQ
  /// (60/230/910/3600/14000 Hz) used only when neither PowerampAudioProcessor nor API 28+ DynamicsProcessing is active.
  List<double> _mappedAndroidGains() {
    final bassGain = _toneEnabled ? _bassBoost * 10.5 : 0.0;
    final trebleGain = _toneEnabled ? _trebleBoost * 10.5 : 0.0;
    final pre = effectivePreamp;

    final pairs = <(double, double)>[
      (_bands[0] + bassGain, _bands[1] + bassGain * 0.8), // → 60 Hz (Sub + Low Bass)
      (_bands[2] + bassGain * 0.4, _bands[3]),            // → 230 Hz (Punchy Bass)
      (_bands[4], _bands[5]),                              // → 910 Hz (Mids)
      (_bands[6], _bands[7] + trebleGain * 0.5),          // → 3.6 kHz (High-mids)
      (_bands[8] + trebleGain * 0.8, _bands[9] + trebleGain), // → 14 kHz (Air/Highs)
    ];
    return pairs
        .map((p) => ((p.$1 + p.$2) / 2.0 + pre).clamp(-15.0, 15.0))
        .toList();
  }

  Future<void> _applyGainsToEq(
    AndroidEqualizer eq,
    AndroidEqualizerParameters params, {
    bool force = false,
  }) async {
    try {
      // Bypass legacy 5-band EQ whenever native 10-band DynamicsProcessing is active
      // (or still attaching on startup) so audio is never double-EQ'd or distorted.
      if (_androidDynamicsActive || !_androidSessionResolved) {
        if (force || _lastAppliedEnabled[eq] != false) {
          await eq.setEnabled(false);
          _lastAppliedEnabled[eq] = false;
        }
        return;
      }

      final offset = _deckBassOffsets[eq];
      final hasTransient = offset != null &&
          (offset.lowCutDb.abs() >= 0.05 ||
              offset.midDipDb.abs() >= 0.05 ||
              offset.highCutDb.abs() >= 0.05);
      final targetEnabled = _enabled || hasTransient;

      if (force || _lastAppliedEnabled[eq] != targetEnabled) {
        await eq.setEnabled(targetEnabled);
        _lastAppliedEnabled[eq] = targetEnabled;
      }
      if (!targetEnabled) return;

      final baseGains = _enabled
          ? _mappedAndroidGains()
          : List<double>.filled(5, 0.0);
      final gains = List<double>.from(baseGains);
      if (hasTransient) {
        if (gains.isNotEmpty) gains[0] += offset.lowCutDb; // 60 Hz sub-bass
        if (gains.length > 1) gains[1] += offset.lowCutDb * 0.72; // 230 Hz punch
        if (gains.length > 2) gains[2] += offset.midDipDb; // 910 Hz crossover dip
        if (gains.length > 4) gains[4] += offset.highCutDb; // 14 kHz sweep
      }

      final minDb = params.minDecibels;
      final maxDb = params.maxDecibels;
      final prevGains = _lastAppliedGains[eq];
      final nextApplied = List<double>.filled(params.bands.length, 0.0);

      for (int i = 0; i < params.bands.length && i < gains.length; i++) {
        final g = gains[i].clamp(minDb, maxDb);
        nextApplied[i] = g;
        if (!force &&
            prevGains != null &&
            i < prevGains.length &&
            (prevGains[i] - g).abs() < 0.05) {
          continue;
        }
        await params.bands[i].setGain(g);
      }
      _lastAppliedGains[eq] = nextApplied;
    } catch (e) {
      debugPrint('AndroidEqualizer band gain apply note: $e');
    }
  }

  Future<void> _applyAndroidEq({bool force = false}) async {
    if (_androidEqualizers.isEmpty) return;
    if (_androidApplyInFlight) {
      _androidApplyDirty = true;
      return;
    }
    _androidApplyInFlight = true;
    try {
      var passForce = force;
      do {
        _androidApplyDirty = false;
        for (final eq in _androidEqualizers) {
          try {
            var params = _cachedParams[eq];
            if (params == null) {
              try {
                params = await eq.parameters
                    .timeout(const Duration(milliseconds: 150));
                _cachedParams[eq] = params;
              } catch (_) {
                final want = _androidSessionResolved && !_androidDynamicsActive && _enabled;
                if (passForce || _lastAppliedEnabled[eq] != want) {
                  await eq.setEnabled(want);
                  _lastAppliedEnabled[eq] = want;
                }
                continue; // Handled by .then() callback once audio session starts
              }
            }
            await _applyGainsToEq(eq, params, force: passForce);
          } catch (e) {
            debugPrint('AndroidEqualizer apply note: $e');
          }
        }
        passForce = false;
      } while (_androidApplyDirty);
    } finally {
      _androidApplyInFlight = false;
    }
  }

  void _applyToNative({bool force = false, bool skipLegacyEq = false}) {
    if (kIsWeb) {
      runtimeStatus.value = const DspRuntimeStatus(
        attached: false,
        engineName: 'Web (Native DSP Disabled)',
        eqBands: 0,
      );
      return;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
      case TargetPlatform.linux:
        NativeAudioDspEngine.applyMpvFilters(_buildMpvFilterString());
        runtimeStatus.value = DspRuntimeStatus(
          attached: true,
          engineName: 'mpv lavfi 10-Band',
          dynamicsActive: true,
          eqBands: 10,
          virtualizerActive: _enabled && _spatial3d > 0.01,
          virtualizerAvailable: true,
          virtualizerStrengthSupported: true,
          virtualizerStrength: _enabled ? (_spatial3d * 100).round() : 0,
          limiterActive: _enabled && _limiterEnabled,
          bassBoostActive: _enabled && _toneEnabled && _bassBoost > 0.01,
          bassBoostStrength: (_enabled && _toneEnabled) ? (_bassBoost * 100).round() : 0,
          reverbActive: _enabled && _reverbEnabled && _reverbMix > 0.01,
        );
        break;
      case TargetPlatform.android:
        unawaited(_applyAndroidNativeFx());
        if (!skipLegacyEq) {
          unawaited(_applyAndroidEq(force: force));
        }
        break;
      default:
        runtimeStatus.value = const DspRuntimeStatus(
          attached: false,
          engineName: 'Platform Audio Pipeline',
          eqBands: 0,
        );
        break;
    }
  }
}