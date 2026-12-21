import 'package:flutter/material.dart';

import '../../core/widgets/app_glass_surface.dart';
import '../../core/widgets/scroll_activity_gate.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';

class AppDockPanel extends StatelessWidget {
  const AppDockPanel({
    super.key,
    required this.child,
    this.showTopHighlight = true,
    this.tinyMode = false,
    this.radius = AppRadius.pill,
    this.blurSigma = AppGlassSurface.defaultBlurSigma,
    this.blurProgress = 1,
    this.surfaceOpacity = 1,
  });

  final Widget child;
  final double radius;
  final double blurSigma;
  final double blurProgress;
  final double surfaceOpacity;
  final bool showTopHighlight;
  final bool tinyMode;

  @override
  Widget build(BuildContext context) {
    final opacity = surfaceOpacity.clamp(0.0, 1.0);
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = AppDesignTokens.of(context);
    final bgColor = opacity >= 1
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerHigh.withValues(
            alpha: cs.surfaceContainerHigh.a * opacity,
          );
    final glassEnabled = tokens.barGlassEnabled;
    final rawBorderColor = appOverlayBorderColor(cs, tokens, elevated: true);
    final borderColor = opacity >= 1
        ? rawBorderColor
        : rawBorderColor.withValues(alpha: rawBorderColor.a * opacity);
    final borderRadius = BorderRadius.circular(radius);
    final decoratedContent = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        border: Border.all(color: borderColor),
      ),
      child: Stack(
        children: [
          if (showTopHighlight && !tinyMode && opacity > 0.01)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: borderRadius,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withValues(
                          alpha: (isDark ? 0.12 : 0.38) * opacity,
                        ),
                        Colors.white.withValues(alpha: 0),
                      ],
                      stops: const [0, 0.08],
                    ),
                  ),
                ),
              ),
            ),
          child,
        ],
      ),
    );
    Widget buildGlass(bool fastScrolling) => AppGlassSurface(
      enabled: glassEnabled,
      blurSigma: fastScrolling && blurSigma > 8 ? 8 : blurSigma,
      blurProgress: blurProgress,
      borderRadius: borderRadius,
      backgroundColor: bgColor,
      child: decoratedContent,
    );
    final fastScroll = glassEnabled && blurSigma > 8
        ? ScrollActivityGate.fastScrollingListenableOf(context)
        : null;
    if (fastScroll == null) {
      return buildGlass(false);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: fastScroll,
      builder: (context, fast, _) => buildGlass(fast),
    );
  }
}
