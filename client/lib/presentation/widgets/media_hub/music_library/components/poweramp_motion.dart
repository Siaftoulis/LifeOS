import 'package:flutter/material.dart';

/// Smooth Poweramp-style cascading entrance for track rows and cards.
/// Rows glide gently downward into place with staggered timing capped so long
/// lists never stall while scrolling.
class PowerampStaggeredEntrance extends StatefulWidget {
  const PowerampStaggeredEntrance({
    super.key,
    required this.index,
    required this.child,
    this.baseDelay = const Duration(milliseconds: 28),
    this.duration = const Duration(milliseconds: 320),
    this.offsetY = -14.0,
  });

  final int index;
  final Widget child;
  final Duration baseDelay;
  final Duration duration;
  final double offsetY;

  @override
  State<PowerampStaggeredEntrance> createState() => _PowerampStaggeredEntranceState();
}

class _PowerampStaggeredEntranceState extends State<PowerampStaggeredEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    final curved = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
    _opacity = Tween<double>(begin: 0.0, end: 1.0).animate(curved);
    _slide = Tween<Offset>(
      begin: Offset(0, widget.offsetY / 60.0),
      end: Offset.zero,
    ).animate(curved);

    final clampedIndex = widget.index.clamp(0, 10);
    final delay = widget.baseDelay * clampedIndex;
    if (delay == Duration.zero) {
      _ctrl.forward();
    } else {
      Future.delayed(delay, () {
        if (mounted) _ctrl.forward();
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _slide,
        child: widget.child,
      ),
    );
  }
}

/// Tactile press-scale wrapper giving Poweramp-like physical feedback on tap.
class PowerampPressScale extends StatefulWidget {
  const PowerampPressScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.97,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  @override
  State<PowerampPressScale> createState() => _PowerampPressScaleState();
}

class _PowerampPressScaleState extends State<PowerampPressScale> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _pressed ? widget.scale : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Global navigation bridge for the active MusicDashboard shell so Artist and
/// Album pages open inside the persistent Music view while the Mini Player and
/// bottom navigation bar stay visible.
class MusicNavigation {
  static void Function({
    String? artistId,
    required String artistName,
    String? thumbnailHint,
  })? onOpenArtist;

  static void Function({
    required String albumId,
    required String albumTitle,
    String? artistName,
    String? artistId,
    String? thumbnailHint,
  })? onOpenAlbum;

  static void openArtist(
    BuildContext context, {
    String? artistId,
    required String artistName,
    String? thumbnailHint,
  }) {
    final clean = artistName.trim();
    if (clean.isEmpty && (artistId == null || artistId.trim().isEmpty)) return;
    if (onOpenArtist != null) {
      onOpenArtist!(
        artistId: artistId,
        artistName: clean,
        thumbnailHint: thumbnailHint,
      );
    }
  }

  static void openAlbum(
    BuildContext context, {
    required String albumId,
    required String albumTitle,
    String? artistName,
    String? artistId,
    String? thumbnailHint,
  }) {
    if (albumId.trim().isEmpty && albumTitle.trim().isEmpty) return;
    if (onOpenAlbum != null) {
      onOpenAlbum!(
        albumId: albumId,
        albumTitle: albumTitle,
        artistName: artistName,
        artistId: artistId,
        thumbnailHint: thumbnailHint,
      );
    }
  }
}
