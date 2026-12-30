import 'package:flutter/material.dart';

import '../../core/widgets/app_glass_surface.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';

class AppDockPanel extends StatelessWidget {
  const AppDockPanel({
    super.key,
    required this.child,
    this.showTopHighlight = true,
    this.tinyMode = false,
    this.radius,
    this.blurSigma = AppGlassSurface.defaultBlurSigma,
    this.blurProgress = 1,
    this.surfaceOpacity = 1,
  });

  final Widget child;
  final double? radius;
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
    final chrome = appFloatingChromeColor(cs);
    final bgColor = opacity >= 1
        ? chrome
        : chrome.withValues(
            alpha: chrome.a * opacity,
          );
    final glassEnabled = tokens.barGlassEnabled;
    final rawBorderColor = appOverlayBorderColor(cs, tokens, elevated: true);
    final borderColor = opacity >= 1
        ? rawBorderColor
        : rawBorderColor.withValues(alpha: rawBorderColor.a * opacity);
    final resolvedRadius = radius ?? tokens.radiusCapsule;
    final borderRadius = BorderRadius.circular(resolvedRadius);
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
    return AppGlassSurface(
      enabled: glassEnabled,
      blurSigma: blurSigma,
      blurProgress: blurProgress,
      borderRadius: borderRadius,
      backgroundColor: bgColor,
      child: decoratedContent,
    );
  }
}
