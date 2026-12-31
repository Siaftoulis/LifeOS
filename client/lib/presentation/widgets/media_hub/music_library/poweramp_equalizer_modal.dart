import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/audio_dsp_service.dart';
import '../../../../core/music_playback/playback_controller.dart';
import '../../../../core/music_playback/playback_models.dart';
import '../../../../theme/app_skin_manager.dart';
import 'equalizer/eq_not_supported_sheet.dart';
import 'equalizer/eq_painters.dart';
import 'equalizer/eq_presets.dart';
import 'equalizer/poweramp_tone_reverb_view.dart';

export 'equalizer/eq_not_supported_sheet.dart';
export 'equalizer/eq_painters.dart';
export 'equalizer/eq_presets.dart';
export 'equalizer/poweramp_tone_reverb_view.dart';

class PowerampEqualizerModal extends StatefulWidget {
  final bool isEmbedded;
  final int initialMode;

  const PowerampEqualizerModal({
    super.key,
    this.isEmbedded = false,
    this.initialMode = 0,
  });

  static void show(BuildContext context, {int initialMode = 0}) {
    final dsp = AudioDspService.instance;
    if (!dsp.isSupportedOnPlatform) {
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => const EqNotSupportedSheet(),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.88,
        child: PowerampEqualizerModal(initialMode: initialMode),
      ),
    );
  }

  @override
  State<PowerampEqualizerModal> createState() => _PowerampEqualizerModalState();
}

class _PowerampEqualizerModalState extends State<PowerampEqualizerModal> {
  final _dsp = AudioDspService.instance;
  final _faderScrollCtrl = ScrollController();
  StreamSubscription<void>? _dspSub;
  bool _isSyncingFromSelf = false;

  late int _eqMode; // 0 = EQ, 1 = Tone, 2 = Spatial
  late bool _eqEnabled;
  late bool _toneEnabled;
  late bool _limiterEnabled;
  late bool _autoPreamp;
  late List<double> _bands;

  // Fine-grained ValueNotifiers eliminate full-tree rebuilds during drags.
  late final List<ValueNotifier<double>> _bandNotifiers;
  late final ValueNotifier<double> _preampNotifier;
  late final ValueNotifier<double> _bassNotifier;
  late final ValueNotifier<double> _trebleNotifier;
  late final ValueNotifier<double> _spatialNotifier;
  late final ValueNotifier<int> _curveRevision;
  late final ValueNotifier<String> _presetNotifier;
  late final ValueNotifier<int?> _activeBandNotifier; // dragging or sculpting
  late final ValueNotifier<int?> _fineTuneBandNotifier; // tapped label
  late final ValueNotifier<({double start, double end})> _viewportNotifier;

  double _lastScrollOffset = -1;
  bool _crossedZeroThisDrag = false;

  @override
  void initState() {
    super.initState();
    _eqMode = widget.initialMode.clamp(0, 2);
    _eqEnabled = _dsp.enabled;
    _toneEnabled = _dsp.toneEnabled;
    _limiterEnabled = _dsp.limiterEnabled;
    _autoPreamp = _dsp.autoPreamp;
    _bands = List<double>.from(_dsp.bands);
    if (_bands.length < 10) {
      _bands.addAll(List<double>.filled(10 - _bands.length, 0.0));
    }

    _bandNotifiers =
        List<ValueNotifier<double>>.generate(10, (i) => ValueNotifier(_bands[i]));
    _preampNotifier = ValueNotifier(_dsp.preamp);
    _bassNotifier = ValueNotifier(_dsp.bassBoost);
    _trebleNotifier = ValueNotifier(_dsp.trebleBoost);
    _spatialNotifier = ValueNotifier(_dsp.spatial3d);
    _curveRevision = ValueNotifier(0);
    _presetNotifier = ValueNotifier(
      _matchPreset(_bands, _dsp.preamp, _dsp.bassBoost, _dsp.trebleBoost),
    );
    _activeBandNotifier = ValueNotifier(null);
    _fineTuneBandNotifier = ValueNotifier(null);
    _viewportNotifier = ValueNotifier((start: 0.0, end: 1.0));

    _dspSub = _dsp.onDspChanged.listen((_) => _pullFromDsp());
    _faderScrollCtrl.addListener(_onFaderScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onFaderScroll());
  }

  @override
  void dispose() {
    _dspSub?.cancel();
    _dsp.flush();
    _faderScrollCtrl.removeListener(_onFaderScroll);
    _faderScrollCtrl.dispose();
    for (final n in _bandNotifiers) {
      n.dispose();
    }
    _preampNotifier.dispose();
    _bassNotifier.dispose();
    _trebleNotifier.dispose();
    _spatialNotifier.dispose();
    _curveRevision.dispose();
    _presetNotifier.dispose();
    _activeBandNotifier.dispose();
    _fineTuneBandNotifier.dispose();
    _viewportNotifier.dispose();
    super.dispose();
  }

  void _pullFromDsp() {
    if (!mounted || _isSyncingFromSelf) return;
    final boolToggled = _eqEnabled != _dsp.enabled ||
        _toneEnabled != _dsp.toneEnabled ||
        _limiterEnabled != _dsp.limiterEnabled ||
        _autoPreamp != _dsp.autoPreamp;
    bool curveChanged = false;
    for (int i = 0; i < 10; i++) {
      final v = i < _dsp.bands.length ? _dsp.bands[i] : 0.0;
      if ((_bands[i] - v).abs() > 0.001) {
        _bands[i] = v;
        _bandNotifiers[i].value = v;
        curveChanged = true;
      }
    }
    if ((_preampNotifier.value - _dsp.preamp).abs() > 0.001) {
      _preampNotifier.value = _dsp.preamp;
      curveChanged = true;
    }
    if ((_bassNotifier.value - _dsp.bassBoost).abs() > 0.001) {
      _bassNotifier.value = _dsp.bassBoost;
      curveChanged = true;
    }
    if ((_trebleNotifier.value - _dsp.trebleBoost).abs() > 0.001) {
      _trebleNotifier.value = _dsp.trebleBoost;
      curveChanged = true;
    }
    if ((_spatialNotifier.value - _dsp.spatial3d).abs() > 0.001) {
      _spatialNotifier.value = _dsp.spatial3d;
    }
    if (curveChanged || boolToggled) {
      _presetNotifier.value = _matchPreset(
        _bands,
        _preampNotifier.value,
        _bassNotifier.value,
        _trebleNotifier.value,
      );
      _curveRevision.value++;
    }
    if (boolToggled) {
      setState(() {
        _eqEnabled = _dsp.enabled;
        _toneEnabled = _dsp.toneEnabled;
        _limiterEnabled = _dsp.limiterEnabled;
        _autoPreamp = _dsp.autoPreamp;
      });
    }
  }

