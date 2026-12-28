part of '../app_transitions.dart';

/// Keeps the same physical-pixel alignment while fading and at full opacity.
class AppFadeTransition extends FadeTransition {
  const AppFadeTransition({
    super.key,
    required super.opacity,
    super.alwaysIncludeSemantics,
    super.child,
  });

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.windows
      ? _RenderAlignedOpacity(
          opacity: opacity,
          alwaysIncludeSemantics: alwaysIncludeSemantics,
          alignOpaque: true,
        )
      : super.createRenderObject(context);
}

class AppAnimatedOpacity extends AnimatedOpacity {
  const AppAnimatedOpacity({
    super.key,
    required super.opacity,
    required super.duration,
    super.curve,
    super.onEnd,
    super.alwaysIncludeSemantics,
    super.child,
  });

  @override
  ImplicitlyAnimatedWidgetState<AnimatedOpacity> createState() =>
      _AppAnimatedOpacityState();
}

class _AppAnimatedOpacityState extends ImplicitlyAnimatedWidgetState<AnimatedOpacity> {
  Tween<double>? _opacity;
  late Animation<double> _fade;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _opacity = visitor(
      _opacity,
      widget.opacity,
      (dynamic value) => Tween<double>(begin: value as double),
    ) as Tween<double>?;
  }

  @override
  void didUpdateTweens() => _fade = animation.drive(_opacity!);

  @override
  Widget build(BuildContext context) => AppFadeTransition(
    opacity: _fade,
    alwaysIncludeSemantics: widget.alwaysIncludeSemantics,
    child: widget.child,
  );
}

/// Records the child's layers even at zero opacity so the first visible tick
/// can reuse the paint work from a route's preparation frame.
class AppPreparedFadeTransition extends AppFadeTransition {
  const AppPreparedFadeTransition({
    super.key,
    required super.opacity,
    required super.child,
  });

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) =>
      _RenderPreparedOpacity(
        opacity: opacity,
        alignOpaque: Theme.of(context).platform == TargetPlatform.windows,
      );
}

class _RenderAlignedOpacity extends RenderAnimatedOpacity {
  _RenderAlignedOpacity({
    required super.opacity,
    super.alwaysIncludeSemantics,
    required this.alignOpaque,
  });

  final bool alignOpaque;

  @override
  OffsetLayer updateCompositedLayer({
    required covariant OpacityLayer? oldLayer,
  }) {
    return super.updateCompositedLayer(
      oldLayer: oldLayer ?? (alignOpaque ? _PixelAlignedOpacityLayer() : null),
    );
  }
}

class _RenderPreparedOpacity extends _RenderAlignedOpacity {
  _RenderPreparedOpacity({required super.opacity, required super.alignOpaque});

  @override
  bool get isRepaintBoundary => child != null;

  @override
  bool paintsChild(RenderObject child) => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) context.paintChild(child!, offset);
  }
}

class _PixelAlignedOpacityLayer extends OpacityLayer {
  Offset? _lastAlignedOffset;

  static Offset _pixelCorrection(Matrix4 transform, Offset offset) {
    final values = transform.storage;
    final scaleX = values[0];
    final scaleY = values[5];
    if (scaleX == 0 ||
        scaleY == 0 ||
        values[1] != 0 ||
        values[4] != 0 ||
        values[8] != 0 ||
        values[9] != 0 ||
        values[3] != 0 ||
        values[7] != 0 ||
        values[11] != 0 ||
        values[15] != 1) {
      return Offset.zero;
    }
    final x = values[12] + offset.dx * scaleX;
    final y = values[13] + offset.dy * scaleY;
    if (!x.isFinite || !y.isFinite) return Offset.zero;
    return Offset((x.round() - x) / scaleX, (y.round() - y) / scaleY);
  }

  Offset _alignedOffset() {
    final ancestors = <ContainerLayer>[this];
    for (var ancestor = parent; ancestor != null; ancestor = ancestor.parent) {
      ancestors.add(ancestor);
    }
    final transform = Matrix4.identity();
    for (var i = ancestors.length - 1; i > 0; i--) {
      final ancestor = ancestors[i];
      ancestor.applyTransform(ancestors[i - 1], transform);
      if (ancestor is OpacityLayer &&
          (ancestor.alpha != 255 || ancestor is _PixelAlignedOpacityLayer)) {
        final correction = _pixelCorrection(transform, Offset.zero);
        transform.translateByDouble(correction.dx, correction.dy, 0, 1);
      }
    }
    return offset + _pixelCorrection(transform, offset);
  }

