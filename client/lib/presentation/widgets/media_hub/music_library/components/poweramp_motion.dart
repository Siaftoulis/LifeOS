import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  AnimationController? _ctrl;
  Animation<double>? _opacity;
  Animation<Offset>? _slide;

  @override
  void initState() {
    super.initState();
    // Only animate the initial visible items; scrolled rows render immediately
    // with zero AnimationController or timer allocations.
    if (widget.index >= 6) return;

    final ctrl = AnimationController(vsync: this, duration: widget.duration);
    _ctrl = ctrl;
    final curved = CurvedAnimation(parent: ctrl, curve: Curves.easeOutCubic);
    _opacity = Tween<double>(begin: 0.0, end: 1.0).animate(curved);
    _slide = Tween<Offset>(
      begin: Offset(0, widget.offsetY / 60.0),
      end: Offset.zero,
    ).animate(curved);

    final delay = widget.baseDelay * widget.index.clamp(0, 5);
    if (delay == Duration.zero) {
      ctrl.forward();
    } else {
      Future.delayed(delay, () {
        if (mounted) ctrl.forward();
      });
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final opacity = _opacity;
    final slide = _slide;
    if (opacity == null || slide == null) {
      return widget.child;
    }
    return FadeTransition(
      opacity: opacity,
      child: SlideTransition(
        position: slide,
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

  static void dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide').catchError((_) {});
  }

  static void openArtist(
    BuildContext context, {
    String? artistId,
    required String artistName,
    String? thumbnailHint,
  }) {
    final clean = artistName.trim();
    if (clean.isEmpty && (artistId == null || artistId.trim().isEmpty)) return;
    dismissKeyboard();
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
    dismissKeyboard();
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

/// Shared fluid route transitions matching the recorded Poweramp-style feel:
/// 1. Spring rise + subtle scale/fade for Now Playing expansion/dismissal.
/// 2. Crisp right-edge horizontal slide for Settings & drill-down panels.
class MusicMotionRoutes {
  static Route<T> nowPlayingRoute<T>(Widget child) {
    return PageRouteBuilder<T>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      transitionDuration: const Duration(milliseconds: 340),
      reverseTransitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (_, __, ___) => SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: child,
        ),
      ),
      transitionsBuilder: (_, animation, secondaryAnimation, page) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.22),
              end: Offset.zero,
            ).animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
              alignment: Alignment.bottomCenter,
              child: page,
            ),
          ),
        );
      },
    );
  }

  static Route<T> slideFromRightRoute<T>(Widget child) {
    return PageRouteBuilder<T>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      transitionDuration: const Duration(milliseconds: 300),
      reverseTransitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (_, __, ___) => child,
      transitionsBuilder: (_, animation, __, page) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(1.0, 0),
              end: Offset.zero,
            ).animate(curved),
            child: page,
          ),
        );
      },
    );
  }
}
