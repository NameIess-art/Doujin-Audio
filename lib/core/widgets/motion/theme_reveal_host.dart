part of '../app_transitions.dart';

/// Telegram-style single-frame screenshot circular reveal host for theme changes.
///
/// Captures the pre-change frame into a GPU texture, lets the underlying app
/// switch theme in 1 frame (`AnimationStyle.noAnimation`), and animates an
/// expanding circular cutout through the old snapshot from the tap origin.
class AppThemeRevealHost extends StatefulWidget {
  const AppThemeRevealHost({super.key, required this.child});

  final Widget child;

  static Future<T> run<T>({
    required BuildContext context,
    required Future<T> Function() applyChange,
    Offset? globalOrigin,
  }) {
    final host = context.findAncestorStateOfType<_AppThemeRevealHostState>();
    if (host == null) return applyChange();
    final resolvedOrigin = globalOrigin ?? _centerGlobalOffsetOf(context);
    return host._captureAndRun<T>(
      applyChange: applyChange,
      globalOrigin: resolvedOrigin,
    );
  }

  static Offset? _centerGlobalOffsetOf(BuildContext context) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return null;
    return renderObject.localToGlobal(renderObject.size.center(Offset.zero));
  }

  @override
  State<AppThemeRevealHost> createState() => _AppThemeRevealHostState();
}

class _AppThemeRevealHostState extends State<AppThemeRevealHost>
    with SingleTickerProviderStateMixin {
  static const Duration _revealDuration = Duration(milliseconds: 380);
  static const Curve _revealCurve = Cubic(0.22, 0.61, 0.36, 1.0);

  final GlobalKey _boundaryKey = GlobalKey();
  late final AnimationController _controller;
  late final CurvedAnimation _progress;
  ui.Image? _snapshot;
  Offset _localOrigin = Offset.zero;
  bool _snapshotNativeScale = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _revealDuration)
      ..addStatusListener(_handleStatus);
    _progress = CurvedAnimation(parent: _controller, curve: _revealCurve);
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _disposeSnapshot();
      if (mounted) setState(() {});
    }
  }

  void _disposeSnapshot() {
    _snapshot?.dispose();
    _snapshot = null;
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    _disposeSnapshot();
    super.dispose();
  }

  Future<T> _captureAndRun<T>({
    required Future<T> Function() applyChange,
    Offset? globalOrigin,
  }) async {
    if (!mounted ||
        !AppInteractionEffects.of(context).animateThemeReveal ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        !TickerMode.valuesOf(context).enabled) {
      return applyChange();
    }
    final boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as _RenderThemeCaptureBoundary?;
    ui.Image? captured;
    Offset localOrigin = Offset.zero;
    if (boundary != null &&
        boundary.attached &&
        boundary.hasSize &&
        !boundary.size.isEmpty) {
      try {
        final dpr = View.maybeOf(context)?.devicePixelRatio ?? 1.0;
        // Support modern tall displays (e.g. 1080x2400) at native DPR without blur.
        final size = boundary.size;
        final pixelLimit = math.sqrt(1440 * 3200 / (size.width * size.height));
        final captureRatio = math.min(dpr.clamp(1.0, 3.0), pixelLimit);
        _snapshotNativeScale = (captureRatio - dpr).abs() < 0.02;
        captured = boundary.captureLastPaintedImage(
          pixelRatio: captureRatio,
        );
        localOrigin = globalOrigin != null
            ? boundary.globalToLocal(globalOrigin)
            : boundary.size.center(Offset.zero);
      } catch (_) {
        captured?.dispose();
        captured = null;
      }
    }
    if (captured == null) {
      return applyChange();
    }

    _disposeSnapshot();
    _controller.reset();
    setState(() {
      _snapshot = captured;
      _localOrigin = localOrigin;
    });
    final future = applyChange();
    if (mounted && _snapshot != null) {
      unawaited(_controller.forward());
    }
    return future;
  }

  @override
  Widget build(BuildContext context) {
    if (!AppInteractionEffects.of(context).animateThemeReveal) {
      return widget.child;
    }
    final snapshot = _snapshot;
    return Stack(
      fit: StackFit.expand,
      children: [
        _ThemeCaptureBoundary(key: _boundaryKey, child: widget.child),
        if (snapshot != null)
          Positioned.fill(
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: CustomPaint(
                    key: const ValueKey<String>('app_theme_circular_reveal'),
                    painter: _ThemeCircularRevealPainter(
                      snapshot: snapshot,
                      origin: _localOrigin,
                      progress: _progress,
                      nativeScale: _snapshotNativeScale,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ThemeCaptureBoundary extends SingleChildRenderObjectWidget {
  const _ThemeCaptureBoundary({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderThemeCaptureBoundary();
}

class _RenderThemeCaptureBoundary extends RenderProxyBox {
  @override
  bool get isRepaintBoundary => true;

  /// Captures the most recently composited GPU layer even when a tap gesture's
  /// ink highlight has already marked a descendant dirty before [onTap] runs.
  ui.Image? captureLastPaintedImage({required double pixelRatio}) {
    final currentLayer = layer;
    if (currentLayer is! OffsetLayer || !hasSize || size.isEmpty) return null;
    return currentLayer.toImageSync(Offset.zero & size, pixelRatio: pixelRatio);
  }
}

class _ThemeCircularRevealPainter extends CustomPainter {
  _ThemeCircularRevealPainter({
    required this.snapshot,
    required this.origin,
    required this.progress,
    this.nativeScale = false,
  }) : super(repaint: progress);

  final ui.Image snapshot;
  final Offset origin;
  final Animation<double> progress;
  final bool nativeScale;

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value.clamp(0.0, 1.0);
    if (t >= 1.0 || size.isEmpty) return;

    final maxDx = math.max(origin.dx, size.width - origin.dx);
    final maxDy = math.max(origin.dy, size.height - origin.dy);
    final maxRadius = math.sqrt(maxDx * maxDx + maxDy * maxDy);
    final radius = maxRadius * t;

    final dstRect = Offset.zero & size;
    final srcRect = Rect.fromLTWH(
      0,
      0,
      snapshot.width.toDouble(),
      snapshot.height.toDouble(),
    );

    canvas.save();
    if (radius > 0.5) {
      final clipPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(dstRect)
        ..addOval(Rect.fromCircle(center: origin, radius: radius));
      canvas.clipPath(clipPath);
    }
    canvas.drawImageRect(
      snapshot,
      srcRect,
      dstRect,
      Paint()
        ..filterQuality = nativeScale
            ? FilterQuality.none
            : FilterQuality.medium,
    );
    canvas.restore();

    if (radius > 2.0 && t < 0.98) {
      final ringPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..isAntiAlias = true
        ..color = Colors.white.withValues(alpha: 0.14 * (1.0 - t));
      canvas.drawCircle(origin, radius, ringPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ThemeCircularRevealPainter oldDelegate) {
    return !identical(oldDelegate.snapshot, snapshot) ||
        oldDelegate.origin != origin ||
        oldDelegate.progress != progress;
  }
}