  void _onFaderScroll() {
    if (!_faderScrollCtrl.hasClients) return;
    final pos = _faderScrollCtrl.position;
    if ((pos.pixels - _lastScrollOffset).abs() < 1.5 &&
        _lastScrollOffset >= 0) {
      return;
    }
    _lastScrollOffset = pos.pixels;
    final total = pos.maxScrollExtent + pos.viewportDimension;
    if (total <= 0) return;
    final start = (pos.pixels / total).clamp(0.0, 1.0);
    final end = ((pos.pixels + pos.viewportDimension) / total).clamp(start, 1.0);
    _viewportNotifier.value = (start: start, end: end);
  }

  List<EqPreset> get _allPresets => [
        ..._dsp.customPresets,
        ...kEqDefaultPresets,
      ];

  String _matchPreset(
    List<double> bands,
    double preamp,
    double bass,
    double treble,
  ) {
    for (final p in _allPresets) {
      var matches = true;
      for (int i = 0; i < bands.length && i < p.bands.length; i++) {
        if ((p.bands[i] - bands[i]).abs() > 0.15) {
          matches = false;
          break;
        }
      }
      if (matches &&
          (p.preamp - preamp).abs() < 0.3 &&
          (p.bassBoost - bass).abs() < 0.05 &&
          (p.trebleBoost - treble).abs() < 0.05) {
        return p.name;
      }
    }
    return 'Custom';
  }

  void _syncDsp({bool deferIo = false}) {
    _isSyncingFromSelf = true;
    try {
      _dsp.updateSettings(
        enabled: _eqEnabled,
        toneEnabled: _toneEnabled,
        limiterEnabled: _limiterEnabled,
        autoPreamp: _autoPreamp,
        preamp: _preampNotifier.value,
        bassBoost: _bassNotifier.value,
        trebleBoost: _trebleNotifier.value,
        spatial3d: _spatialNotifier.value,
        bands: _bands,
        deferIo: deferIo,
      );
    } finally {
      _isSyncingFromSelf = false;
    }
  }

  void _setBandValue(int index, double raw, {bool deferIo = true}) {
    final prev = _bands[index];
    final next = ((raw.clamp(-12.0, 12.0)) * 10).round() / 10.0;
    if ((next - prev).abs() < 0.001) return;
    if (!_crossedZeroThisDrag && ((prev > 0 && next <= 0) || (prev < 0 && next >= 0))) {
      _crossedZeroThisDrag = true;
      HapticFeedback.selectionClick();
    }
    _bands[index] = next;
    _bandNotifiers[index].value = next;
    _presetNotifier.value = 'Custom';
    _curveRevision.value++;
    _syncDsp(deferIo: deferIo);
  }

  void _applyPreset(EqPreset p) {
    HapticFeedback.selectionClick();
    for (int i = 0; i < 10; i++) {
      final v = i < p.bands.length ? p.bands[i].clamp(-12.0, 12.0) : 0.0;
      _bands[i] = v;
      _bandNotifiers[i].value = v;
    }
    _preampNotifier.value = p.preamp.clamp(-12.0, 12.0);
    _bassNotifier.value = p.bassBoost.clamp(0.0, 1.0);
    _trebleNotifier.value = p.trebleBoost.clamp(0.0, 1.0);
    _presetNotifier.value = p.name;
    _curveRevision.value++;
    _syncDsp();
  }

  void _resetEq() {
    HapticFeedback.mediumImpact();
    for (int i = 0; i < 10; i++) {
      _bands[i] = 0.0;
      _bandNotifiers[i].value = 0.0;
    }
    _preampNotifier.value = 0.0;
    _bassNotifier.value = 0.0;
    _trebleNotifier.value = 0.0;
    _spatialNotifier.value = 0.0;
    _presetNotifier.value = 'Flat';
    _fineTuneBandNotifier.value = null;
    _curveRevision.value++;
    _syncDsp();
  }

  void _sculptCurveAt(Offset localPos, Size size, {bool isInitial = false}) {
    if (!_eqEnabled || size.width <= 0 || size.height <= 0) return;
    const padX = 10.0;
    const padY = 12.0;
    final usableW = math.max(1.0, size.width - padX * 2);
    final usableH = math.max(1.0, size.height - padY * 2);

    final xNorm = ((localPos.dx - padX) / usableW).clamp(0.0, 1.0);
    final yNorm = ((localPos.dy - padY) / usableH).clamp(0.0, 1.0);
    final targetDb = (1.0 - yNorm * 2.0) * 12.0;
    final centerIdx = xNorm * 9.0;
    final nearest = centerIdx.round().clamp(0, 9);

    if (isInitial) HapticFeedback.selectionClick();
    _activeBandNotifier.value = nearest;

    // Soft Gaussian bell blending shapes neighboring bands naturally like a
    // mastering parametric curve.
    const sigma = 0.85;
    for (int i = 0; i < 10; i++) {
      final dist = i - centerIdx;
      final weight = math.exp(-(dist * dist) / (2 * sigma * sigma));
      if (weight < 0.14) continue;
      final blended = _bands[i] + (targetDb - _bands[i]) * weight.clamp(0.0, 1.0);
      final rounded = (blended.clamp(-12.0, 12.0) * 10).round() / 10.0;
      if ((rounded - _bands[i]).abs() >= 0.1) {
        _bands[i] = rounded;
        _bandNotifiers[i].value = rounded;
      }
    }
    _presetNotifier.value = 'Custom';
    _curveRevision.value++;
    _syncDsp(deferIo: true);
  }

