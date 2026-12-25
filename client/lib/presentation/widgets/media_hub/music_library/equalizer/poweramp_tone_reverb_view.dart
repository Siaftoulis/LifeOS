import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../../core/audio_dsp_service.dart';
import '../../../../../theme/app_skin_manager.dart';
import 'eq_painters.dart';

/// Smooth, skin-reactive Tone & Reverb view with throttled DSP updates and
/// isolated RepaintBoundary rotary dials.
class PowerampToneReverbView extends StatefulWidget {
  const PowerampToneReverbView({super.key});

  @override
  State<PowerampToneReverbView> createState() => _PowerampToneReverbViewState();
}

class _PowerampToneReverbViewState extends State<PowerampToneReverbView> {
  final _dsp = AudioDspService.instance;

  late bool _reverbEnabled;
  late String _preset;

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
    _reverbEnabled = _dsp.reverbEnabled;
    _preset = _dsp.reverbPreset;
    _damp = ValueNotifier(_dsp.reverbDamp);
    _filter = ValueNotifier(_dsp.reverbFilter);
    _fade = ValueNotifier(_dsp.reverbFade);
    _preDelay = ValueNotifier(_dsp.reverbPreDelay);
    _preDelayMix = ValueNotifier(_dsp.reverbPreDelayMix);
    _size = ValueNotifier(_dsp.reverbSize);
    _mix = ValueNotifier(_dsp.reverbMix);
    _presetLabel = ValueNotifier(_preset);
  }

  @override
  void dispose() {
    _dsp.flush();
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

  void _syncFromNotifiers({bool deferIo = false}) {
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
  }

  void _markCustom() {
    if (_preset != 'Custom') {
      _preset = 'Custom';
      _presetLabel.value = 'Custom';
    }
  }

  void _selectPreset(String name) {
    HapticFeedback.selectionClick();
    _dsp.applyReverbPreset(name);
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

  void _reset() => _selectPreset('Small Room');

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

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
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
                        onChanged: (v) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Filter',
                        notifier: _filter,
                        skin: skin,
                        onChanged: (v) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Fade',
                        notifier: _fade,
                        skin: skin,
                        onChanged: (v) {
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
                        onChanged: (v) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Delay Mix',
                        notifier: _preDelayMix,
                        skin: skin,
                        onChanged: (v) {
                          _markCustom();
                          _syncFromNotifiers(deferIo: true);
                        },
                        onChangeEnd: () => _dsp.flush(),
                      ),
                      _IsolatedReverbDial(
                        label: 'Size',
                        notifier: _size,
                        skin: skin,
                        onChanged: (v) {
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

          const SizedBox(height: 16),

          // Controls & Presets Row (Wrap prevents overflow on narrow screens)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              _buildPillButton(
                label: 'Reverb',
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
                label: 'Reset',
                isActive: false,
                skin: skin,
                onTap: _reset,
              ),
            ],
          ),

          const SizedBox(height: 18),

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
                            'Double-tap to reset',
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
                    notifier: _mix,
                    skin: skin,
                    onChanged: (v) {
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
            'Note: full convolution reverb applies on desktop (libmpv).',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: skin.textMuted.withValues(alpha: 0.75),
              fontSize: 10.5,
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

  const _IsolatedReverbDial({
    required this.label,
    required this.notifier,
    required this.skin,
    required this.onChanged,
    required this.onChangeEnd,
    this.size = 76,
    this.showValue = true,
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
          widget.notifier.value = 0.50;
          widget.onChanged(0.50);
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
                    color: skin.accent,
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
                    color: _dragging ? skin.accent : skin.fg,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (widget.showValue) ...[
                const SizedBox(height: 2),
                Text(
                  '${(val * 100).round()}%',
                  style: TextStyle(
                    color: _dragging ? skin.accent : skin.textMuted,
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
