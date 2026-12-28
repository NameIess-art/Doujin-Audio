import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

enum AppEdgeFadeDirection { towardTop, towardBottom }

class AppEdgeFadeMask extends StatelessWidget {
  const AppEdgeFadeMask({
    super.key,
    required this.direction,
    this.color,
    this.opacity = 1,
  }) : assert(opacity >= 0 && opacity <= 1);

  final AppEdgeFadeDirection direction;
  final Color? color;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final baseColor = color ?? theme.colorScheme.surface;
    final isDark = theme.brightness == Brightness.dark;
    final towardBottom = direction == AppEdgeFadeDirection.towardBottom;
    final effectiveOpacity = opacity * 0.9;
    final peakAlpha = (isDark ? 0.86 : 0.82) * effectiveOpacity;
    final midHighAlpha = (isDark ? 0.76 : 0.70) * effectiveOpacity;
    final lowAlpha = (isDark ? 0.28 : 0.22) * effectiveOpacity;
    final colors = towardBottom
        ? <Color>[
            baseColor.withValues(alpha: 0),
            baseColor.withValues(alpha: lowAlpha),
            baseColor.withValues(alpha: midHighAlpha),
            baseColor.withValues(alpha: peakAlpha),
            baseColor.withValues(alpha: peakAlpha),
          ]
        : <Color>[
            baseColor.withValues(alpha: peakAlpha),
            baseColor.withValues(alpha: peakAlpha),
            baseColor.withValues(alpha: midHighAlpha),
            baseColor.withValues(alpha: lowAlpha),
            baseColor.withValues(alpha: 0),
          ];

    final stops = towardBottom
        ? const <double>[0.0, 0.18, 0.42, 0.65, 1.0]
        : const <double>[0.0, 0.35, 0.58, 0.82, 1.0];

    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: colors,
            stops: stops,
          ),
        ),
      ),
    );
  }
}

/// Fades the child's left/right or top/bottom edges along the chosen axis.
class AppDirectionalEdgeFadeMask extends ShaderMask {
  AppDirectionalEdgeFadeMask({
    Key? key,
    required Axis axis,
    required bool fadeStart,
    required bool fadeEnd,
    required double fadeFraction,
    double maximumFadeExtent = double.infinity,
    double paintOverlap = 0,
    required Widget child,
  }) : this._(
         key: key,
         fade: (
           axis: axis,
           start: fadeStart,
           end: fadeEnd,
           fraction: fadeFraction,
           maximumExtent: maximumFadeExtent,
           overlap: paintOverlap,
         ),
         child: child,
       );

  AppDirectionalEdgeFadeMask._({
    super.key,
    required _DirectionalFade fade,
    required super.child,
  }) : assert(fade.fraction > 0 && fade.fraction <= 0.5),
       assert(fade.maximumExtent > 0),
       assert(fade.overlap >= 0 && fade.overlap < double.infinity),
       _fade = fade,
       super(
         blendMode: BlendMode.dstIn,
         shaderCallback: (bounds) => _edgeShader(bounds, fade),
       );

  final _DirectionalFade _fade;

  @override
  RenderShaderMask createRenderObject(BuildContext context) =>
      _RenderDirectionalEdgeFadeMask(
        fade: _fade,
        shaderCallback: shaderCallback,
        blendMode: blendMode,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderShaderMask renderObject,
  ) {
    (renderObject as _RenderDirectionalEdgeFadeMask).updateFade(
      _fade,
      shaderCallback,
    );
  }
}

typedef _DirectionalFade = ({
  Axis axis,
  bool start,
  bool end,
  double fraction,
  double maximumExtent,
  double overlap,
});

Shader _edgeShader(Rect bounds, _DirectionalFade fade) {
  final horizontal = fade.axis == Axis.horizontal;
  final extent = horizontal ? bounds.width : bounds.height;
  final fraction = math.min(fade.fraction, fade.maximumExtent / extent);
  return LinearGradient(
    begin: horizontal ? Alignment.centerLeft : Alignment.topCenter,
    end: horizontal ? Alignment.centerRight : Alignment.bottomCenter,
    colors: [
      fade.start ? Colors.transparent : Colors.white,
      Colors.white,
      Colors.white,
      fade.end ? Colors.transparent : Colors.white,
    ],
    stops: [0, fraction, 1 - fraction, 1],
  ).createShader(bounds);
}

class _RenderDirectionalEdgeFadeMask extends RenderShaderMask {
  _RenderDirectionalEdgeFadeMask({
    required _DirectionalFade fade,
    required super.shaderCallback,
    required super.blendMode,
  }) : _fade = fade;

  _DirectionalFade _fade;
  Shader? _cachedShader;
  Size? _cachedSize;

  void updateFade(_DirectionalFade value, ShaderCallback callback) {
    if (_fade == value) return;
    final wasEnabled = _enabled;
    _fade = value;
    shaderCallback = callback;
    if (wasEnabled != _enabled) markNeedsCompositingBitsUpdate();
  }

  bool get _enabled => _fade.start || _fade.end;

  @override
  bool get alwaysNeedsCompositing => _enabled && super.alwaysNeedsCompositing;

  @override
  set shaderCallback(ShaderCallback value) {
    if (shaderCallback == value) return;
    _cachedShader = null;
    super.shaderCallback = value;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final content = child;
    // Keep the scrollable mounted when the viewport no longer overflows.
    if (!_enabled || content == null || size.isEmpty) {
      layer = null;
      if (content != null) context.paintChild(content, offset);
      return;
    }

    if (_cachedShader == null || _cachedSize != size) {
      // The viewport clip and shader layer may round their bounds differently.
      // Shift the gradient within the expanded mask to keep it aligned.
      final overlap = Offset(_fade.overlap, _fade.overlap);
      _cachedShader = shaderCallback(overlap & size);
      _cachedSize = size;
    }
    layer ??= ShaderMaskLayer();
    layer!
      ..shader = _cachedShader
      ..maskRect = (offset & size).inflate(_fade.overlap)
      ..blendMode = blendMode;
    context.pushLayer(layer!, (context, offset) {
      context.paintChild(content, offset);
    }, offset);
  }
}
