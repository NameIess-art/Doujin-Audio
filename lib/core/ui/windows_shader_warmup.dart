import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../widgets/app_edge_fade_mask.dart';
import '../widgets/app_glass_surface.dart';
import 'app_styles.dart';

bool _baseShadersWarmedUp = false;
bool _glassShadersWarmedUp = false;

/// Pre-compiles Windows Skia OpenGL/ANGLE on-screen swapchain shaders that
/// otherwise compile lazily on first user interactions:
/// - First scroll (header collapse Opacity/ColorFilter, top-clipped pills,
///   edge-fade masks, scrollbar thumb, fast-scroll BackdropFilter sigma 8).
/// - First dialog / bottom sheet / snackbar (AppModalBackground sigma 8 +
///   composed alpha blur, overlay BoxShadow blurs).
/// - First right-click / popup menu (shadow blurs, glass sigma 10, vertical &
///   horizontal dstIn ShaderMask edge fades).
/// - First card click / hover / focus (AppTapHighlight 4-stop radial ripple,
///   RRect/Stadium clips, focus ring) and first route push chrome gradient.
///
/// Renders for a single post-startup frame completely behind [child]'s opaque
/// Scaffold so zero pixels are ever visible on screen while Skia compiles
/// programs against the real on-screen EGL framebuffer and devicePixelRatio.
class WindowsScrollShaderWarmUpHost extends StatefulWidget {
  const WindowsScrollShaderWarmUpHost({
    super.key,
    required this.glassEnabled,
    required this.child,
  });

  final bool glassEnabled;
  final Widget child;

  @override
  State<WindowsScrollShaderWarmUpHost> createState() =>
      _WindowsScrollShaderWarmUpHostState();
}

class _WindowsScrollShaderWarmUpHostState
    extends State<WindowsScrollShaderWarmUpHost> {
  bool _warmingUp = false;
  bool _warmUpGlassThisFrame = false;

  bool get _canRunWarmUp =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.windows &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void initState() {
    super.initState();
    _scheduleIfNeeded();
  }

  @override
  void didUpdateWidget(covariant WindowsScrollShaderWarmUpHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.glassEnabled && widget.glassEnabled) {
      _scheduleIfNeeded();
    }
  }

  void _scheduleIfNeeded() {
    if (!_canRunWarmUp || _warmingUp) return;
    final needBase = !_baseShadersWarmedUp;
    final needGlass = widget.glassEnabled && !_glassShadersWarmedUp;
    if (!needBase && !needGlass) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final runBase = !_baseShadersWarmedUp;
      final runGlass = widget.glassEnabled && !_glassShadersWarmedUp;
      if (!runBase && !runGlass) return;
      _baseShadersWarmedUp = true;
      if (runGlass) _glassShadersWarmedUp = true;
      setState(() {
        _warmingUp = true;
        _warmUpGlassThisFrame = runGlass;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_warmingUp) return;
        setState(() {
          _warmingUp = false;
          _warmUpGlassThisFrame = false;
        });
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    // Keep a constant 2-child Stack so toggling _warmingUp never changes
    // widget.child's slot or resets MainScreen's subtree state.
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_warmingUp)
          _WindowsScrollShaderWarmUpLayer(includeGlass: _warmUpGlassThisFrame)
        else
          const SizedBox.shrink(),
        widget.child,
      ],
    );
  }
}

class _WindowsScrollShaderWarmUpLayer extends StatefulWidget {
  const _WindowsScrollShaderWarmUpLayer({required this.includeGlass});

  final bool includeGlass;

  @override
  State<_WindowsScrollShaderWarmUpLayer> createState() =>
      _WindowsScrollShaderWarmUpLayerState();
}

