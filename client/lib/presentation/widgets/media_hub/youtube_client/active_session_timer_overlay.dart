import 'dart:async';
import 'package:flutter/material.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';

/// Live watch-session chip: counts down to the next 30-min points block
/// (-10 PTS each). Shown while a YouTube session is active.
class ActiveSessionTimerOverlay extends StatefulWidget {
  final DateTime startedAt;
  final int estCost;

  const ActiveSessionTimerOverlay({
    super.key,
    required this.startedAt,
    required this.estCost,
  });

  @override
  State<ActiveSessionTimerOverlay> createState() =>
      _ActiveSessionTimerOverlayState();
}

class _ActiveSessionTimerOverlayState extends State<ActiveSessionTimerOverlay> {
  static const _blockMin = 30;
  Timer? _timer;
  late Duration _remaining;

  @override
  void initState() {
    super.initState();
    _remaining = _nextBlockIn();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _remaining = _nextBlockIn());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Duration _nextBlockIn() {
    final elapsed = DateTime.now().difference(widget.startedAt);
    final intoBlock = elapsed.inSeconds % (_blockMin * 60);
    return Duration(seconds: _blockMin * 60 - intoBlock);
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final onDanger = LifeTokens.contrastOn(skin.red);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: skin.red.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: skin.red.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_rounded, color: skin.red, size: 15),
          const SizedBox(width: 6),
          Text(
            '${_fmt(_remaining)} until -${widget.estCost} PTS',
            style: TextStyle(
              color: skin.fg,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: skin.red,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '-${widget.estCost} PTS',
              style: TextStyle(
                color: onDanger,
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}