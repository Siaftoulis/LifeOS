import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../../core/audio_dsp_service.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'eq_painters.dart';

/// Smooth, skin-reactive Tone (Bass/Treble Shelf EQ) & Room Reverb view with
/// live AudioDspService synchronization and isolated RepaintBoundary dials.
class PowerampToneReverbView extends StatefulWidget {
  const PowerampToneReverbView({super.key});

  @override
  State<PowerampToneReverbView> createState() => _PowerampToneReverbViewState();
}

class _PowerampToneReverbViewState extends State<PowerampToneReverbView> {
  final _dsp = AudioDspService.instance;
  StreamSubscription<void>? _dspSub;
  bool _isSyncingFromSelf = false;

  late bool _eqEnabled;
  late bool _toneEnabled;
  late bool _reverbEnabled;
  late String _preset;

  late final ValueNotifier<double> _bass;
  late final ValueNotifier<double> _treble;
  late final ValueNotifier<double> _damp;
  late final ValueNotifier<double> _filter;
  late final ValueNotifier<double> _fade;
  late final ValueNotifier<double> _preDelay;
  late final ValueNotifier<double> _preDelayMix;
  late final ValueNotifier<double> _size;
  late final ValueNotifier<double> _mix;
  late final ValueNotifier<String> _presetLabel;

  @override
  void initState() {
    super.initState();
    _eqEnabled = _dsp.enabled;
    _toneEnabled = _dsp.toneEnabled;
    _reverbEnabled = _dsp.reverbEnabled;
    _preset = _dsp.reverbPreset;
    _bass = ValueNotifier(_dsp.bassBoost);
    _treble = ValueNotifier(_dsp.trebleBoost);
    _damp = ValueNotifier(_dsp.reverbDamp);
    _filter = ValueNotifier(_dsp.reverbFilter);
    _fade = ValueNotifier(_dsp.reverbFade);
    _preDelay = ValueNotifier(_dsp.reverbPreDelay);
    _preDelayMix = ValueNotifier(_dsp.reverbPreDelayMix);
    _size = ValueNotifier(_dsp.reverbSize);
    _mix = ValueNotifier(_dsp.reverbMix);
    _presetLabel = ValueNotifier(_preset);
    _dspSub = _dsp.onDspChanged.listen((_) => _pullFromDsp());
  }

  @override
  void dispose() {
    _dspSub?.cancel();
    _dsp.flush();
    _bass.dispose();
    _treble.dispose();
    _damp.dispose();
    _filter.dispose();
    _fade.dispose();
    _preDelay.dispose();
    _preDelayMix.dispose();
    _size.dispose();
    _mix.dispose();
    _presetLabel.dispose();
    super.dispose();
  }

  void _pullFromDsp() {
    if (!mounted || _isSyncingFromSelf) return;
    final stateChanged = _eqEnabled != _dsp.enabled ||
        _toneEnabled != _dsp.toneEnabled ||
        _reverbEnabled != _dsp.reverbEnabled ||
        _preset != _dsp.reverbPreset;
    _bass.value = _dsp.bassBoost;
    _treble.value = _dsp.trebleBoost;
    _damp.value = _dsp.reverbDamp;
    _filter.value = _dsp.reverbFilter;
    _fade.value = _dsp.reverbFade;
    _preDelay.value = _dsp.reverbPreDelay;
    _preDelayMix.value = _dsp.reverbPreDelayMix;
    _size.value = _dsp.reverbSize;
    _mix.value = _dsp.reverbMix;
    _presetLabel.value = _dsp.reverbPreset;
    if (stateChanged) {
      setState(() {
        _eqEnabled = _dsp.enabled;
        _toneEnabled = _dsp.toneEnabled;
        _reverbEnabled = _dsp.reverbEnabled;
        _preset = _dsp.reverbPreset;
      });
    }
  }

  void _syncTone({bool deferIo = false}) {
    _isSyncingFromSelf = true;
    try {
      _dsp.updateSettings(
        toneEnabled: _toneEnabled,
        bassBoost: _bass.value,
        trebleBoost: _treble.value,
        deferIo: deferIo,
      );
    } finally {
      _isSyncingFromSelf = false;
    }
  }

