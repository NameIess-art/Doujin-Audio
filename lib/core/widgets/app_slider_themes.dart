import 'package:flutter/material.dart';

SliderThemeData appCompactSliderTheme(BuildContext context) =>
    SliderTheme.of(context).copyWith(
      trackHeight: 4,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
    );
SliderThemeData appPrecisionSliderTheme(BuildContext context) =>
    appCompactSliderTheme(context).copyWith(
      trackHeight: 3,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
    );