class _WindowsScrollShaderWarmUpLayerState
    extends State<_WindowsScrollShaderWarmUpLayer> {
  static final ui.ImageFilter _modalBlurFilter = ui.ImageFilter.blur(
    sigmaX: 8,
    sigmaY: 8,
    tileMode: ui.TileMode.clamp,
  );
  static final ui.ImageFilter _modalFadedBlurFilter = ui.ImageFilter.blur(
    sigmaX: 4,
    sigmaY: 4,
    tileMode: ui.TileMode.clamp,
  );

  final BackdropKey _blur16GroupKey = BackdropKey();
  final BackdropKey _blur10GroupKey = BackdropKey();
  final BackdropKey _blur8GroupKey = BackdropKey();
  final BackdropKey _modulateBlur16GroupKey = BackdropKey();
  final BackdropKey _modulateBlur8GroupKey = BackdropKey();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pillRadius = BorderRadius.circular(
      AppPageHeaderMetrics.buttonSize / 2,
    );
    const pillBorder = Border.fromBorderSide(
      BorderSide(color: Color(0x33FFFFFF)),
    );
    const sampleTextStyle = TextStyle(
      fontSize: 14,
      color: Color(0xFFFFFFFF),
      decoration: TextDecoration.none,
    );

    Widget buildSolidCapsule() => RepaintBoundary(
      child: ClipRRect(
        borderRadius: pillRadius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHigh,
            borderRadius: pillRadius,
            border: pillBorder,
          ),
          child: const SizedBox(
            width: 84,
            height: 38,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(width: 8),
                Icon(
                  Icons.library_music_rounded,
                  size: 18,
                  color: Colors.white,
                ),
                SizedBox(width: 4),
                Text('A音0', style: sampleTextStyle, maxLines: 1),
              ],
            ),
          ),
        ),
      ),
    );

    Widget buildGlassPill({
      required double sigma,
      required BlendMode blendMode,
      double blurProgress = 1,
    }) => RepaintBoundary(
      child: AppGlassSurface(
        backgroundColor: cs.surfaceContainerHigh,
        borderRadius: pillRadius,
        blurSigma: sigma,
        blurProgress: blurProgress,
        blendMode: blendMode,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: pillRadius,
            border: pillBorder,
          ),
          child: const SizedBox(
            width: 44,
            height: 28,
            child: Center(
              child: Text('A', style: sampleTextStyle, maxLines: 1),
            ),
          ),
        ),
      ),
    );

    Widget buildStadiumGlassPill(double sigma) => ClipPath(
      clipper: const ShapeBorderClipper(shape: StadiumBorder()),
      child: BackdropFilter.grouped(
        filter: ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: ui.TileMode.clamp,
        ),
        child: ColoredBox(
          color: cs.surfaceContainerHigh.withValues(alpha: 0.68),
          child: const SizedBox(
            width: 44,
            height: 24,
            child: Center(
              child: Text('A', style: sampleTextStyle, maxLines: 1),
            ),
          ),
        ),
      ),
    );

    return IgnorePointer(
      child: ExcludeSemantics(
        child: ExcludeFocus(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 144,
              height: 144,
              child: ClipRect(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(child: ColoredBox(color: cs.surface)),
                    // Top and bottom 5-stop header/dock fade masks.
                    const Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: 72,
                      child: AppEdgeFadeMask(
                        direction: AppEdgeFadeDirection.towardTop,
                      ),
                    ),
                    const Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 72,
                      child: AppEdgeFadeMask(
                        direction: AppEdgeFadeDirection.towardBottom,
                      ),
                    ),
                    // Non-glass TopPageHeader collapse: OpacityLayer both
                    // inside bounds and crossing y < 0 (viewport top clip).
                    Positioned(
                      left: 4,
                      top: 0,
                      child: Transform.translate(
                        offset: const Offset(0, 6),
                        child: Opacity(
                          opacity: 0.65,
                          child: buildSolidCapsule(),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 4,
                      top: 0,
                      child: Transform.translate(
                        offset: const Offset(0, -6),
                        child: Opacity(
                          opacity: 0.45,
                          child: buildSolidCapsule(),
                        ),
                      ),
                    ),
                    // AppModalBackground full-screen dialog/sheet blur (sigma 8
                    // + alpha-composed blur), active even when barGlass is off.
                    Positioned(
                      left: 4,
                      top: 44,
                      width: 32,
                      height: 24,
                      child: ClipRect(
                        child: BackdropFilter(
                          filter: _modalBlurFilter,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 40,
                      top: 44,
                      width: 32,
                      height: 24,
                      child: ClipRect(
                        child: BackdropFilter(
                          filter: _modalFadedBlurFilter,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                    // Popup menu / dialog / snackbar Gaussian BoxShadow blurs.
                    Positioned(
                      left: 78,
                      top: 44,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHigh,
                          borderRadius: AppRadius.borderSection,
                          boxShadow: [
                            BoxShadow(
                              color: cs.shadow.withValues(alpha: 0.24),
                              blurRadius: 24,
                              spreadRadius: -4,
                              offset: const Offset(0, 10),
                            ),
                            BoxShadow(
                              color: cs.shadow.withValues(alpha: 0.14),
                              blurRadius: 18,
                              spreadRadius: -5,
                              offset: const Offset(0, 8),
                            ),
                            BoxShadow(
                              color: cs.shadow.withValues(alpha: 0.12),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: const SizedBox(width: 44, height: 28),
                      ),
                    ),
                    // StadiumBorder ClipPath pill & scrollbar thumb fade.
                    Positioned(
                      left: 4,
                      top: 76,
                      child: ClipPath(
                        clipper: const ShapeBorderClipper(
                          shape: StadiumBorder(),
                        ),
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            color: cs.surfaceContainerHigh,
                            shape: const StadiumBorder(
                              side: BorderSide(color: Color(0x33FFFFFF)),
                            ),
                          ),
                          child: const SizedBox(width: 56, height: 28),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 4,
                      top: 12,
                      child: Opacity(
                        opacity: 0.6,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: cs.onSurfaceVariant,
                            borderRadius: AppRadius.borderMicro,
                          ),
                          child: const SizedBox(width: 8, height: 48),
                        ),
                      ),
                    ),
                    // Horizontal & vertical dstIn ShaderMask edge fades
                    // (HorizontalEdgeFadeScroll & compact UnifiedPopupMenu).
                    Positioned(
                      left: 64,
                      top: 76,
                      width: 34,
                      height: 24,
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (bounds) => const LinearGradient(
                          colors: [
                            Colors.transparent,
                            Colors.black,
                            Colors.black,
                            Colors.transparent,
                          ],
                          stops: [0.0, 0.15, 0.85, 1.0],
                        ).createShader(bounds),
                        child: ColoredBox(color: cs.surfaceContainerHigh),
                      ),
                    ),
                    Positioned(
                      left: 102,
                      top: 76,
                      width: 34,
                      height: 24,
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (bounds) => const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.white,
                            Colors.white,
                            Colors.transparent,
                          ],
                          stops: [0.0, 0.2, 0.8, 1.0],
                        ).createShader(bounds),
                        child: ColoredBox(color: cs.surfaceContainerHigh),
                      ),
                    ),
                    // First click/tap 4-stop radial ripple (AppTapHighlight),
                    // Windows 2px focus ring, and route push shadow gradient.
                    Positioned(
                      left: 4,
                      top: 108,
                      width: 132,
                      height: 32,
                      child: CustomPaint(
                        painter: _InteractionEffectsWarmUpPainter(
                          accent: cs.primary,
                        ),
                      ),
                    ),
                    if (widget.includeGlass) ...[
                      // Glass collapse: ColorFilter(modulate) + BackdropGroup
                      // crossing y < 0 (viewport top clip) at sigma 16 and
                      // inside bounds at sigma 8 (fast scroll).
                      Positioned(
                        left: 4,
                        top: 0,
                        child: Transform.translate(
                          offset: const Offset(0, -6),
                          child: ColorFiltered(
                            colorFilter: ColorFilter.mode(
                              Colors.white.withValues(alpha: 0.65),
                              BlendMode.modulate,
                            ),
                            child: BackdropGroup(
                              backdropKey: _modulateBlur16GroupKey,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  buildGlassPill(
                                    sigma: AppGlassSurface.defaultBlurSigma,
                                    blendMode: BlendMode.src,
                                  ),
                                  buildGlassPill(
                                    sigma: AppGlassSurface.defaultBlurSigma,
                                    blendMode: BlendMode.srcOver,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 4,
                        top: 36,
                        child: ColorFiltered(
                          colorFilter: ColorFilter.mode(
                            Colors.white.withValues(alpha: 0.65),
                            BlendMode.modulate,
                          ),
                          child: BackdropGroup(
                            backdropKey: _modulateBlur8GroupKey,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                buildGlassPill(
                                  sigma: 8,
                                  blendMode: BlendMode.src,
                                ),
                                buildGlassPill(
                                  sigma: 8,
                                  blendMode: BlendMode.srcOver,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      // Non-modulate BackdropGroup at sigma 16, 10 (popup menu),
                      // and 8 (secondary row fast-scroll & Stadium pills).
                      Positioned(
                        left: 4,
                        top: 68,
                        child: BackdropGroup(
                          backdropKey: _blur16GroupKey,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              buildStadiumGlassPill(
                                AppGlassSurface.defaultBlurSigma,
                              ),
                              buildGlassPill(
                                sigma: AppGlassSurface.defaultBlurSigma,
                                blendMode: BlendMode.src,
                              ),
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 4,
                        top: 94,
                        child: BackdropGroup(
                          backdropKey: _blur8GroupKey,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              buildGlassPill(
                                sigma: 8,
                                blendMode: BlendMode.src,
                              ),
                              buildGlassPill(
                                sigma: 8,
                                blendMode: BlendMode.srcOver,
                              ),
                              buildStadiumGlassPill(8),
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 4,
                        top: 112,
                        child: BackdropGroup(
                          backdropKey: _blur10GroupKey,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              buildGlassPill(
                                sigma: 10,
                                blendMode: BlendMode.srcOver,
                                blurProgress: 0.5,
                              ),
                              buildGlassPill(
                                sigma: 10,
                                blendMode: BlendMode.srcOver,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InteractionEffectsWarmUpPainter extends CustomPainter {
  const _InteractionEffectsWarmUpPainter({required this.accent});

  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. AppTapHighlight 4-stop radial ripple clipped to RRect + focus ring.
    const cardRect = Rect.fromLTWH(0, 2, 48, 28);
    final cardRRect = RRect.fromRectAndRadius(
      cardRect,
      const Radius.circular(AppRadius.card),
    );
    canvas.save();
    canvas.clipRRect(cardRRect);
    final center = cardRect.center;
    final waveColor = accent.withValues(alpha: 0.16);
    canvas.drawCircle(
      center,
      26,
      Paint()
        ..shader = ui.Gradient.radial(
          center,
          26,
          <Color>[
            waveColor,
            waveColor,
            waveColor.withValues(alpha: 0.07),
            waveColor.withValues(alpha: 0.0),
          ],
          const <double>[0.0, 0.72, 0.88, 1.0],
        ),
    );
    canvas.restore();
    canvas.drawRRect(
      cardRRect.deflate(1),
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );

    // 2. StadiumBorder clipped radial ripple (buttons & segmented pills).
    const pillRect = Rect.fromLTWH(54, 2, 48, 28);
    canvas.save();
    canvas.clipPath(const StadiumBorder().getOuterPath(pillRect));
    canvas.drawCircle(
      pillRect.center,
      24,
      Paint()
        ..shader = ui.Gradient.radial(
          pillRect.center,
          24,
          <Color>[
            waveColor,
            waveColor,
            waveColor.withValues(alpha: 0.07),
            waveColor.withValues(alpha: 0.0),
          ],
          const <double>[0.0, 0.72, 0.88, 1.0],
        ),
    );
    canvas.restore();

    // 3. _SlidingCoverChromePainter 3-stop horizontal edge shadow gradient.
    const shadowRect = Rect.fromLTWH(108, 0, 18, 32);
    canvas.drawRect(
      shadowRect,
      Paint()
        ..shader = ui.Gradient.linear(
          shadowRect.topLeft,
          shadowRect.topRight,
          const <Color>[
            Color(0x00000000),
            Color(0x08000000),
            Color(0x22000000),
          ],
          const <double>[0.0, 0.55, 1.0],
        ),
    );
  }

  @override
  bool shouldRepaint(_InteractionEffectsWarmUpPainter oldDelegate) =>
      oldDelegate.accent != accent;
}