  String _platformName() {
    if (kIsWeb) return 'Web';
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        return 'Windows';
      case TargetPlatform.android:
        return 'Android';
      case TargetPlatform.linux:
        return 'Linux';
      case TargetPlatform.macOS:
        return 'macOS';
      case TargetPlatform.iOS:
        return 'iOS';
      default:
        return 'Native';
    }
  }

  Future<void> _promptSavePreset(AppSkin skin) async {
    final ctrl = TextEditingController();
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: skin.bg1,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Save Custom Preset',
          style: TextStyle(color: skin.fg, fontSize: 16, fontWeight: FontWeight.bold),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: TextStyle(color: skin.fg),
          decoration: InputDecoration(
            hintText: 'e.g. Headphones Late Night',
            hintStyle: TextStyle(color: skin.textMuted),
            filled: true,
            fillColor: skin.bg0,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: skin.fg.withValues(alpha: 0.14)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: skin.fg.withValues(alpha: 0.14)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: skin.accent),
            ),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: skin.textMuted)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: skin.accent,
              foregroundColor: skin.isDark ? Colors.black : Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == null || saved.isEmpty || !mounted) return;
    await _dsp.saveCustomPreset(
      EqPreset(
        name: saved,
        bands: List<double>.from(_bands),
        preamp: _preampNotifier.value,
        bassBoost: _bassNotifier.value,
        trebleBoost: _trebleNotifier.value,
        isCustom: true,
      ),
    );
    if (!mounted) return;
    _presetNotifier.value = saved;
    HapticFeedback.selectionClick();
  }

  void _showPresetPicker(AppSkin skin) {
    showModalBottomSheet(
      context: context,
      backgroundColor: skin.bg1,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final custom = _dsp.customPresets;
            final current = _presetNotifier.value;
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        color: skin.fg.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                      child: Row(
                        children: [
                          Icon(Icons.graphic_eq_rounded, color: skin.accent, size: 20),
                          const SizedBox(width: 8),
                          Text(
                            'EQ Presets',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () async {
                              Navigator.pop(ctx);
                              await _promptSavePreset(skin);
                            },
                            icon: Icon(Icons.add_rounded, size: 17, color: skin.accent),
                            label: Text(
                              'Save',
                              style: TextStyle(
                                color: skin.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: skin.fg.withValues(alpha: 0.08)),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        children: [
                          if (custom.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                              child: Text(
                                'SAVED PRESETS',
                                style: TextStyle(
                                  color: skin.textMuted,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8,
                                ),
                              ),
                            ),
                            ...custom.map((p) => _buildPresetTile(
                                  p: p,
                                  isSelected: p.name == current,
                                  skin: skin,
                                  onSelect: () {
                                    Navigator.pop(ctx);
                                    _applyPreset(p);
                                  },
                                  onDelete: () async {
                                    await _dsp.deleteCustomPreset(p.name);
                                    if (_presetNotifier.value == p.name) {
                                      _presetNotifier.value = 'Custom';
                                    }
                                    setSheetState(() {});
                                  },
                                )),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                              child: Text(
                                'STUDIO PRESETS',
                                style: TextStyle(
                                  color: skin.textMuted,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8,
                                ),
                              ),
                            ),
                          ],
                          ...kEqDefaultPresets.map((p) => _buildPresetTile(
                                p: p,
                                isSelected: p.name == current,
                                skin: skin,
                                onSelect: () {
                                  Navigator.pop(ctx);
                                  _applyPreset(p);
                                },
                              )),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPresetTile({
    required EqPreset p,
    required bool isSelected,
    required AppSkin skin,
    required VoidCallback onSelect,
    VoidCallback? onDelete,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
      leading: Container(
        width: 56,
        height: 28,
        decoration: BoxDecoration(
          color: skin.bg0,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected
                ? skin.accent.withValues(alpha: 0.65)
                : skin.fg.withValues(alpha: 0.08),
          ),
        ),
        child: CustomPaint(
          painter: EqCurvePainter(
            bands: p.bands,
            enabled: true,
            curveColor: isSelected ? skin.accent : skin.textMuted,
            showFill: true,
            useSpectrumGradient: isSelected,
          ),
        ),
      ),
      title: Text(
        p.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: isSelected ? skin.accent : skin.fg,
          fontSize: 13.5,
          fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      subtitle: Text(
        'Preamp ${p.preamp >= 0 ? '+' : ''}${p.preamp.toStringAsFixed(1)}dB · Bass ${(p.bassBoost * 100).round()}% · Treble ${(p.trebleBoost * 100).round()}%',
        style: TextStyle(color: skin.textMuted, fontSize: 10.5),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSelected)
            Icon(Icons.check_circle_rounded, color: skin.accent, size: 19),
          if (onDelete != null)
            IconButton(
              icon: Icon(Icons.delete_outline_rounded,
                  color: skin.textMuted, size: 18),
              tooltip: 'Delete preset',
              onPressed: onDelete,
            ),
        ],
      ),
      onTap: onSelect,
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final content = Container(
      decoration: BoxDecoration(
        color: skin.bg0,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(widget.isEmbedded ? 0 : 28),
        ),
      ),
      child: Column(
        children: [
          if (!widget.isEmbedded) ...[
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: skin.fg.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ],

          // Sleek, unclipped 3-mode top pill selector
          _buildModeSelector(skin),

          if (_eqMode == 1)
            const Expanded(child: PowerampToneReverbView())
          else if (_eqMode == 2)
            Expanded(child: _buildSpatialModeView(skin))
          else
            Expanded(child: _buildEqualizerTab(skin)),
        ],
      ),
    );

    if (widget.isEmbedded) return content;
    return SafeArea(top: false, child: content);
  }

  Widget _buildModeSelector(AppSkin skin) {
    const modes = [
      (icon: Icons.equalizer_rounded, label: 'EQ'),
      (icon: Icons.album_rounded, label: 'Tone'),
      (icon: Icons.surround_sound_rounded, label: 'Spatial'),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Container(
        height: 40,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: skin.bg1,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
        ),
        child: Row(
          children: List.generate(modes.length, (i) {
            final selected = _eqMode == i;
            final mode = modes[i];
            return Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(17),
                onTap: () {
                  if (_eqMode == i) return;
                  HapticFeedback.selectionClick();
                  setState(() => _eqMode = i);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 170),
                  curve: Curves.easeOutCubic,
                  decoration: BoxDecoration(
                    color: selected
                        ? skin.accent.withValues(alpha: 0.18)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(
                      color: selected
                          ? skin.accent.withValues(alpha: 0.32)
                          : Colors.transparent,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          mode.icon,
                          size: 16,
                          color: selected ? skin.accent : skin.textMuted,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            mode.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected ? skin.accent : skin.textMuted,
                              fontSize: 12,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }

  Widget _buildEqualizerTab(AppSkin skin) {
    final supported = _dsp.isSupportedOnPlatform;
    return Column(
      children: [
        // Ultra-compact title / live readout / precision fine-tune strip
        _buildCompactStatusStrip(skin),

        // Tactile Fader Deck (pinned Preamp + scrollable wide 10-band faders)
        Expanded(
          child: RepaintBoundary(
            child: Opacity(
              opacity: (_eqEnabled && supported) ? 1.0 : 0.42,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
                child: Row(
                  children: [
                    _buildPreampColumn(skin),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final bandWidth =
                              math.max(44.0, constraints.maxWidth / 10.0);
                          return ListView.builder(
                            controller: _faderScrollCtrl,
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            itemCount: 10,
                            itemExtent: bandWidth,
                            itemBuilder: (_, index) =>
                                _buildBandFader(index, skin),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // Interactive Frequency Response Curve (drag directly to sculpt!)
        _buildInteractiveCurveCard(skin),

        // Bottom Control Deck: preset pill + menu + EQ/Tone/Limit pills + Bass/Treble knobs
        _buildControlDeck(skin),
      ],
    );
  }

  Widget _buildCompactStatusStrip(AppSkin skin) {
    return SizedBox(
      height: 36,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: ValueListenableBuilder<int?>(
          valueListenable: _activeBandNotifier,
          builder: (_, activeIdx, __) {
            if (activeIdx != null) {
              return ValueListenableBuilder<double>(
                valueListenable: _bandNotifiers[activeIdx],
                builder: (_, val, __) {
                  final bandColor = eqBandColorAt(activeIdx / 9.0, skin);
                  return Row(
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: bandColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: bandColor.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Text(
                            '${kEqBandFrequencies[activeIdx]} Hz · ${val >= 0 ? '+' : ''}${val.toStringAsFixed(1)} dB',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: bandColor,
                              fontSize: 11.5,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Double-tap to zero',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            color: skin.textMuted,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              );
            }

            return ValueListenableBuilder<int?>(
              valueListenable: _fineTuneBandNotifier,
              builder: (_, fineIdx, __) {
                if (fineIdx != null) {
                  return ValueListenableBuilder<double>(
                    valueListenable: _bandNotifiers[fineIdx],
                    builder: (_, val, __) {
                      final bandColor = eqBandColorAt(fineIdx / 9.0, skin);
                      return Row(
                        children: [
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${kEqBandFrequencies[fineIdx]} Hz',
                                    style: TextStyle(
                                      color: bandColor,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _buildMiniNudgeBtn(
                                    label: '−0.5',
                                    skin: skin,
                                    onTap: _eqEnabled
                                        ? () {
                                            HapticFeedback.selectionClick();
                                            _setBandValue(fineIdx, val - 0.5, deferIo: false);
                                          }
                                        : null,
                                  ),
                                  const SizedBox(width: 4),
                                  SizedBox(
                                    width: 52,
                                    child: Text(
                                      '${val >= 0 ? '+' : ''}${val.toStringAsFixed(1)}',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: skin.fg,
                                        fontSize: 12,
                                        fontFamily: 'monospace',
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  _buildMiniNudgeBtn(
                                    label: '+0.5',
                                    skin: skin,
                                    onTap: _eqEnabled
                                        ? () {
                                            HapticFeedback.selectionClick();
                                            _setBandValue(fineIdx, val + 0.5, deferIo: false);
                                          }
                                        : null,
                                  ),
                                  const SizedBox(width: 4),
                                  _buildMiniNudgeBtn(
                                    label: '0',
                                    skin: skin,
                                    onTap: _eqEnabled
                                        ? () {
                                            HapticFeedback.selectionClick();
                                            _setBandValue(fineIdx, 0.0, deferIo: false);
                                          }
                                        : null,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: skin.textMuted,
                            ),
                            onPressed: () => _fineTuneBandNotifier.value = null,
                          ),
                        ],
                      );
                    },
                  );
                }

                return ValueListenableBuilder<int>(
                  valueListenable: _curveRevision,
                  builder: (_, __, ___) {
                    final offset = _dsp.autoPreampOffset;
                    final showAuto = _autoPreamp && offset < -0.1;
                    return Row(
                      children: [
                        Expanded(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  'LIFEOS EQUALIZER',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.fg.withValues(alpha: 0.90),
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.7,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 7),
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _eqEnabled ? skin.green : skin.textMuted,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  _eqEnabled ? _platformName() : 'Bypass',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (showAuto)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: skin.yellow.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: skin.yellow.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Text(
                              'Auto ${offset.toStringAsFixed(1)}dB',
                              maxLines: 1,
                              style: TextStyle(
                                color: skin.yellow,
                                fontSize: 9.5,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          )
                        else
                          Text(
                            'Tap Hz to tune',
                            maxLines: 1,
                            style: TextStyle(
                              color: skin.textMuted.withValues(alpha: 0.72),
                              fontSize: 9.5,
                            ),
                          ),
                      ],
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildMiniNudgeBtn({
    required String label,
    required AppSkin skin,
    VoidCallback? onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: skin.bg1,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: skin.fg.withValues(alpha: 0.12)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: skin.fg,
            fontSize: 10.5,
            fontFamily: 'monospace',
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildPreampColumn(AppSkin skin) {
    return RepaintBoundary(
      child: Container(
        width: 58,
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: skin.bg1,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: skin.fg.withValues(alpha: 0.07)),
        ),
        child: _VerticalCapsuleFader(
          label: 'Preamp',
          valueNotifier: _preampNotifier,
          secondaryRevision: _curveRevision,
          secondaryValueProvider: () =>
              _autoPreamp ? _dsp.effectivePreamp : null,
          color: skin.accent,
          skin: skin,
          enabled: _eqEnabled,
          fillFromCenter: true,
          onChanged: (next) {
            _presetNotifier.value = 'Custom';
            _curveRevision.value++;
            _syncDsp(deferIo: true);
          },
          onChangeEnd: () => _dsp.flush(),
          onReset: () {
            HapticFeedback.selectionClick();
            _preampNotifier.value = 0.0;
            _presetNotifier.value = 'Custom';
            _curveRevision.value++;
            _syncDsp();
          },
        ),
      ),
    );
  }

  Widget _buildBandFader(int index, AppSkin skin) {
    final color = eqBandColorAt(index / 9.0, skin);
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: _VerticalCapsuleFader(
          label: kEqBandFrequencies[index],
          valueNotifier: _bandNotifiers[index],
          color: color,
          skin: skin,
          enabled: _eqEnabled,
          onDragStateChanged: (dragging) {
            if (dragging) {
              _crossedZeroThisDrag = false;
              _activeBandNotifier.value = index;
            } else if (_activeBandNotifier.value == index) {
              _activeBandNotifier.value = null;
            }
          },
          onChanged: (next) => _setBandValue(index, next, deferIo: true),
          onChangeEnd: () => _dsp.flush(),
          onReset: () {
            HapticFeedback.selectionClick();
            _setBandValue(index, 0.0, deferIo: false);
          },
          onLabelTap: () {
            HapticFeedback.selectionClick();
            _fineTuneBandNotifier.value =
                _fineTuneBandNotifier.value == index ? null : index;
          },
        ),
      ),
    );
  }

  Widget _buildInteractiveCurveCard(AppSkin skin) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = Size(constraints.maxWidth, 78);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: _eqEnabled
                  ? (d) => _sculptCurveAt(d.localPosition, size, isInitial: true)
                  : null,
              onPanUpdate: _eqEnabled
                  ? (d) => _sculptCurveAt(d.localPosition, size)
                  : null,
              onPanEnd: _eqEnabled
                  ? (_) {
                      _activeBandNotifier.value = null;
                      _dsp.flush();
                    }
                  : null,
              onPanCancel: () {
                _activeBandNotifier.value = null;
                _dsp.flush();
              },
              child: Container(
                height: size.height,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: skin.bg1,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: skin.fg.withValues(alpha: 0.08)),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ValueListenableBuilder<({double start, double end})>(
                      valueListenable: _viewportNotifier,
                      builder: (_, vp, __) => ValueListenableBuilder<int>(
                        valueListenable: _curveRevision,
                        builder: (_, __, ___) => ValueListenableBuilder<int?>(
                          valueListenable: _activeBandNotifier,
                          builder: (_, activeIdx, __) => CustomPaint(
                            painter: EqCurvePainter(
                              bands: List<double>.from(_bands),
                              enabled: _eqEnabled,
                              viewportStart: vp.start,
                              viewportEnd: vp.end,
                              showGrid: true,
                              showFill: true,
                              showNodes: true,
                              useSpectrumGradient: true,
                              activeBandIndex: activeIdx,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 10,
                      top: 6,
                      child: IgnorePointer(
                        child: Text(
                          'Drag to sculpt',
                          style: TextStyle(
                            color: skin.textMuted.withValues(alpha: 0.45),
                            fontSize: 9,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildControlDeck(AppSkin skin) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: skin.bg1,
        border: Border(
          top: BorderSide(color: skin.fg.withValues(alpha: 0.07)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Preset selector pill + Quick actions menu
          Row(
            children: [
              Expanded(
                child: ValueListenableBuilder<String>(
                  valueListenable: _presetNotifier,
                  builder: (_, presetName, __) => InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => _showPresetPicker(skin),
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: skin.bg0,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: skin.fg.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 15,
                            color: skin.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              presetName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: skin.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Equalizer actions',
                color: skin.bg1,
                icon: Icon(
                  Icons.more_vert_rounded,
                  color: skin.fg.withValues(alpha: 0.85),
                  size: 21,
                ),
                constraints: const BoxConstraints(minWidth: 190),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: skin.fg.withValues(alpha: 0.10)),
                ),
                onSelected: (action) async {
                  switch (action) {
                    case 'auto_preamp':
                      HapticFeedback.selectionClick();
                      setState(() => _autoPreamp = !_autoPreamp);
                      _curveRevision.value++;
                      _syncDsp();
                      break;
                    case 'save':
                      await _promptSavePreset(skin);
                      break;
                    case 'reset':
                      _resetEq();
                      break;
                    case 'tone':
                      setState(() => _eqMode = 1);
                      break;
                    case 'spatial':
                      setState(() => _eqMode = 2);
                      break;
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'auto_preamp',
                    child: Row(
                      children: [
                        Icon(
                          _autoPreamp
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded,
                          size: 18,
                          color: _autoPreamp ? skin.accent : skin.textMuted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Auto-Preamp (Anti-Clip)',
                            style: TextStyle(color: skin.fg, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'save',
                    child: Row(
                      children: [
                        Icon(Icons.bookmark_add_outlined,
                            size: 18, color: skin.accent),
                        const SizedBox(width: 10),
                        Text('Save Custom Preset…',
                            style: TextStyle(color: skin.fg, fontSize: 13)),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'reset',
                    child: Row(
                      children: [
                        Icon(Icons.refresh_rounded,
                            size: 18, color: skin.textMuted),
                        const SizedBox(width: 10),
                        Text('Reset EQ to Flat',
                            style: TextStyle(color: skin.fg, fontSize: 13)),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'tone',
                    child: Row(
                      children: [
                        Icon(Icons.album_rounded,
                            size: 18, color: skin.textMuted),
                        const SizedBox(width: 10),
                        Text('Tone & Reverb',
                            style: TextStyle(color: skin.fg, fontSize: 13)),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'spatial',
                    child: Row(
                      children: [
                        Icon(Icons.surround_sound_rounded,
                            size: 18, color: skin.textMuted),
                        const SizedBox(width: 10),
                        Text('Spatial & Automix',
                            style: TextStyle(color: skin.fg, fontSize: 13)),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),

          const SizedBox(height: 10),

          // Left stacked toggle pills + Right generous Bass & Treble dials
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildCompactTogglePill(
                    label: 'EQ',
                    active: _eqEnabled,
                    skin: skin,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _eqEnabled = !_eqEnabled);
                      _curveRevision.value++;
                      _syncDsp();
                    },
                  ),
                  const SizedBox(height: 6),
                  _buildCompactTogglePill(
                    label: 'Tone',
                    active: _eqEnabled && _toneEnabled,
                    skin: skin,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _toneEnabled = !_toneEnabled);
                      _syncDsp();
                    },
                  ),
                  const SizedBox(height: 6),
                  _buildCompactTogglePill(
                    label: 'Limit',
                    active: _eqEnabled && _limiterEnabled,
                    skin: skin,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _limiterEnabled = !_limiterEnabled);
                      _syncDsp();
                    },
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Opacity(
                  opacity: (_eqEnabled && _toneEnabled) ? 1.0 : 0.38,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _IsolatedToneKnob(
                          label: 'Bass',
                          notifier: _bassNotifier,
                          color: skin.aqua,
                          skin: skin,
                          enabled: _eqEnabled && _toneEnabled,
                          onChanged: () {
                            _presetNotifier.value = 'Custom';
                            _syncDsp(deferIo: true);
                          },
                          onChangeEnd: () => _dsp.flush(),
                        ),
                        const SizedBox(width: 14),
                        _IsolatedToneKnob(
                          label: 'Treble',
                          notifier: _trebleNotifier,
                          color: skin.yellow,
                          skin: skin,
                          enabled: _eqEnabled && _toneEnabled,
                          onChanged: () {
                            _presetNotifier.value = 'Custom';
                            _syncDsp(deferIo: true);
                          },
                          onChangeEnd: () => _dsp.flush(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCompactTogglePill({
    required String label,
    required bool active,
    required AppSkin skin,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 72,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? skin.accent.withValues(alpha: 0.20) : skin.bg0,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active
                ? skin.accent.withValues(alpha: 0.75)
                : skin.fg.withValues(alpha: 0.12),
            width: 1.1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active
                    ? skin.accent
                    : skin.textMuted.withValues(alpha: 0.45),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: active ? skin.accent : skin.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpatialModeView(AppSkin skin) {
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      child: Column(
        children: [
          _buildLiveFxStatusCard(skin),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: skin.bg1,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: skin.fg.withValues(alpha: 0.07)),
            ),
            child: ValueListenableBuilder<double>(
              valueListenable: _spatialNotifier,
              builder: (_, val, __) => Column(
                children: [
                  Row(
                    children: [
                      Icon(Icons.surround_sound_rounded,
                          color: skin.accent, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'SPATIAL 3D SOUNDSTAGE',
                              style: TextStyle(
                                color: skin.fg,
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                              ),
                            ),
                            Text(
                              'Stereo width & acoustic immersion',
                              style: TextStyle(
                                color: skin.textMuted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        '${(val * 100).round()}%',
                        style: TextStyle(
                          color: skin.accent,
                          fontSize: 15,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  RepaintBoundary(
                    child: GestureDetector(
                      onVerticalDragUpdate: (d) {
                        final next =
                            (val - (d.primaryDelta ?? 0) / 140.0).clamp(0.0, 1.0);
                        _spatialNotifier.value = next;
                        _syncDsp(deferIo: true);
                      },
                      onVerticalDragEnd: (_) => _dsp.flush(),
                      onDoubleTap: () {
                        HapticFeedback.selectionClick();
                        _spatialNotifier.value = 0.0;
                        _syncDsp();
                      },
                      child: SizedBox(
                        width: 108,
                        height: 108,
                        child: CustomPaint(
                          painter: KnobDialPainter(
                            fraction: val,
                            color: skin.accent,
                            backgroundColor:
                                skin.isOled ? const Color(0xFF141414) : skin.bg2,
                            showTicks: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3.5,
                      activeTrackColor: skin.accent,
                      inactiveTrackColor: skin.fg.withValues(alpha: 0.14),
                      thumbColor: skin.accent,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 7),
                    ),
                    child: Slider(
                      value: val,
                      min: 0.0,
                      max: 1.0,
                      onChanged: (v) {
                        _spatialNotifier.value = v;
                        _syncDsp(deferIo: true);
                      },
                      onChangeEnd: (_) => _dsp.flush(),
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 14),

          // Interactive Headroom Guard: Limiter + Auto-Preamp switches
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
            decoration: BoxDecoration(
              color: skin.bg1,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: skin.fg.withValues(alpha: 0.07)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(Icons.shield_rounded,
                        color: _limiterEnabled ? skin.green : skin.textMuted,
                        size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Dynamic Limiter',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          ValueListenableBuilder<DspRuntimeStatus>(
                            valueListenable: AudioDspService.instance.runtimeStatus,
                            builder: (_, st, __) {
                              final unavailable = st.attached && !st.dynamicsActive;
                              return Text(
                                unavailable
                                    ? 'Unavailable on legacy 5-band fallback engine'
                                    : (_limiterEnabled
                                        ? 'Active (-0.5 dBFS peak guard, zero compression below threshold)'
                                        : 'Bypassed — high boosts may clip loud tracks'),
                                style: TextStyle(
                                  color: unavailable ? skin.orange : skin.textMuted,
                                  fontSize: 10.5,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: _limiterEnabled,
                      activeThumbColor: skin.accent,
                      onChanged: (v) {
                        HapticFeedback.selectionClick();
                        setState(() => _limiterEnabled = v);
                        _syncDsp();
                      },
                    ),
                  ],
                ),
                Divider(height: 14, color: skin.fg.withValues(alpha: 0.07)),
                Row(
                  children: [
                    Icon(Icons.auto_fix_high_rounded,
                        color: _autoPreamp ? skin.yellow : skin.textMuted,
                        size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Auto-Preamp Compensation',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          ValueListenableBuilder<int>(
                            valueListenable: _curveRevision,
                            builder: (_, __, ___) => Text(
                              _autoPreamp
                                  ? 'Offsetting peak boost (${_dsp.autoPreampOffset.toStringAsFixed(1)} dB)'
                                  : 'Off — full manual preamp gain (no hidden ducking)',
                              style: TextStyle(color: skin.textMuted, fontSize: 10.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: _autoPreamp,
                      activeThumbColor: skin.accent,
                      onChanged: (v) {
                        HapticFeedback.selectionClick();
                        setState(() => _autoPreamp = v);
                        _curveRevision.value++;
                        _syncDsp();
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Automix & Track Transitions card
          ListenableBuilder(
            listenable: PlaybackController.instance,
            builder: (context, _) {
              final pc = PlaybackController.instance;
              final mode = pc.transitionMode;
              final modeOptions = [
                (
                  mode: PlaybackTransitionMode.gapless,
                  label: 'Gapless',
                  icon: Icons.flash_on_rounded,
                ),
                (
                  mode: PlaybackTransitionMode.smooth,
                  label: 'Smooth',
                  icon: Icons.waves_rounded,
                ),
                (
                  mode: PlaybackTransitionMode.automix,
                  label: 'Automix DJ',
                  icon: Icons.auto_awesome_rounded,
                ),
              ];
              final subtitle = switch (mode) {
                PlaybackTransitionMode.gapless =>
                  '0ms seamless switch — zero silence between tracks',
                PlaybackTransitionMode.smooth =>
                  '${pc.crossfadeDuration}s Equal-Power volume crossfade',
                PlaybackTransitionMode.automix =>
                  '${pc.crossfadeDuration}s S-curve + DJ bass-swap',
              };
              return Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: skin.bg1,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: mode == PlaybackTransitionMode.automix
                        ? skin.accent.withValues(alpha: 0.35)
                        : skin.fg.withValues(alpha: 0.07),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_mode_rounded,
                            color: skin.accent, size: 21),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Automix & Track Transitions',
                                style: TextStyle(
                                  color: skin.fg,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                subtitle,
                                style: TextStyle(
                                  color: skin.textMuted,
                                  fontSize: 10.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (kIsWeb) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(
                          color: skin.bg2.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: skin.fg.withValues(alpha: 0.08)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.info_outline_rounded,
                                size: 15, color: skin.textMuted),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Dual-deck Automix transitions are supported in the native Android and Desktop apps.',
                                style: TextStyle(
                                  color: skin.textMuted,
                                  fontSize: 11,
                                  height: 1.3,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      children: modeOptions.map((opt) {
                        final selected = mode == opt.mode;
                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => pc.setTransitionMode(opt.mode),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 170),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 9),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? skin.accent.withValues(alpha: 0.18)
                                      : skin.bg0.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: selected
                                        ? skin.accent
                                        : skin.fg.withValues(alpha: 0.09),
                                  ),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      opt.icon,
                                      size: 16,
                                      color: selected
                                          ? skin.accent
                                          : skin.textMuted,
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      opt.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color:
                                            selected ? skin.accent : skin.fg,
                                        fontSize: 10.5,
                                        fontWeight: selected
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    if (mode != PlaybackTransitionMode.gapless) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Text('Blend Duration',
                              style: TextStyle(
                                  color: skin.textMuted, fontSize: 11)),
                          const Spacer(),
                          Text('${pc.crossfadeDuration} sec',
                              style: TextStyle(
                                  color: skin.accent,
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.bold)),
                        ],
                      ),
                      Slider(
                        value: pc.crossfadeDuration.clamp(1, 12).toDouble(),
                        min: 1.0,
                        max: 12.0,
                        divisions: 11,
                        activeColor: skin.accent,
                        inactiveColor: skin.fg.withValues(alpha: 0.14),
                        onChanged: (v) => pc.setCrossfadeDuration(v.round()),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Quick DJ Blend on Skip',
                                  style: TextStyle(
                                    color: skin.fg,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  '2.2s smooth bass-swap blend when next track is pre-buffered',
                                  style: TextStyle(
                                    color: skin.textMuted,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: pc.djTransitions,
                            activeThumbColor: skin.accent,
                            onChanged: (v) => pc.setDjTransitions(v),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    _buildLiveMixerMonitor(skin, pc),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLiveFxStatusCard(AppSkin skin) {
    return ValueListenableBuilder<DspRuntimeStatus>(
      valueListenable: AudioDspService.instance.runtimeStatus,
      builder: (_, st, __) {
        final isLive = st.attached;
        final statusColor = isLive ? skin.green : skin.yellow;
        final sessionLabel = st.sessionIds.isNotEmpty
            ? ' · Session #${st.sessionIds.join(', #')}'
            : '';

        Widget pill(String label, bool active) {
          final c = active ? skin.accent : skin.textMuted;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
            decoration: BoxDecoration(
              color: active ? c.withValues(alpha: 0.16) : skin.bg0,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: active
                    ? c.withValues(alpha: 0.55)
                    : skin.fg.withValues(alpha: 0.10),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: active ? c : skin.textMuted.withValues(alpha: 0.72),
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          );
        }

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: skin.bg1,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: statusColor.withValues(alpha: 0.30)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: statusColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${isLive ? 'LIVE FX' : 'STANDBY'} · ${st.engineName}$sessionLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  pill('${st.eqBands}-Band EQ', isLive && _dsp.enabled),
                  pill(
                    st.virtualizerActive
                        ? '3D ${st.virtualizerStrength}%'
                        : '3D Off',
                    st.virtualizerActive,
                  ),
                  pill('Limiter', st.limiterActive),
                  pill(
                    st.bassBoostActive
                        ? 'Bass ${st.bassBoostStrength}%'
                        : 'Bass FX',
                    st.bassBoostActive,
                  ),
                  if (st.reverbActive) pill('Reverb', true),
                ],
              ),
              if (st.lastError.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'FX note: ${st.lastError}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: skin.orange, fontSize: 10),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildLiveMixerMonitor(AppSkin skin, PlaybackController pc) {
    return ValueListenableBuilder<MixTelemetry>(
      valueListenable: pc.mixTelemetry,
      builder: (context, mx, _) {
        final active = mx.isMixing;
        final pct = (mx.progress * 100).round();

        Widget bandBar(String label, double db, Color color) {
          // Map -26..0 dB to 0.08..1.0 bar height/width ratio
          final frac = ((db + 26.0) / 26.0).clamp(0.08, 1.0);
          return Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: skin.textMuted,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      db <= -0.5 ? '${db.round()}dB' : '0dB',
                      style: TextStyle(
                        color: skin.fg.withValues(alpha: 0.78),
                        fontSize: 8.5,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: Container(
                    height: 5,
                    color: skin.fg.withValues(alpha: 0.10),
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: frac,
                      child: Container(color: color),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: skin.bg0.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: active
                  ? skin.accent.withValues(alpha: 0.50)
                  : skin.fg.withValues(alpha: 0.08),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    active ? Icons.graphic_eq_rounded : Icons.tune_rounded,
                    size: 14,
                    color: active ? skin.accent : skin.textMuted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      active
                          ? 'MIXING $pct% · ${mx.planLabel}'
                          : (mx.isPreparing
                              ? mx.planLabel
                              : 'Dual-Deck Isolator Ready'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? skin.accent : skin.fg,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Crossfader deck balance bar
              Row(
                children: [
                  Text(
                    'OUT ${(mx.gainOut * 100).round()}%',
                    style: TextStyle(
                      color: skin.textMuted,
                      fontSize: 9.5,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        height: 6,
                        color: skin.fg.withValues(alpha: 0.10),
                        child: Row(
                          children: [
                            if ((mx.gainOut * 100).round() > 0)
                              Expanded(
                                flex: (mx.gainOut * 100).round().clamp(1, 100),
                                child: Container(
                                  color: skin.orange.withValues(alpha: 0.85),
                                ),
                              ),
                            if ((mx.gainIn * 100).round() > 0)
                              Expanded(
                                flex: (mx.gainIn * 100).round().clamp(1, 100),
                                child: Container(color: skin.accent),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'IN ${(mx.gainIn * 100).round()}%',
                    style: TextStyle(
                      color: skin.accent,
                      fontSize: 9.5,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Live 3-band EQ isolator attenuation bars for outgoing & incoming decks
              Text(
                'DECK OUT ISOLATOR',
                style: TextStyle(
                  color: skin.textMuted.withValues(alpha: 0.72),
                  fontSize: 8.5,
                  letterSpacing: 0.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  bandBar('LOW', mx.outLowDb, skin.orange),
                  const SizedBox(width: 8),
                  bandBar('MID', mx.outMidDb, skin.yellow),
                  const SizedBox(width: 8),
                  bandBar('HI', mx.outHighDb, skin.aqua),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'DECK IN ISOLATOR',
                style: TextStyle(
                  color: skin.textMuted.withValues(alpha: 0.72),
                  fontSize: 8.5,
                  letterSpacing: 0.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  bandBar('LOW', mx.inLowDb, skin.accent),
                  const SizedBox(width: 8),
                  bandBar('MID', mx.inMidDb, skin.green),
                  const SizedBox(width: 8),
                  bandBar('HI', mx.inHighDb, skin.aqua),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: (active || mx.isPreparing)
                      ? null
                      : () async {
                          HapticFeedback.mediumImpact();
                          String? err;
                          try {
                            err = await pc.mixNextNow();
                          } catch (e) {
                            err = 'Could not start DJ mix: $e';
                          }
                          if (err != null && context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(err)),
                            );
                          }
                        },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: skin.accent,
                    side: BorderSide(color: skin.accent.withValues(alpha: 0.5)),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: mx.isPreparing
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: skin.accent,
                          ),
                        )
                      : const Icon(Icons.shuffle_on_rounded, size: 16),
                  label: Text(
                    active
                        ? 'Mixing Live…'
                        : (mx.isPreparing
                            ? 'Buffering Deck B…'
                            : 'Mix Next Track Now (DJ Test)'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Isolated vertical tactile capsule fader widget using relative delta dragging
/// so fingers never accidentally jump a band on initial touch.
class _VerticalCapsuleFader extends StatefulWidget {
  final String label;
  final ValueNotifier<double> valueNotifier;
  final ValueListenable<int>? secondaryRevision;
  final double? Function()? secondaryValueProvider;
  final Color color;
  final AppSkin skin;
  final bool enabled;
  final bool fillFromCenter;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;
  final VoidCallback onReset;
  final ValueChanged<bool>? onDragStateChanged;
  final VoidCallback? onLabelTap;

  const _VerticalCapsuleFader({
    required this.label,
    required this.valueNotifier,
    this.secondaryRevision,
    this.secondaryValueProvider,
    required this.color,
    required this.skin,
    required this.enabled,
    this.fillFromCenter = false,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onReset,
    this.onDragStateChanged,
    this.onLabelTap,
  });

  @override
  State<_VerticalCapsuleFader> createState() => _VerticalCapsuleFaderState();
}

class _VerticalCapsuleFaderState extends State<_VerticalCapsuleFader> {
  bool _dragging = false;

  void _setDragging(bool v) {
    if (_dragging == v) return;
    setState(() => _dragging = v);
    widget.onDragStateChanged?.call(v);
  }

  @override
  Widget build(BuildContext context) {
    final skin = widget.skin;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final railHeight = math.max(60.0, constraints.maxHeight - 44.0);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: widget.enabled
                    ? (_) => _setDragging(true)
                    : null,
                onVerticalDragUpdate: widget.enabled
                    ? (d) {
                        final deltaDb = -(d.primaryDelta ?? 0) / railHeight * 24.0;
                        final next =
                            (widget.valueNotifier.value + deltaDb).clamp(-12.0, 12.0);
                        widget.valueNotifier.value = (next * 10).round() / 10.0;
                        widget.onChanged(widget.valueNotifier.value);
                      }
                    : null,
                onVerticalDragEnd: widget.enabled
                    ? (_) {
                        _setDragging(false);
                        widget.onChangeEnd();
                      }
                    : null,
                onVerticalDragCancel: () {
                  _setDragging(false);
                  widget.onChangeEnd();
                },
                onDoubleTap: widget.enabled ? widget.onReset : null,
                child: ValueListenableBuilder<double>(
                  valueListenable: widget.valueNotifier,
                  builder: (_, val, __) {
                    if (widget.secondaryRevision != null &&
                        widget.secondaryValueProvider != null) {
                      return ValueListenableBuilder<int>(
                        valueListenable: widget.secondaryRevision!,
                        builder: (_, __, ___) => CustomPaint(
                          size: Size(constraints.maxWidth, constraints.maxHeight),
                          painter: EqFaderPainter(
                            value: val,
                            activeColor: widget.color,
                            skin: skin,
                            enabled: widget.enabled,
                            isDragging: _dragging,
                            fillFromCenter: widget.fillFromCenter,
                            secondaryMarker: widget.secondaryValueProvider!(),
                          ),
                        ),
                      );
                    }
                    return CustomPaint(
                      size: Size(constraints.maxWidth, constraints.maxHeight),
                      painter: EqFaderPainter(
                        value: val,
                        activeColor: widget.color,
                        skin: skin,
                        enabled: widget.enabled,
                        isDragging: _dragging,
                        fillFromCenter: widget.fillFromCenter,
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: widget.onLabelTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
            child: ValueListenableBuilder<double>(
              valueListenable: widget.valueNotifier,
              builder: (_, val, __) {
                Widget buildFooter() {
                  final boosted = val.abs() > 0.1;
                  final secVal = widget.secondaryValueProvider?.call();
                  final showSec = secVal != null && (secVal - val).abs() > 0.15;
                  final displayNum = showSec ? secVal : val;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.label,
                        maxLines: 1,
                        style: TextStyle(
                          color: _dragging ? widget.color : skin.fg,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        displayNum.toStringAsFixed(1),
                        maxLines: 1,
                        style: TextStyle(
                          color: showSec
                              ? skin.yellow
                              : (_dragging || boosted
                                  ? widget.color
                                  : skin.textMuted),
                          fontSize: 9.5,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  );
                }

                if (widget.secondaryRevision != null &&
                    widget.secondaryValueProvider != null) {
                  return ValueListenableBuilder<int>(
                    valueListenable: widget.secondaryRevision!,
                    builder: (_, __, ___) => buildFooter(),
                  );
                }
                return buildFooter();
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// Isolated Bass/Treble rotary dial with percentage readout, double-tap reset,
/// and fine ±5% step buttons.
class _IsolatedToneKnob extends StatefulWidget {
  final String label;
  final ValueNotifier<double> notifier;
  final Color color;
  final AppSkin skin;
  final bool enabled;
  final VoidCallback onChanged;
  final VoidCallback onChangeEnd;

  const _IsolatedToneKnob({
    required this.label,
    required this.notifier,
    required this.color,
    required this.skin,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
  });

  @override
  State<_IsolatedToneKnob> createState() => _IsolatedToneKnobState();
}

class _IsolatedToneKnobState extends State<_IsolatedToneKnob> {
  bool _dragging = false;

  void _step(double delta) {
    if (!widget.enabled) return;
    HapticFeedback.selectionClick();
    final next = (widget.notifier.value + delta).clamp(0.0, 1.0);
    widget.notifier.value = (next * 100).round() / 100.0;
    widget.onChanged();
    widget.onChangeEnd();
  }

  @override
  Widget build(BuildContext context) {
    final skin = widget.skin;
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: widget.notifier,
        builder: (_, val, __) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  widget.label,
                  style: TextStyle(
                    color: _dragging ? widget.color : skin.fg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '+${(val * 10.5).toStringAsFixed(1)} dB',
                  style: TextStyle(
                    color: _dragging || val > 0.01
                        ? widget.color
                        : skin.textMuted,
                    fontSize: 11,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _miniStep(Icons.remove_rounded, () => _step(-0.05), skin),
                    const SizedBox(width: 4),
                    _miniStep(Icons.add_rounded, () => _step(0.05), skin),
                  ],
                ),
              ],
            ),
            const SizedBox(width: 8),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: widget.enabled
                  ? (_) => setState(() => _dragging = true)
                  : null,
              onVerticalDragUpdate: widget.enabled
                  ? (d) {
                      final next = (widget.notifier.value -
                              (d.primaryDelta ?? 0) / 140.0)
                          .clamp(0.0, 1.0);
                      widget.notifier.value = (next * 100).round() / 100.0;
                      widget.onChanged();
                    }
                  : null,
              onVerticalDragEnd: widget.enabled
                  ? (_) {
                      setState(() => _dragging = false);
                      widget.onChangeEnd();
                    }
                  : null,
              onVerticalDragCancel: () {
                setState(() => _dragging = false);
                widget.onChangeEnd();
              },
              onDoubleTap: widget.enabled
                  ? () {
                      HapticFeedback.selectionClick();
                      widget.notifier.value = 0.0;
                      widget.onChanged();
                      widget.onChangeEnd();
                    }
                  : null,
              child: SizedBox(
                width: 64,
                height: 64,
                child: CustomPaint(
                  painter: KnobDialPainter(
                    fraction: val,
                    color: widget.color,
                    backgroundColor:
                        skin.isOled ? const Color(0xFF141414) : skin.bg2,
                    showTicks: false,
                    isDragging: _dragging,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _miniStep(IconData icon, VoidCallback onTap, AppSkin skin) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: widget.enabled ? onTap : null,
      child: Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          color: skin.bg0,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: skin.fg.withValues(alpha: 0.12)),
        ),
        child: Icon(icon, size: 13, color: skin.textMuted),
      ),
    );
  }
}
