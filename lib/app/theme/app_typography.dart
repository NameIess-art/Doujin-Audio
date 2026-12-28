import 'package:flutter/material.dart';

/// Semantic emphasis font weight per platform (Windows uses slightly lighter
/// weight because DirectWrite renders semi-bold crisper on CJK UI fonts).
FontWeight appEmphasisWeight(TargetPlatform platform) =>
    platform == TargetPlatform.windows ? FontWeight.w600 : FontWeight.w700;

/// Stronger headline/dialog title weight per platform.
FontWeight appStrongWeight(TargetPlatform platform) =>
    platform == TargetPlatform.windows ? FontWeight.w600 : FontWeight.w800;

/// Applies the app's 3-level readable text hierarchy (title / body / supporting)
/// while keeping tabular figures and platform typography metrics intact.
TextTheme applyAppTextThemeColors(
  TextTheme base,
  ColorScheme scheme, {
  bool highContrast = false,
}) {
  final bodyColor = highContrast
      ? scheme.onSurface
      : Color.alphaBlend(
          scheme.onSurface.withValues(alpha: 0.88),
          scheme.surface,
        );
  return base.copyWith(
    displayLarge: base.displayLarge?.copyWith(color: scheme.onSurface),
    displayMedium: base.displayMedium?.copyWith(color: scheme.onSurface),
    displaySmall: base.displaySmall?.copyWith(color: scheme.onSurface),
    headlineLarge: base.headlineLarge?.copyWith(color: scheme.onSurface),
    headlineMedium: base.headlineMedium?.copyWith(color: scheme.onSurface),
    headlineSmall: base.headlineSmall?.copyWith(color: scheme.onSurface),
    titleLarge: base.titleLarge?.copyWith(color: scheme.onSurface),
    titleMedium: base.titleMedium?.copyWith(color: scheme.onSurface),
    titleSmall: base.titleSmall?.copyWith(color: scheme.onSurface),
    bodyLarge: base.bodyLarge?.copyWith(color: bodyColor),
    bodyMedium: base.bodyMedium?.copyWith(color: bodyColor),
    bodySmall: base.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
    labelLarge: base.labelLarge?.copyWith(color: bodyColor),
    labelMedium: base.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
    labelSmall: base.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
  );
}

const _windowsChineseFontFallback = <String>[
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Yu Gothic UI',
  'Yu Gothic',
  'Meiryo UI',
  'Meiryo',
];

const _windowsJapaneseFontFallback = <String>[
  'Yu Gothic UI',
  'Yu Gothic',
  'Meiryo UI',
  'Meiryo',
  'Microsoft YaHei UI',
  'Microsoft YaHei',
];

/// Returns explicit CJK fallback families on Windows so Latin-only `Outfit`
/// does not mix Japanese `Yu Gothic` medium glyphs with Chinese `Microsoft YaHei`
/// regular glyphs on the same line.
List<String>? appFontFamilyFallbackFor({
  required TargetPlatform platform,
  Locale? locale,
}) {
  if (platform != TargetPlatform.windows) return null;
  return locale?.languageCode == 'ja'
      ? _windowsJapaneseFontFallback
      : _windowsChineseFontFallback;
}

const TextStyle appTabularDigitsStyle = TextStyle(
  fontFamily: 'Outfit',
  fontFeatures: [FontFeature.tabularFigures()],
  leadingDistribution: TextLeadingDistribution.even,
);

TextTheme buildAppTabularTextTheme(TextStyle base) => TextTheme(
  displayLarge: base,
  displayMedium: base,
  displaySmall: base,
  headlineLarge: base,
  headlineMedium: base,
  headlineSmall: base,
  titleLarge: base,
  titleMedium: base,
  titleSmall: base,
  bodyLarge: base,
  bodyMedium: base,
  bodySmall: base,
  labelLarge: base,
  labelMedium: base,
  labelSmall: base,
);

const TextTheme appDefaultTabularTextTheme = TextTheme(
  displayLarge: appTabularDigitsStyle,
  displayMedium: appTabularDigitsStyle,
  displaySmall: appTabularDigitsStyle,
  headlineLarge: appTabularDigitsStyle,
  headlineMedium: appTabularDigitsStyle,
  headlineSmall: appTabularDigitsStyle,
  titleLarge: appTabularDigitsStyle,
  titleMedium: appTabularDigitsStyle,
  titleSmall: appTabularDigitsStyle,
  bodyLarge: appTabularDigitsStyle,
  bodyMedium: appTabularDigitsStyle,
  bodySmall: appTabularDigitsStyle,
  labelLarge: appTabularDigitsStyle,
  labelMedium: appTabularDigitsStyle,
  labelSmall: appTabularDigitsStyle,
);

const TextTheme appWindowsTextTheme = TextTheme(
  displayLarge: TextStyle(
    fontSize: 56,
    fontWeight: FontWeight.w600,
    height: 1.15,
  ),
  displayMedium: TextStyle(
    fontSize: 44,
    fontWeight: FontWeight.w600,
    height: 1.15,
  ),
  displaySmall: TextStyle(
    fontSize: 38,
    fontWeight: FontWeight.w600,
    height: 1.2,
  ),
  headlineLarge: TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w600,
    height: 1.2,
  ),
  headlineMedium: TextStyle(
    fontSize: 30,
    fontWeight: FontWeight.w600,
    height: 1.2,
  ),
  headlineSmall: TextStyle(
    fontSize: 24,
    fontWeight: FontWeight.w600,
    height: 1.25,
  ),
  titleLarge: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, height: 1.3),
  titleMedium: TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 1.4,
  ),
  titleSmall: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.4),
  bodyLarge: TextStyle(fontSize: 15, fontWeight: FontWeight.w400, height: 1.5),
  bodyMedium: TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 1.45,
  ),
  bodySmall: TextStyle(fontSize: 12, fontWeight: FontWeight.w400, height: 1.4),
  labelLarge: TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 1.35,
  ),
  labelMedium: TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 1.35,
  ),
  labelSmall: TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w400,
    height: 1.35,
  ),
);

const TextTheme appMobileTextTheme = TextTheme(
  displayLarge: TextStyle(
    fontSize: 57,
    fontWeight: FontWeight.w700,
    height: 1.15,
  ),
  displayMedium: TextStyle(
    fontSize: 45,
    fontWeight: FontWeight.w700,
    height: 1.15,
  ),
  displaySmall: TextStyle(
    fontSize: 38,
    fontWeight: FontWeight.w700,
    height: 1.2,
  ),
  headlineLarge: TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w800,
    height: 1.2,
  ),
  headlineMedium: TextStyle(
    fontWeight: FontWeight.w800,
    fontSize: 31,
    height: 1.2,
  ),
  headlineSmall: TextStyle(
    fontWeight: FontWeight.w800,
    fontSize: 20,
    height: 1.25,
  ),
  titleLarge: TextStyle(
    fontWeight: FontWeight.w700,
    fontSize: 18,
    height: 1.3,
  ),
  titleMedium: TextStyle(
    fontWeight: FontWeight.w700,
    fontSize: 15,
    height: 1.25,
  ),
  titleSmall: TextStyle(
    fontWeight: FontWeight.w600,
    fontSize: 13,
    height: 1.3,
  ),
  bodyLarge: TextStyle(fontSize: 15, height: 1.5),
  bodyMedium: TextStyle(fontSize: 14, height: 1.5),
  bodySmall: TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.4,
  ),
  labelLarge: TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.1,
    height: 1.35,
  ),
  labelMedium: TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    height: 1.35,
  ),
  labelSmall: TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 1.35,
  ),
);
