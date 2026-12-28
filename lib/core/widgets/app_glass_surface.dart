import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../ui/app_styles.dart';

/// Keeps surfaces inside centered dialogs and panels solid.
class AppSolidSurfaceScope extends InheritedWidget {
  const AppSolidSurfaceScope({super.key, required super.child});

  static bool isActiveOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppSolidSurfaceScope>() != null;

  @override
  bool updateShouldNotify(AppSolidSurfaceScope oldWidget) => false;
}

/// Blurs only this surface's backdrop; foreground animation stays isolated.
class AppGlassSurface extends StatelessWidget {
  const AppGlassSurface({
    super.key,
    required this.child,
    required this.backgroundColor,
    this.borderRadius = BorderRadius.zero,
    this.clipper,
    this.blurSigma = defaultBlurSigma,
    this.blurProgress = 1,
    this.blendMode = BlendMode.srcOver,
    this.enabled = true,
  }) : assert(blurSigma >= 0 && blurSigma < double.infinity),
       assert(blurProgress >= 0 && blurProgress <= 1);

  static const double defaultBlurSigma = AppGlassBlur.chrome;
  static const double darkGlassOpacity = 0.68;
  static const double lightGlassOpacity = 0.66;
  static const int _fadeSteps = 16;
  static const int _maxBlurFilters = 16;
  static const int _maxFadeFilters = 128;

  static final Map<double, ui.ImageFilter> _blurFilters =
      <double, ui.ImageFilter>{};
  static final _fadeFilters = <(double, int), ui.ImageFilter>{};

  // Modal backdrops and bar surfaces share quantized pure blur kernels so
  // Impeller never swaps between ImageFilter.compose(ColorFilter, blur) and
  // plain ImageFilter.blur during open/close animations.
  static ui.ImageFilter blurFilterFor(double sigma, double progress) {
    final base = _blurFilters.putIfAbsent(sigma, () {
      if (_blurFilters.length >= _maxBlurFilters) {
        _blurFilters.remove(_blurFilters.keys.first);
      }
      return ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: ui.TileMode.clamp,
      );
    });
    if (progress >= 1 || progress <= 0) return base;
    final step = (_fadeSteps * progress).round().clamp(1, _fadeSteps);
    if (step == _fadeSteps) return base;
    return _fadeFilters.putIfAbsent((sigma, step), () {
      if (_fadeFilters.length >= _maxFadeFilters) {
        _fadeFilters.remove(_fadeFilters.keys.first);
      }
      final stepSigma = sigma * (step / _fadeSteps);
      return ui.ImageFilter.blur(
        sigmaX: stepSigma,
        sigmaY: stepSigma,
        tileMode: ui.TileMode.clamp,
      );
    });
  }

  final Widget child;
  final Color backgroundColor;
  final BorderRadius borderRadius;
  final CustomClipper<RRect>? clipper;
  final double blurSigma;
  final double blurProgress;
  final BlendMode blendMode;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final opacity = Theme.of(context).brightness == Brightness.dark
        ? darkGlassOpacity
        : lightGlassOpacity;
    final applyBlur = enabled && !AppSolidSurfaceScope.isActiveOf(context);
    final content = ColoredBox(
      color: backgroundColor.withValues(
        alpha: backgroundColor.a * (applyBlur ? opacity : 1),
      ),
      child: RepaintBoundary(child: child),
    );
    final surface = ClipRRect(
      borderRadius: borderRadius,
      clipper: clipper,
      child: applyBlur
          ? BackdropFilter.grouped(
              enabled:
                  backgroundColor.a > 0 && blurSigma > 0 && blurProgress > 0,
              blendMode: blendMode,
              // Reuse the static blur kernel with cached alpha steps instead of
              // allocating a new ImageFilter.blur on every animation frame.
              filter: blurFilterFor(blurSigma, blurProgress),
              child: content,
            )
          : content,
    );
    // Keep the clip and filter in the layer tree when a scrolling backdrop
    // repaints. The engine still samples the current pixels behind the glass.
    return applyBlur ? RepaintBoundary(child: surface) : surface;
  }
}
