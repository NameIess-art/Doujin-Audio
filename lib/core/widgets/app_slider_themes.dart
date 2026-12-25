import 'package:flutter/material.dart';

SliderThemeData appCompactSliderTheme(BuildContext context) {
  final isWindows = Theme.of(context).platform == TargetPlatform.windows;
  return SliderTheme.of(context).copyWith(
    trackHeight: 4,
    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
    overlayShape: RoundSliderOverlayShape(overlayRadius: isWindows ? 12 : 18),
    tickMarkShape: SliderTickMarkShape.noTickMark,
    showValueIndicator: ShowValueIndicator.never,
  );
}

SliderThemeData appPrecisionSliderTheme(BuildContext context) {
  final isWindows = Theme.of(context).platform == TargetPlatform.windows;
  return appCompactSliderTheme(context).copyWith(
    trackHeight: 3,
    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
    overlayShape: RoundSliderOverlayShape(overlayRadius: isWindows ? 10 : 16),
  );
}
