import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../ui/app_design_tokens.dart';
import 'scroll_activity_gate.dart';

class ShimmerLoader extends StatefulWidget {
  const ShimmerLoader({super.key, required this.child, this.enabled = true});

  final Widget child;
  final bool enabled;

  @override
  State<ShimmerLoader> createState() => _ShimmerLoaderState();
}

class _ShimmerLoaderState extends State<ShimmerLoader> {
  static const _highlightHalfWidth = 0.15;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      return widget.child;
    }
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final pureBlack = AppDesignTokens.of(context).pureBlack;

    final baseColor = isDark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerHighest;
    final highlightColor = isDark
        ? Color.lerp(baseColor, cs.onSurface, pureBlack ? 0.14 : 0.08)!
        : cs.surfaceContainerLowest;
    // Keep the placeholder colors when the route enables the shader.
    final clear = highlightColor.withValues(alpha: 0);
    final gradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [clear, highlightColor, clear],
      stops: const [0.5 - _highlightHalfWidth, 0.5, 0.5 + _highlightHalfWidth],
    );

    return RepaintBoundary(
      child: _ShimmerMask(
        scrolling: ScrollActivityGate.scrollingListenableOf(context),
        gradient: gradient,
        travel: 0.5 + _highlightHalfWidth,
        child: widget.child,
      ),
    );
  }
}

class _ShimmerMask extends ShaderMask {
  const _ShimmerMask({
    required this.scrolling,
    required this.gradient,
    required this.travel,
    required super.child,
  }) : super(
         shaderCallback: _unusedShaderCallback,
         blendMode: BlendMode.srcATop,
       );

  static Shader _unusedShaderCallback(Rect bounds) => const LinearGradient(
    colors: [Colors.transparent, Colors.transparent],
  ).createShader(bounds);

  final ValueListenable<bool>? scrolling;
  final LinearGradient gradient;
  final double travel;

  @override
  RenderShaderMask createRenderObject(BuildContext context) =>
      _RenderShimmerMask(scrolling, gradient, travel);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderShimmerMask renderObject,
  ) {
    renderObject.update(scrolling, gradient, travel);
  }
}

class _RenderShimmerMask extends RenderShaderMask {
  _RenderShimmerMask(this._scrolling, this._gradient, this._travel)
    : super(
        shaderCallback: _ShimmerMask._unusedShaderCallback,
        blendMode: BlendMode.srcATop,
      );

  // All visible placeholders use the same sweep. Scrolling masks retain their
  // last painted phase even when another viewport keeps the clock running.
  static final _active = <_RenderShimmerMask>{};
  static final _ticker = Ticker(_tick);
  static const _periodUs = 1400000;
  static int _startUs = 0;
  static int _phaseUs = 0;

  static void _tick(Duration elapsed) {
    _phaseUs = (_startUs + elapsed.inMicroseconds) % _periodUs;
    for (final mask in _active) {
      mask._phase = _phaseUs / _periodUs;
      mask.markNeedsPaint();
    }
  }

  ValueListenable<bool>? _scrolling;
  double _phase = 0;
  LinearGradient _gradient;
  double _travel;

  void _syncActivity() {
    if (_scrolling?.value ?? false) {
      _pause();
    } else if (_active.add(this)) {
      if (!_ticker.isActive) {
        _startUs = (_phase * _periodUs).round();
        _phaseUs = _startUs;
        _ticker.start();
      }
      _phase = _phaseUs / _periodUs;
      markNeedsPaint();
    }
  }

  void _pause() {
    if (_active.remove(this) && _active.isEmpty) _ticker.stop();
  }

  void update(
    ValueListenable<bool>? scrolling,
    LinearGradient gradient,
    double travel,
  ) {
    if (!identical(_scrolling, scrolling)) {
      if (attached) _scrolling?.removeListener(_syncActivity);
      _scrolling = scrolling;
      if (attached) {
        _scrolling?.addListener(_syncActivity);
        _syncActivity();
      }
    }
    if (_gradient != gradient || _travel != travel) {
      _gradient = gradient;
      _travel = travel;
      _invalidateShaders();
      markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scrolling?.addListener(_syncActivity);
    _syncActivity();
  }

  @override
  void detach() {
    _scrolling?.removeListener(_syncActivity);
    _pause();
    _invalidateShaders();
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  static const int _shaderSteps = 32;
  final Map<int, Shader> _cachedShaders = <int, Shader>{};
  Size? _cachedShaderSize;

  void _invalidateShaders() {
    _cachedShaders.clear();
    _cachedShaderSize = null;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final content = child;
    if (content == null) {
      layer = null;
      return;
    }
    if (_cachedShaderSize != size) {
      _cachedShaders.clear();
      _cachedShaderSize = size;
    }
    // Quantize shimmer shift so 60-120fps frames reuse cached Shader handles.
    final step = (_phase * _shaderSteps).round().clamp(0, _shaderSteps);
    final shader = _cachedShaders.putIfAbsent(step, () {
      final quantizedPhase = step / _shaderSteps;
      final shift = (quantizedPhase * 2 - 1) * _travel;
      final bounds = Offset.zero & size;
      return _gradient.createShader(
        bounds.shift(Offset(bounds.width, bounds.height) * shift),
      );
    });
    layer ??= ShaderMaskLayer();
    layer!
      ..shader = shader
      ..maskRect = offset & size
      ..blendMode = BlendMode.srcATop;
    context.pushLayer(layer!, defaultPaint, offset);
  }

  void defaultPaint(PaintingContext context, Offset offset) {
    final content = child;
    if (content != null) {
      context.paintChild(content, offset);
    }
  }
}

class ShimmerContainer extends StatelessWidget {
  const ShimmerContainer({
    super.key,
    this.width,
    this.height,
    this.borderRadius,
    this.color,
  });

  final double? width;
  final double? height;
  final double? borderRadius;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedRadius = borderRadius ?? AppDesignTokens.of(context).radiusCompact;

    final baseColor = isDark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerHighest;

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color ?? baseColor,
        borderRadius: BorderRadius.circular(resolvedRadius),
      ),
    );
  }
}