  void _syncFromNotifiers({bool deferIo = false}) {
    _isSyncingFromSelf = true;
    try {
      _dsp.updateSettings(
        reverbEnabled: _reverbEnabled,
        reverbDamp: _damp.value,
        reverbFilter: _filter.value,
        reverbFade: _fade.value,
        reverbPreDelay: _preDelay.value,
        reverbPreDelayMix: _preDelayMix.value,
        reverbSize: _size.value,
        reverbMix: _mix.value,
        reverbPreset: _preset,
        deferIo: deferIo,
      );
    } finally {
      _isSyncingFromSelf = false;
    }
  }

  void _markCustom() {
    if (_preset != 'Custom') {
      _preset = 'Custom';
      _presetLabel.value = 'Custom';
    }
  }

  void _selectPreset(String name) {
    HapticFeedback.selectionClick();
    _isSyncingFromSelf = true;
    try {
      _dsp.applyReverbPreset(name);
    } finally {
      _isSyncingFromSelf = false;
    }
    setState(() {
      _preset = name;
      _presetLabel.value = name;
      _damp.value = _dsp.reverbDamp;
      _filter.value = _dsp.reverbFilter;
      _fade.value = _dsp.reverbFade;
      _preDelay.value = _dsp.reverbPreDelay;
      _preDelayMix.value = _dsp.reverbPreDelayMix;
      _size.value = _dsp.reverbSize;
      _mix.value = _dsp.reverbMix;
    });
  }

  void _resetReverb() {
    HapticFeedback.mediumImpact();
    _isSyncingFromSelf = true;
    try {
      _dsp.resetReverb();
    } finally {
      _isSyncingFromSelf = false;
    }
    setState(() {
      _reverbEnabled = _dsp.reverbEnabled;
      _preset = _dsp.reverbPreset;
      _presetLabel.value = _preset;
      _damp.value = _dsp.reverbDamp;
      _filter.value = _dsp.reverbFilter;
      _fade.value = _dsp.reverbFade;
      _preDelay.value = _dsp.reverbPreDelay;
      _preDelayMix.value = _dsp.reverbPreDelayMix;
      _size.value = _dsp.reverbSize;
      _mix.value = _dsp.reverbMix;
    });
  }

  void _resetTone() {
    HapticFeedback.mediumImpact();
    _bass.value = 0.0;
    _treble.value = 0.0;
    _syncTone();
  }