  @override
  void updateSubtreeNeedsAddToScene() {
    // A moving or fading ancestor can change the correction without repainting
    // this layer. Invalidate only when the composed offset actually changes.
    if (_lastAlignedOffset != _alignedOffset()) {
      markNeedsAddToScene();
    }
    super.updateSubtreeNeedsAddToScene();
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (firstChild == null) {
      _lastAlignedOffset = null;
      super.addToScene(builder);
      return;
    }
    // Skia rounds the opacity offset only when a raster cache is available.
    // Explicitly align both paths so cached and uncached frames agree. Keep
    // the opaque path as an offset layer so backdrop filters can see behind it.
    final aligned = _alignedOffset();
    _lastAlignedOffset = aligned;
    final realizedAlpha = alpha!;
    final isOpacityLayer = realizedAlpha < 255;
    engineLayer = isOpacityLayer
        ? builder.pushOpacity(
            realizedAlpha,
            offset: aligned,
            oldLayer: _engineLayerIsOpacity
                ? engineLayer as ui.OpacityEngineLayer?
                : null,
          )
        : builder.pushOffset(
            aligned.dx,
            aligned.dy,
            oldLayer: !_engineLayerIsOpacity
                ? engineLayer as ui.OffsetEngineLayer?
                : null,
          );
    _engineLayerIsOpacity = isOpacityLayer;
    addChildrenToScene(builder);
    builder.pop();
  }

  bool _engineLayerIsOpacity = false;
}

Widget buildAppScaleFadeTransition({
  required BuildContext context,
  required Animation<double> animation,
  required Widget child,
  double beginScale = 0.94,
  Alignment alignment = Alignment.center,
  Curve curve = kAppFadeCurve,
  Curve reverseCurve = kAppFadeCurve,
}) {
  if (MediaQuery.disableAnimationsOf(context)) return child;
  return _AppFadeTransition(
    animation: animation,
    curve: curve,
    reverseCurve: reverseCurve,
    beginScale: AppInteractionEffects.of(context).animateDecorativeScale
        ? beginScale
        : null,
    alignment: alignment,
    child: child,
  );
}

// The route can outlive many parent rebuilds. Own its curve listener here,
// rather than adding another listener each time a transition is built.
class _AppFadeTransition extends StatefulWidget {
  const _AppFadeTransition({
    required this.animation,
    required this.curve,
    required this.reverseCurve,
    required this.child,
    this.beginScale,
    this.alignment = Alignment.center,
  });

  final Animation<double> animation;
  final Curve curve;
  final Curve reverseCurve;
  final double? beginScale;
  final Alignment alignment;
  final Widget child;

  @override
  State<_AppFadeTransition> createState() => _AppFadeTransitionState();
}

class _AppFadeTransitionState extends State<_AppFadeTransition> {
  CurvedAnimation? _curved;
  late Animation<double> _opacity;
  Animation<double>? _scale;

  @override
  void initState() {
    super.initState();
    _updateAnimations();
  }

  void _updateAnimations() {
    _curved?.dispose();
    _curved = widget.curve == widget.reverseCurve
        ? null
        : CurvedAnimation(
            parent: widget.animation,
            curve: widget.curve,
            reverseCurve: widget.reverseCurve,
          );
    _opacity =
        _curved ?? widget.animation.drive(CurveTween(curve: widget.curve));
    _updateScale();
  }

  void _updateScale() {
    _scale = widget.beginScale == null
        ? null
        : _opacity.drive(Tween<double>(begin: widget.beginScale!, end: 1));
  }

  @override
  void didUpdateWidget(_AppFadeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _updateAnimations();
    } else if (oldWidget.curve != widget.curve ||
        oldWidget.reverseCurve != widget.reverseCurve) {
      if (_curved != null && widget.curve != widget.reverseCurve) {
        // Retain CurvedAnimation's direction while an early dismissal reverses.
        _curved!.curve = widget.curve;
        _curved!.reverseCurve = widget.reverseCurve;
        _updateScale();
      } else {
        _updateAnimations();
      }
    } else if (oldWidget.beginScale != widget.beginScale) {
      _updateScale();
    }
  }

  @override
  void dispose() {
    _curved?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppFadeTransition(
    opacity: _opacity,
    child: _scale == null
        ? widget.child
        : ScaleTransition(
            scale: _scale!,
            alignment: widget.alignment,
            child: RepaintBoundary(child: widget.child),
          ),
  );
}
