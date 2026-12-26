import 'dart:math' as math;

import 'package:flutter/material.dart';

double appColorContrastRatio(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

/// Picks a refined dark ink or pure white foreground that satisfies [minContrast]
/// against [background], falling back to whichever achieves higher contrast.
Color appReadableOnColor(Color background, {double minContrast = 4.5}) {
  const darkInk = Color(0xFF18191D);
  final darkRatio = appColorContrastRatio(darkInk, background);
  final whiteRatio = appColorContrastRatio(Colors.white, background);
  if (darkRatio >= minContrast || whiteRatio >= minContrast) {
    return darkRatio >= whiteRatio ? darkInk : Colors.white;
  }
  final blackRatio = appColorContrastRatio(Colors.black, background);
  return blackRatio >= whiteRatio ? Colors.black : Colors.white;
}

/// Adjusts [accent] lightness when needed so icons, active labels, and progress
/// rings remain clearly legible against [surface] in both light and dark modes.
Color appReadableAccentColor(
  Color accent,
  Color surface, {
  double minContrast = 3.0,
  double? targetContrast,
}) {
  final goal = targetContrast ?? minContrast;
  final threshold = math.max(minContrast, goal);
  if (appColorContrastRatio(accent, surface) >= threshold) return accent;
  final isDarkSurface =
      ThemeData.estimateBrightnessForColor(surface) == Brightness.dark;
  final hsl = HSLColor.fromColor(accent);
  for (var step = 1; step <= 18; step++) {
    final targetLightness = isDarkSurface
        ? (hsl.lightness + step * 0.045).clamp(0.0, 0.88)
        : (hsl.lightness - step * 0.045).clamp(0.16, 1.0);
    final candidate = hsl.withLightness(targetLightness).toColor();
    if (appColorContrastRatio(candidate, surface) >= threshold) {
      return candidate;
    }
  }
  return isDarkSurface ? const Color(0xFFD2D6DE) : const Color(0xFF363A45);
}