  bool get _isDesktopReverbPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  void _showPresetPicker(AppSkin skin) {
    showModalBottomSheet(
      context: context,
      backgroundColor: skin.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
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
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: Row(
                  children: [
                    Icon(Icons.spatial_audio_rounded, color: skin.accent, size: 20),
                    const SizedBox(width: 10),
                    Text(
                      'Reverb Presets',
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: skin.fg.withValues(alpha: 0.08)),
              ...AudioDspService.kReverbPresets.keys.map((pName) {
                final isSelected = _preset == pName;
                return ListTile(
                  title: Text(
                    pName,
                    style: TextStyle(
                      color: isSelected ? skin.accent : skin.fg,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    ),
                  ),
                  trailing: isSelected
                      ? Icon(Icons.check_circle_rounded, color: skin.accent, size: 20)
                      : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    _selectPreset(pName);
                  },
                );
              }),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final toneActive = _eqEnabled && _toneEnabled;

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Real Bass & Treble Shelf Controls on the Tone tab
          Container(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
            decoration: BoxDecoration(
              color: skin.bg1,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: toneActive
                    ? skin.accent.withValues(alpha: 0.25)
                    : skin.fg.withValues(alpha: 0.07),
              ),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'TONE SHELF EQ',
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                            ),
                          ),
                          Text(
                            toneActive
                                ? 'Bass 90 Hz · Treble 9.5 kHz (up to +10.5 dB)'
                                : (_eqEnabled
                                    ? 'Tone bypassed'
                                    : 'Turn on main EQ to enable Tone'),
                            style: TextStyle(color: skin.textMuted, fontSize: 10.5),
                          ),
                        ],
                      ),
                    ),
                    _buildPillButton(
                      label: _toneEnabled ? 'On' : 'Off',
                      isActive: toneActive,
                      skin: skin,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _toneEnabled = !_toneEnabled);
                        _syncTone();
                      },
                    ),
                    const SizedBox(width: 6),
                    _buildPillButton(
                      label: 'Flat',
                      isActive: false,
                      skin: skin,
                      onTap: _resetTone,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Opacity(
                  opacity: toneActive ? 1.0 : 0.40,
                  child: IgnorePointer(
                    ignoring: !toneActive,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _IsolatedReverbDial(
                          label: 'Bass',
                          notifier: _bass,
                          skin: skin,
                          accentColor: skin.aqua,
                          size: 84,
                          defaultValue: 0.0,
                          valueFormatter: (v) => '+${(v * 10.5).toStringAsFixed(1)} dB',
                          onChanged: (_) => _syncTone(deferIo: true),
                          onChangeEnd: () => _dsp.flush(),
                        ),
                        _IsolatedReverbDial(
                          label: 'Treble',
                          notifier: _treble,
                          skin: skin,
                          accentColor: skin.yellow,
                          size: 84,
                          defaultValue: 0.0,
                          valueFormatter: (v) => '+${(v * 10.5).toStringAsFixed(1)} dB',
                          onChanged: (_) => _syncTone(deferIo: true),
                          onChangeEnd: () => _dsp.flush(),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Reverb header & controls
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ROOM REVERB',
                      style: TextStyle(
                        color: skin.fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                    Text(
                      _isDesktopReverbPlatform
                          ? 'Active on Desktop (libmpv multi-tap echo)'
                          : 'Desktop only — not applied in Android audio chain',
                      style: TextStyle(
                        color: _isDesktopReverbPlatform
                            ? skin.textMuted
                            : skin.orange,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          Container(
            padding: const EdgeInsets.fromLTRB(12, 18, 12, 18),
            decoration: BoxDecoration(
              color: skin.bg1,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: skin.fg.withValues(alpha: 0.07)),
            ),
            child: Opacity(
              opacity: _reverbEnabled ? 1.0 : 0.45,
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _IsolatedReverbDial(
                        label: 'Damp',
                        notifier: _damp,
                        skin: skin,
                        defaultValue: 0.50,
                        onChanged: (_) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Filter',
                        notifier: _filter,
                        skin: skin,
                        defaultValue: 0.50,
                        onChanged: (_) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Fade',
                        notifier: _fade,
                        skin: skin,
                        defaultValue: 0.50,
                        onChanged: (_) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _IsolatedReverbDial(
                        label: 'Pre-Delay',
                        notifier: _preDelay,
                        skin: skin,
                        defaultValue: 0.10,
                        onChanged: (_) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Delay Mix',
                        notifier: _preDelayMix,
                        skin: skin,
                        defaultValue: 0.30,
                        onChanged: (_) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Size',
                        notifier: _size,
                        skin: skin,
                        defaultValue: 0.50,
                        onChanged: (_) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 14),

          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              _buildPillButton(
                label: _reverbEnabled ? 'Reverb On' : 'Reverb Off',
                isActive: _reverbEnabled,
                skin: skin,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _reverbEnabled = !_reverbEnabled);
                  _syncFromNotifiers();
                },
              ),
              ValueListenableBuilder<String>(
                valueListenable: _presetLabel,
                builder: (_, label, __) => _buildPillButton(
                  label: label,
                  isActive: false,
                  isDropdown: true,
                  skin: skin,
                  onTap: () => _showPresetPicker(skin),
                ),
              ),
              _buildPillButton(
                label: 'Reset Off',
                isActive: false,
                skin: skin,
                onTap: _resetReverb,
              ),
            ],
          ),

          const SizedBox(height: 14),

          // Large Mix dial card
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            decoration: BoxDecoration(
              color: skin.bg1,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: skin.fg.withValues(alpha: 0.07)),
            ),
            child: Opacity(
              opacity: _reverbEnabled ? 1.0 : 0.45,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: ValueListenableBuilder<double>(
                      valueListenable: _mix,
                      builder: (_, val, __) => Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            'Wet Mix',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: skin.fg,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${(val * 100).round()}%',
                            maxLines: 1,
                            style: TextStyle(
                              color: skin.accent,
                              fontSize: 14,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Double-tap dial to reset to 0%',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: skin.textMuted,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 18),
                  _IsolatedReverbDial(
                    label: '',
                    showValue: false,
                    size: 92,
                    defaultValue: 0.0,
                    notifier: _mix,
                    skin: skin,
                    onChanged: (_) {
                      _markCustom();
                      _syncFromNotifiers(deferIo: true);
                    },
                    onChangeEnd: () => _dsp.flush(),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),
          Text(
            _isDesktopReverbPlatform
                ? 'Room reverb uses multi-tap damped echo (aecho + lowpass) on desktop. Double-tap any dial to restore its default.'
                : 'Android currently runs the 64-bit 10-band EQ, Bass/Treble shelves, Spatial 3D & Limiter for zero-artifact background playback.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: skin.textMuted.withValues(alpha: 0.78),
              fontSize: 10.5,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPillButton({
    required String label,
    required bool isActive,
    required AppSkin skin,
    required VoidCallback onTap,
    bool isDropdown = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: isActive ? skin.accent.withValues(alpha: 0.18) : skin.bg1,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isActive ? skin.accent : skin.fg.withValues(alpha: 0.12),
              width: 1.1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isActive ? skin.accent : skin.fg,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (isDropdown) ...[
                const SizedBox(width: 3),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: skin.textMuted,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _IsolatedReverbDial extends StatefulWidget {
  final String label;
  final ValueNotifier<double> notifier;
  final AppSkin skin;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;
  final double size;
  final bool showValue;
  final double defaultValue;
  final Color? accentColor;
  final String Function(double)? valueFormatter;

  const _IsolatedReverbDial({
    required this.label,
    required this.notifier,
    required this.skin,
    required this.onChanged,
    required this.onChangeEnd,
    this.size = 76,
    this.showValue = true,
    this.defaultValue = 0.50,
    this.accentColor,
    this.valueFormatter,
  });

  @override
  State<_IsolatedReverbDial> createState() => _IsolatedReverbDialState();
}

class _IsolatedReverbDialState extends State<_IsolatedReverbDial> {
  bool _dragging = false;

  void _applyDelta(double delta) {
    final next = (widget.notifier.value + delta).clamp(0.0, 1.0);
    final rounded = (next * 100).round() / 100.0;
    if (rounded != widget.notifier.value) {
      widget.notifier.value = rounded;
      widget.onChanged(rounded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final skin = widget.skin;
    final color = widget.accentColor ?? skin.accent;
    return RepaintBoundary(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) => setState(() => _dragging = true),
        onVerticalDragUpdate: (d) => _applyDelta(-(d.primaryDelta ?? 0) / 150.0),
        onVerticalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onChangeEnd();
        },
        onVerticalDragCancel: () {
          setState(() => _dragging = false);
          widget.onChangeEnd();
        },
        onDoubleTap: () {
          HapticFeedback.selectionClick();
          final target = widget.defaultValue.clamp(0.0, 1.0);
          widget.notifier.value = target;
          widget.onChanged(target);
          widget.onChangeEnd();
        },
        child: ValueListenableBuilder<double>(
          valueListenable: widget.notifier,
          builder: (_, val, __) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: widget.size,
                height: widget.size,
                child: CustomPaint(
                  painter: KnobDialPainter(
                    fraction: val,
                    color: color,
                    backgroundColor: skin.isOled ? const Color(0xFF141414) : skin.bg2,
                    showTicks: false,
                    isDragging: _dragging,
                  ),
                ),
              ),
              if (widget.label.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  widget.label,
                  style: TextStyle(
                    color: _dragging ? color : skin.fg,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (widget.showValue) ...[
                const SizedBox(height: 2),
                Text(
                  widget.valueFormatter?.call(val) ?? '${(val * 100).round()}%',
                  style: TextStyle(
                    color: _dragging ? color : skin.textMuted,
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
