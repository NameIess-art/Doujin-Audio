import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/ui/color_contrast.dart';
import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_edit_panel.dart' show appEditPanelActionStyle;
import '../../core/widgets/app_tap_highlight.dart';

import '../../core/persistence/persisted_state_reloader.dart';
import '../../core/persistence/app_preferences.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import 'app_design_tokens.dart';
import 'app_styles.dart';

export '../../core/ui/color_contrast.dart';

Color _tintDarkSurface(Color base, Color accent, double amount) =>
    Color.alphaBlend(accent.withValues(alpha: amount), base);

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

/// Applies the app's OLED pure-black canvas with distinct tinted dark container
/// elevation steps so cards, overlays, and shimmers remain clearly separated.
ColorScheme applyPureBlackSurface(ColorScheme scheme) {
  if (scheme.brightness != Brightness.dark) return scheme;
  const black = Color(0xFF000000);
  final accent = scheme.primary;
  final containerLow = _tintDarkSurface(const Color(0xFF0B0C0F), accent, 0.020);
  final container = _tintDarkSurface(const Color(0xFF131419), accent, 0.028);
  final containerHigh = _tintDarkSurface(
    const Color(0xFF1B1D23),
    accent,
    0.036,
  );
  final containerHighest = _tintDarkSurface(
    const Color(0xFF252830),
    accent,
    0.044,
  );
  return scheme.copyWith(
    surface: black,
    surfaceDim: black,
    surfaceBright: containerHigh,
    surfaceContainerLowest: black,
    surfaceContainerLow: containerLow,
    surfaceContainer: container,
    surfaceContainerHigh: containerHigh,
    surfaceContainerHighest: containerHighest,
  );
}

/// Applies the app's calibrated light, dark, or pure-black surface elevation
/// ramp to any generated [ColorScheme], keeping cover-derived detail palettes
/// visually cohesive with the rest of the application.
ColorScheme applyAppSurfaceRamp(
  ColorScheme scheme, {
  required Color seedColor,
  bool pureBlack = false,
  bool highContrast = false,
  Color? surfaceOverride,
}) {
  if (scheme.brightness == Brightness.light) {
    final lightSurface =
        surfaceOverride ??
        Color.alphaBlend(
          seedColor.withValues(alpha: highContrast ? 0.015 : 0.024),
          const Color(0xFFFAF9FB),
        );
    final neutralScale = highContrast ? 1.35 : 1.0;
    final tintScale = highContrast ? 0.55 : 1.0;
    Color stepLight(double neutralAlpha, double tintAlpha) => Color.alphaBlend(
      scheme.primary.withValues(alpha: tintAlpha * tintScale),
      Color.alphaBlend(
        Colors.black.withValues(alpha: neutralAlpha * neutralScale),
        lightSurface,
      ),
    );
    return scheme.copyWith(
      surface: lightSurface,
      surfaceBright: lightSurface,
      surfaceDim: Color.alphaBlend(
        Colors.black.withValues(alpha: 0.055 * neutralScale),
        lightSurface,
      ),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: stepLight(0.014, 0.012),
      surfaceContainer: stepLight(0.028, 0.018),
      surfaceContainerHigh: stepLight(0.044, 0.024),
      surfaceContainerHighest: stepLight(0.066, 0.030),
    );
  }

  if (pureBlack) {
    return applyPureBlackSurface(scheme);
  }

  final darkSurface =
      surfaceOverride ??
      Color.alphaBlend(
        seedColor.withValues(alpha: highContrast ? 0.025 : 0.040),
        const Color(0xFF111215),
      );
  final primary = scheme.primary;
  final liftScale = highContrast ? 1.20 : 1.0;
  final tintScale = highContrast ? 0.65 : 1.0;
  final containerLowest = Color.alphaBlend(
    Colors.black.withValues(alpha: 0.34),
    darkSurface,
  );
  final containerLow = _tintDarkSurface(
    Color.alphaBlend(
      Colors.white.withValues(alpha: 0.030 * liftScale),
      darkSurface,
    ),
    primary,
    0.016 * tintScale,
  );
  final container = _tintDarkSurface(
    Color.alphaBlend(
      Colors.white.withValues(alpha: 0.056 * liftScale),
      darkSurface,
    ),
    primary,
    0.024 * tintScale,
  );
  final containerHigh = _tintDarkSurface(
    Color.alphaBlend(
      Colors.white.withValues(alpha: 0.088 * liftScale),
      darkSurface,
    ),
    primary,
    0.032 * tintScale,
  );
  final containerHighest = _tintDarkSurface(
    Color.alphaBlend(
      Colors.white.withValues(alpha: 0.122 * liftScale),
      darkSurface,
    ),
    primary,
    0.040 * tintScale,
  );
  return scheme.copyWith(
    surface: darkSurface,
    surfaceDim: darkSurface,
    surfaceBright: containerHigh,
    surfaceContainerLowest: containerLowest,
    surfaceContainerLow: containerLow,
    surfaceContainer: container,
    surfaceContainerHigh: containerHigh,
    surfaceContainerHighest: containerHighest,
  );
}

/// Maps an arbitrary seed color to the closest Android splash/window surface
/// preset family so cold startup transitions stay visually cohesive.
ThemeAccentPreset nearestStartupPresetForColor(Color color) {
  final hsl = HSLColor.fromColor(color);
  if (hsl.saturation < 0.12 || hsl.lightness < 0.08 || hsl.lightness > 0.94) {
    return ThemeAccentPreset.gray;
  }
  final hue = hsl.hue;
  if (hue < 22 || hue >= 315) return ThemeAccentPreset.rose;
  if (hue < 72) return ThemeAccentPreset.yellow;
  if (hue < 172) return ThemeAccentPreset.teal;
  if (hue < 245) return ThemeAccentPreset.blue;
  return ThemeAccentPreset.purple;
}

final Map<(int, Brightness, bool, bool, int?, int?), ColorScheme>
_appColorSchemeCache =
    <(int, Brightness, bool, bool, int?, int?), ColorScheme>{};
const int _maxAppColorSchemeCacheEntries = 64;

ColorScheme buildAppColorScheme({
  required Color seedColor,
  required Brightness brightness,
  bool pureBlack = false,
  bool highContrast = false,
  Color? darkPrimaryOverride,
  Color? surfaceOverride,
}) {
  final effectivePureBlack = pureBlack && brightness == Brightness.dark;
  final effectiveDarkPrimary =
      brightness == Brightness.dark && !highContrast
      ? darkPrimaryOverride
      : null;
  final cacheKey = (
    seedColor.toARGB32(),
    brightness,
    effectivePureBlack,
    highContrast,
    effectiveDarkPrimary?.toARGB32(),
    surfaceOverride?.toARGB32(),
  );
  final cached = _appColorSchemeCache.remove(cacheKey);
  if (cached != null) {
    _appColorSchemeCache[cacheKey] = cached;
    return cached;
  }
  final computed = _computeAppColorScheme(
    seedColor: seedColor,
    brightness: brightness,
    pureBlack: effectivePureBlack,
    highContrast: highContrast,
    darkPrimaryOverride: effectiveDarkPrimary,
    surfaceOverride: surfaceOverride,
  );
  if (_appColorSchemeCache.length >= _maxAppColorSchemeCacheEntries) {
    _appColorSchemeCache.remove(_appColorSchemeCache.keys.first);
  }
  _appColorSchemeCache[cacheKey] = computed;
  return computed;
}

ColorScheme _computeAppColorScheme({
  required Color seedColor,
  required Brightness brightness,
  required bool pureBlack,
  required bool highContrast,
  Color? darkPrimaryOverride,
  Color? surfaceOverride,
}) {
  final effectivePureBlack = pureBlack && brightness == Brightness.dark;
  final contrastLevel = highContrast ? 1.0 : 0.0;
  final generated = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    contrastLevel: contrastLevel,
  );

  if (brightness == Brightness.light) {
    return applyAppSurfaceRamp(
      generated,
      seedColor: seedColor,
      highContrast: highContrast,
      surfaceOverride: surfaceOverride,
    );
  }

  final usePrimaryOverride = !highContrast && darkPrimaryOverride != null;
  final primary = usePrimaryOverride ? darkPrimaryOverride : generated.primary;
  Color onPrimary = generated.onPrimary;
  if (usePrimaryOverride && appColorContrastRatio(onPrimary, primary) < 4.5) {
    onPrimary = appReadableOnColor(primary);
  }
  final darkScheme = generated.copyWith(
    primary: primary,
    onPrimary: onPrimary,
    surfaceTint: primary,
  );
  return applyAppSurfaceRamp(
    darkScheme,
    seedColor: seedColor,
    pureBlack: effectivePureBlack,
    highContrast: highContrast,
    surfaceOverride: surfaceOverride,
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

const _tabularDigits = TextStyle(
  fontFamily: 'Outfit',
  fontFeatures: [FontFeature.tabularFigures()],
  leadingDistribution: TextLeadingDistribution.even,
);

TextTheme _buildTabularTextTheme(TextStyle base) => TextTheme(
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

const _tabularTextTheme = TextTheme(
  displayLarge: _tabularDigits,
  displayMedium: _tabularDigits,
  displaySmall: _tabularDigits,
  headlineLarge: _tabularDigits,
  headlineMedium: _tabularDigits,
  headlineSmall: _tabularDigits,
  titleLarge: _tabularDigits,
  titleMedium: _tabularDigits,
  titleSmall: _tabularDigits,
  bodyLarge: _tabularDigits,
  bodyMedium: _tabularDigits,
  bodySmall: _tabularDigits,
  labelLarge: _tabularDigits,
  labelMedium: _tabularDigits,
  labelSmall: _tabularDigits,
);

const _windowsTextTheme = TextTheme(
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

enum ThemeAccentPreset {
  red,
  rose,
  pink,
  purple,
  indigo,
  blue,
  sky,
  cyan,
  teal,
  green,
  olive,
  yellow,
  orange,
  brown,
  gray,
  monochrome,
}

extension ThemeAccentPresetValue on ThemeAccentPreset {
  /// Signature accent used directly in dark mode (and as the dark seed).
  Color get primaryColor => switch (this) {
    ThemeAccentPreset.red => const Color(0xFFFF8A80),
    ThemeAccentPreset.rose => const Color(0xFFFF9EB5),
    ThemeAccentPreset.pink => const Color(0xFFF2A6E8),
    ThemeAccentPreset.purple => const Color(0xFFC8A8FF),
    ThemeAccentPreset.indigo => const Color(0xFFA5B4FC),
    ThemeAccentPreset.blue => const Color(0xFF82B9FF),
    ThemeAccentPreset.sky => const Color(0xFF7AD0F5),
    ThemeAccentPreset.cyan => const Color(0xFF6BD6E0),
    ThemeAccentPreset.teal => const Color(0xFF6FD6C2),
    ThemeAccentPreset.green => const Color(0xFF86D993),
    ThemeAccentPreset.olive => const Color(0xFFB9D47A),
    ThemeAccentPreset.yellow => const Color(0xFFF5D76E),
    ThemeAccentPreset.orange => const Color(0xFFFFB074),
    ThemeAccentPreset.brown => const Color(0xFFD9B39B),
    ThemeAccentPreset.gray => const Color(0xFFB8BDC4),
    ThemeAccentPreset.monochrome => const Color(0xFFF5F5F7),
  };

  /// Distinct, saturated seed calibrated for crisp light-mode primaries.
  Color get lightSeedColor => switch (this) {
    ThemeAccentPreset.red => const Color(0xFFD93025),
    ThemeAccentPreset.rose => const Color(0xFFD81B60),
    ThemeAccentPreset.pink => const Color(0xFFC239B3),
    ThemeAccentPreset.purple => const Color(0xFF7C3AED),
    ThemeAccentPreset.indigo => const Color(0xFF4F46E5),
    ThemeAccentPreset.blue => const Color(0xFF1A73E8),
    ThemeAccentPreset.sky => const Color(0xFF0284C7),
    ThemeAccentPreset.cyan => const Color(0xFF0891B2),
    ThemeAccentPreset.teal => const Color(0xFF0D9488),
    ThemeAccentPreset.green => const Color(0xFF1E8E3E),
    ThemeAccentPreset.olive => const Color(0xFF658A1E),
    ThemeAccentPreset.yellow => const Color(0xFFB8860B),
    ThemeAccentPreset.orange => const Color(0xFFE06510),
    ThemeAccentPreset.brown => const Color(0xFF8D5534),
    ThemeAccentPreset.gray => const Color(0xFF5A6068),
    ThemeAccentPreset.monochrome => const Color(0xFF141417),
  };

  String get labelKey => 'theme_color_$name';

  Color bootstrapSurfaceColor(Brightness brightness, {bool pureBlack = false}) {
    if (pureBlack && brightness == Brightness.dark) {
      return const Color(0xFF000000);
    }
    final dark = brightness == Brightness.dark;
    return switch (this) {
      ThemeAccentPreset.red ||
      ThemeAccentPreset.rose ||
      ThemeAccentPreset.pink =>
        dark ? const Color(0xFF141112) : const Color(0xFFFFF8F8),
      ThemeAccentPreset.purple || ThemeAccentPreset.indigo =>
        dark ? const Color(0xFF131117) : const Color(0xFFFAF8FF),
      ThemeAccentPreset.blue ||
      ThemeAccentPreset.sky ||
      ThemeAccentPreset.cyan =>
        dark ? const Color(0xFF101218) : const Color(0xFFF7F9FF),
      ThemeAccentPreset.teal ||
      ThemeAccentPreset.green ||
      ThemeAccentPreset.olive =>
        dark ? const Color(0xFF101513) : const Color(0xFFF5FFF9),
      ThemeAccentPreset.yellow ||
      ThemeAccentPreset.orange ||
      ThemeAccentPreset.brown =>
        dark ? const Color(0xFF151310) : const Color(0xFFFFF9F2),
      ThemeAccentPreset.gray || ThemeAccentPreset.monochrome =>
        dark ? const Color(0xFF121315) : const Color(0xFFF7F8FA),
    };
  }

  static final Map<(ThemeAccentPreset, Brightness, bool, bool), ColorScheme>
  _colorSchemeCache =
      <(ThemeAccentPreset, Brightness, bool, bool), ColorScheme>{};

  ColorScheme colorScheme(
    Brightness brightness, {
    bool pureBlack = false,
    bool highContrast = false,
  }) {
    final effectivePureBlack = pureBlack && brightness == Brightness.dark;
    return _colorSchemeCache.putIfAbsent(
      (this, brightness, effectivePureBlack, highContrast),
      () => _computeColorScheme(
        brightness,
        pureBlack: effectivePureBlack,
        highContrast: highContrast,
      ),
    );
  }

  ColorScheme _computeColorScheme(
    Brightness brightness, {
    bool pureBlack = false,
    bool highContrast = false,
  }) {
    if (this == ThemeAccentPreset.gray) {
      return _grayColorScheme(
        brightness,
        pureBlack: pureBlack,
        highContrast: highContrast,
      );
    }
    if (this == ThemeAccentPreset.monochrome) {
      return _monochromeColorScheme(
        brightness,
        pureBlack: pureBlack,
        highContrast: highContrast,
      );
    }
    return buildAppColorScheme(
      seedColor: brightness == Brightness.light ? lightSeedColor : primaryColor,
      brightness: brightness,
      pureBlack: pureBlack,
      highContrast: highContrast,
      darkPrimaryOverride: primaryColor,
      surfaceOverride: bootstrapSurfaceColor(brightness, pureBlack: pureBlack),
    );
  }

  static ColorScheme _monochromeColorScheme(
    Brightness brightness, {
    bool pureBlack = false,
    bool highContrast = false,
  }) {
    if (brightness == Brightness.dark) {
      final primary = highContrast
          ? const Color(0xFFFFFFFF)
          : const Color(0xFFF5F5F7);

      final scheme = ColorScheme(
        brightness: Brightness.dark,
        primary: primary,
        onPrimary: const Color(0xFF111114),
        primaryContainer: highContrast
            ? const Color(0xFF42434A)
            : const Color(0xFF2E3036),
        onPrimaryContainer: const Color(0xFFFFFFFF),
        secondary: highContrast
            ? const Color(0xFFEAECEF)
            : const Color(0xFFD0D2D8),
        onSecondary: const Color(0xFF17181B),
        secondaryContainer: const Color(0xFF292B30),
        onSecondaryContainer: const Color(0xFFE8E9ED),
        tertiary: const Color(0xFFA6A9B0),
        onTertiary: const Color(0xFF17181B),
        tertiaryContainer: const Color(0xFF23252A),
        onTertiaryContainer: const Color(0xFFD8DAE0),
        error: const Color(0xFFFFB4AB),
        onError: const Color(0xFF690005),
        errorContainer: const Color(0xFF93000A),
        onErrorContainer: const Color(0xFFFFDAD6),
        surface: const Color(0xFF121315),
        onSurface: highContrast
            ? const Color(0xFFFFFFFF)
            : const Color(0xFFF0F1F4),
        onSurfaceVariant: highContrast
            ? const Color(0xFFE2E4E9)
            : const Color(0xFFBDC0C7),
        outline: highContrast
            ? const Color(0xFFC2C5CC)
            : const Color(0xFF8A8E96),
        outlineVariant: highContrast
            ? const Color(0xFF72767E)
            : const Color(0xFF3E4148),
        shadow: const Color(0xFF000000),
        scrim: const Color(0xFF000000),
        inverseSurface: const Color(0xFFF0F1F4),
        onInverseSurface: const Color(0xFF121315),
        inversePrimary: const Color(0xFF141417),
        surfaceDim: const Color(0xFF121315),
        surfaceBright: const Color(0xFF27292E),
        surfaceContainerLowest: const Color(0xFF0B0C0E),
        surfaceContainerLow: const Color(0xFF18191D),
        surfaceContainer: const Color(0xFF1F2126),
        surfaceContainerHigh: const Color(0xFF27292E),
        surfaceContainerHighest: const Color(0xFF32343B),
        surfaceTint: primary,
      );
      return pureBlack ? applyPureBlackSurface(scheme) : scheme;
    }

    final primary = highContrast
        ? const Color(0xFF000000)
        : const Color(0xFF141417);

    return ColorScheme(
      brightness: Brightness.light,
      primary: primary,
      onPrimary: const Color(0xFFFFFFFF),
      primaryContainer: const Color(0xFFE4E5E9),
      onPrimaryContainer: const Color(0xFF111215),
      secondary: highContrast
          ? const Color(0xFF1C1D21)
          : const Color(0xFF3A3C42),
      onSecondary: const Color(0xFFFFFFFF),
      secondaryContainer: const Color(0xFFE8E9ED),
      onSecondaryContainer: const Color(0xFF17181B),
      tertiary: const Color(0xFF555860),
      onTertiary: const Color(0xFFFFFFFF),
      tertiaryContainer: const Color(0xFFECEEF2),
      onTertiaryContainer: const Color(0xFF1E2024),
      error: const Color(0xFFBA1A1A),
      onError: const Color(0xFFFFFFFF),
      errorContainer: const Color(0xFFFFDAD6),
      onErrorContainer: const Color(0xFF410002),
      surface: const Color(0xFFF7F8FA),
      onSurface: highContrast
          ? const Color(0xFF000000)
          : const Color(0xFF141518),
      onSurfaceVariant: highContrast
          ? const Color(0xFF202226)
          : const Color(0xFF474A52),
      outline: highContrast ? const Color(0xFF3E4148) : const Color(0xFF72767E),
      outlineVariant: highContrast
          ? const Color(0xFF848890)
          : const Color(0xFFC5C8CE),
      shadow: const Color(0xFF000000),
      scrim: const Color(0xFF000000),
      inverseSurface: const Color(0xFF1D1E22),
      onInverseSurface: const Color(0xFFF4F5F7),
      inversePrimary: const Color(0xFFF5F5F7),
      surfaceDim: const Color(0xFFDCDFE4),
      surfaceBright: const Color(0xFFF7F8FA),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: const Color(0xFFF0F2F5),
      surfaceContainer: const Color(0xFFE9ECF0),
      surfaceContainerHigh: const Color(0xFFE2E5EA),
      surfaceContainerHighest: const Color(0xFFDADEE4),
      surfaceTint: primary,
    );
  }

  static ColorScheme _grayColorScheme(
    Brightness brightness, {
    bool pureBlack = false,
    bool highContrast = false,
  }) {
    if (brightness == Brightness.dark) {
      final primary = highContrast
          ? const Color(0xFFDFE2E6)
          : const Color(0xFFB8BDC4);

      final scheme = ColorScheme(
        brightness: Brightness.dark,
        primary: primary,
        onPrimary: highContrast
            ? const Color(0xFF000000)
            : const Color(0xFF1B1B1F),
        primaryContainer: highContrast
            ? const Color(0xFF5A5E63)
            : const Color(0xFF44474B),
        onPrimaryContainer: highContrast
            ? const Color(0xFFFFFFFF)
            : const Color(0xFFE2E3E6),
        secondary: highContrast
            ? const Color(0xFFE5E6E9)
            : const Color(0xFFC6C7CA),
        onSecondary: const Color(0xFF222426),
        secondaryContainer: const Color(0xFF45484C),
        onSecondaryContainer: const Color(0xFFE2E3E6),
        tertiary: highContrast
            ? const Color(0xFFD5D7DA)
            : const Color(0xFFA8A9AC),
        onTertiary: const Color(0xFF222426),
        tertiaryContainer: const Color(0xFF383A3D),
        onTertiaryContainer: const Color(0xFFD6D7DA),
        error: const Color(0xFFFFB4AB),
        onError: const Color(0xFF690005),
        errorContainer: const Color(0xFF93000A),
        onErrorContainer: const Color(0xFFFFDAD6),
        surface: const Color(0xFF121315),
        onSurface: highContrast
            ? const Color(0xFFFFFFFF)
            : const Color(0xFFE2E3E6),
        onSurfaceVariant: highContrast
            ? const Color(0xFFE0E2E6)
            : const Color(0xFFC4C7CB),
        outline: highContrast
            ? const Color(0xFFB8BBC0)
            : const Color(0xFF8E9195),
        outlineVariant: highContrast
            ? const Color(0xFF6E7278)
            : const Color(0xFF44474B),
        shadow: const Color(0xFF000000),
        scrim: const Color(0xFF000000),
        inverseSurface: const Color(0xFFE2E3E6),
        onInverseSurface: const Color(0xFF121315),
        inversePrimary: const Color(0xFF5C5F62),
        surfaceDim: const Color(0xFF121315),
        surfaceBright: const Color(0xFF27282A),
        surfaceContainerLowest: const Color(0xFF0C0C0E),
        surfaceContainerLow: const Color(0xFF1A1B1D),
        surfaceContainer: const Color(0xFF202123),
        surfaceContainerHigh: const Color(0xFF27282A),
        surfaceContainerHighest: const Color(0xFF313233),
        surfaceTint: primary,
      );
      return pureBlack ? applyPureBlackSurface(scheme) : scheme;
    }

    final primary = highContrast
        ? const Color(0xFF2B2D30)
        : const Color(0xFF5A6068);

    return ColorScheme(
      brightness: Brightness.light,
      primary: primary,
      onPrimary: const Color(0xFFFFFFFF),
      primaryContainer: const Color(0xFFE2E3E5),
      onPrimaryContainer: const Color(0xFF191C1E),
      secondary: highContrast
          ? const Color(0xFF34373A)
          : const Color(0xFF5D6063),
      onSecondary: const Color(0xFFFFFFFF),
      secondaryContainer: const Color(0xFFE2E3E5),
      onSecondaryContainer: const Color(0xFF1A1C1E),
      tertiary: highContrast
          ? const Color(0xFF424549)
          : const Color(0xFF707376),
      onTertiary: const Color(0xFFFFFFFF),
      tertiaryContainer: const Color(0xFFEAEBEE),
      onTertiaryContainer: const Color(0xFF202224),
      error: const Color(0xFFBA1A1A),
      onError: const Color(0xFFFFFFFF),
      errorContainer: const Color(0xFFFFDAD6),
      onErrorContainer: const Color(0xFF410002),
      surface: const Color(0xFFF7F8FA),
      onSurface: highContrast
          ? const Color(0xFF0B0C0D)
          : const Color(0xFF1A1C1E),
      onSurfaceVariant: highContrast
          ? const Color(0xFF26282B)
          : const Color(0xFF44474A),
      outline: highContrast ? const Color(0xFF494C50) : const Color(0xFF74777B),
      outlineVariant: highContrast
          ? const Color(0xFF8C9095)
          : const Color(0xFFC4C7CB),
      shadow: const Color(0xFF000000),
      scrim: const Color(0xFF000000),
      inverseSurface: const Color(0xFF2F3133),
      onInverseSurface: const Color(0xFFF1F0F4),
      inversePrimary: const Color(0xFFC7C6C6),
      surfaceDim: const Color(0xFFDCDFE2),
      surfaceBright: const Color(0xFFF7F8FA),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: const Color(0xFFF1F3F5),
      surfaceContainer: const Color(0xFFEBEDEF),
      surfaceContainerHigh: const Color(0xFFE5E7EA),
      surfaceContainerHighest: const Color(0xFFDFE2E4),
      surfaceTint: primary,
    );
  }
}

typedef ThemePreferenceWriter = Future<bool> Function(String key, Object value);

final class _PersistedField<T> {
  _PersistedField(this.value) : persisted = value;
  T value;
  T persisted;
  int mutation = 0;
  void syncPersisted() => persisted = value;
}

class ThemeProvider with ChangeNotifier implements PersistedStateReloader {
  static const _themeModeKey = 'themeMode';
  static const _pureBlackThemeKey = 'pureBlackTheme';
  static const _barGlassEnabledKey = 'barGlassEnabled';
  static const _appThemeColorKey = 'appThemeColor';
  static const _customThemeColorKey = 'customThemeColor';
  static const _useSystemAccentColorKey = 'useSystemAccentColor';

  final _themeModeField = _PersistedField<ThemeMode>(ThemeMode.system);
  final _pureBlackThemeField = _PersistedField<bool>(false);
  final _barGlassEnabledField = _PersistedField<bool>(false);
  final _appThemeColorField = _PersistedField<ThemeAccentPreset>(
    ThemeAccentPreset.rose,
  );
  final _customThemeColorField = _PersistedField<int?>(null);
  final _useSystemAccentColorField = _PersistedField<bool>(false);
  List<_PersistedField<Object?>> get _allPersistedFields => [
    _themeModeField,
    _pureBlackThemeField,
    _barGlassEnabledField,
    _appThemeColorField,
    _customThemeColorField,
    _useSystemAccentColorField,
  ];
  ThemeMode get _themeMode => _themeModeField.value;
  set _themeMode(ThemeMode v) => _themeModeField.value = v;
  bool get _pureBlackTheme => _pureBlackThemeField.value;
  set _pureBlackTheme(bool v) => _pureBlackThemeField.value = v;
  bool get _barGlassEnabled => _barGlassEnabledField.value;
  set _barGlassEnabled(bool v) => _barGlassEnabledField.value = v;
  ThemeAccentPreset get _appThemeColor => _appThemeColorField.value;
  set _appThemeColor(ThemeAccentPreset v) => _appThemeColorField.value = v;
  int? get _customThemeColorValue => _customThemeColorField.value;
  set _customThemeColorValue(int? v) => _customThemeColorField.value = v;
  bool get _useSystemAccentColor => _useSystemAccentColorField.value;
  set _useSystemAccentColor(bool v) => _useSystemAccentColorField.value = v;
  Color? _systemAccentColor;
  final ValueNotifier<Color?> _systemAccentColorNotifier =
      ValueNotifier<Color?>(null);
  int _reloadGeneration = 0;
  bool _disposed = false;
  final Map<(TargetPlatform, Brightness, bool, bool), ThemeData> _themeCache =
      <(TargetPlatform, Brightness, bool, bool), ThemeData>{};
  int? _lightWindowBorderColor;
  int? _darkWindowBorderColor;

  ThemeMode get themeMode => _themeMode;
  bool get pureBlackTheme => _pureBlackTheme;
  bool get barGlassEnabled => _barGlassEnabled;
  ThemeAccentPreset get appThemeColor => _appThemeColor;
  int? get customThemeColorValue => _customThemeColorValue;
  Color? get customThemeColor => _customThemeColorValue == null
      ? null
      : Color(_customThemeColorValue!);
  bool get useSystemAccentColor => _useSystemAccentColor;
  Color? get systemAccentColor => _systemAccentColor;
  ValueListenable<Color?> get systemAccentColorListenable =>
      _systemAccentColorNotifier;

  /// Active non-preset seed color when following system accent or custom color.
  Color? get activeCustomSeedColor {
    if (_useSystemAccentColor && _systemAccentColor != null) {
      return _systemAccentColor;
    }
    final custom = _customThemeColorValue;
    return custom == null ? null : Color(custom);
  }

  /// Closest preset family used by native cold-start splash / window surfaces.
  ThemeAccentPreset get effectiveStartupPreset {
    final seed = activeCustomSeedColor;
    return seed == null ? _appThemeColor : nearestStartupPresetForColor(seed);
  }

  ThemeData get lightTheme =>
      _themeForKey(Brightness.light, highContrast: false);
  ThemeData get darkTheme =>
      _themeForKey(Brightness.dark, highContrast: false);
  ThemeData get highContrastLightTheme =>
      _themeForKey(Brightness.light, highContrast: true);
  ThemeData get highContrastDarkTheme =>
      _themeForKey(Brightness.dark, highContrast: true);

  ThemeData darkThemeFor({bool highContrast = false, Locale? locale}) =>
      _themeForKey(Brightness.dark, highContrast: highContrast, locale: locale);

  ThemeData themeFor(
    Brightness platformBrightness, {
    required bool highContrast,
    Locale? locale,
  }) {
    final brightness = switch (_themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => platformBrightness,
    };
    return _themeForKey(
      brightness,
      highContrast: highContrast,
      locale: locale,
    );
  }

  ThemeData _themeForKey(
    Brightness brightness, {
    required bool highContrast,
    Locale? locale,
  }) {
    final platform = defaultTargetPlatform;
    final preferJapaneseFallback =
        platform == TargetPlatform.windows &&
        locale?.languageCode == 'ja';
    final key = (platform, brightness, highContrast, preferJapaneseFallback);
    return _themeCache.putIfAbsent(
      key,
      () => _buildTheme(
        _colorSchemeFor(brightness, highContrast: highContrast),
        highContrast: highContrast,
        locale: locale,
      ),
    );
  }

  Map<String, int> playbackWidgetColors({
    required bool highContrast,
    ColorScheme? lightCover,
    ColorScheme? darkCover,
  }) {
    final colors = <String, int>{};
    void addPalette(String prefix, Brightness brightness) {
      final cover = brightness == Brightness.light ? lightCover : darkCover;
      final scheme =
          cover ?? _colorSchemeFor(brightness, highContrast: highContrast);
      final black = _pureBlackTheme && brightness == Brightness.dark;
      final baseTokens = brightness == Brightness.dark
          ? (highContrast
                ? AppDesignTokens.highContrastDark
                : AppDesignTokens.dark)
          : (highContrast
                ? AppDesignTokens.highContrastLight
                : AppDesignTokens.light);
      final tokens = baseTokens.copyWith(pureBlack: black);
      final surface = black || cover != null
          ? scheme.surface
          : appFloatingSurfaceColor(scheme);
      colors['${prefix}Surface'] = surface.toARGB32().toSigned(32);
      colors['${prefix}Border'] = appOverlayBorderColor(
        scheme,
        tokens,
        elevated: true,
      ).toARGB32().toSigned(32);
      final soft = Color.alphaBlend(
        scheme.primary.withValues(
          alpha: brightness == Brightness.dark ? 0.14 : 0.10,
        ),
        scheme.surfaceContainerHigh,
      );
      colors['${prefix}Soft'] = soft.toARGB32().toSigned(32);
      colors['${prefix}Title'] = scheme.onSurface.toARGB32().toSigned(32);
      colors['${prefix}Subtitle'] = scheme.onSurfaceVariant
          .toARGB32()
          .toSigned(32);
      colors['${prefix}Primary'] = scheme.primary.toARGB32().toSigned(32);
      colors['${prefix}OnPrimary'] = scheme.onPrimary.toARGB32().toSigned(32);
    }

    addPalette('light', Brightness.light);
    addPalette('dark', Brightness.dark);
    return colors;
  }

  /// Computes the Windows window border RGB value for [brightness] without
  /// building the full [ThemeData] for an inactive brightness.
  int windowBorderColorFor(Brightness brightness) {
    final cached = brightness == Brightness.dark
        ? _darkWindowBorderColor
        : _lightWindowBorderColor;
    if (cached != null) return cached;
    final platform = defaultTargetPlatform;
    final cachedTheme =
        _themeCache[(platform, brightness, false, false)] ??
        _themeCache[(platform, brightness, false, true)];
    final colors =
        cachedTheme?.colorScheme ?? _colorSchemeFor(brightness);
    final border = Color.alphaBlend(
      colors.outlineVariant.withValues(
        alpha: colors.brightness == Brightness.dark ? 0.45 : 0.65,
      ),
      colors.surface,
    );
    final value = border.toARGB32() & 0xffffff;
    if (brightness == Brightness.dark) {
      _darkWindowBorderColor = value;
    } else {
      _lightWindowBorderColor = value;
    }
    return value;
  }

  ThemeProvider({
    ThemePreferenceWriter? preferenceWriter,
    bool loadPersistedState = true,
  }) : _preferenceWriter = preferenceWriter ?? _writePreference {
    _loadThemeSync(readPreferences: loadPersistedState);
  }

  final ThemePreferenceWriter _preferenceWriter;
  Future<void> _preferenceWriteTail = Future<void>.value();
  final _pendingPreferenceWrites = <Future<bool>>{};

  /// Captures current writes so later changes cannot extend a backup barrier.
  Future<void> flushPendingWrites() async {
    final results = await Future.wait(_pendingPreferenceWrites.toList());
    if (results.contains(false)) {
      throw StateError('theme_preferences_write_failed');
    }
  }

  static Future<bool> _writePreference(String key, Object value) {
    return switch (value) {
      String stringValue => AppPreferences.setString(key, stringValue),
      bool boolValue => AppPreferences.setBool(key, boolValue),
      int intValue => AppPreferences.setInt(key, intValue),
      _ => Future<bool>.value(false),
    };
  }

  Future<bool> _writeInOrder(Future<bool> Function() operation) {
    final write = _preferenceWriteTail.then((_) => operation());
    _pendingPreferenceWrites.add(write);
    _preferenceWriteTail = write.then<void>(
      (_) => _pendingPreferenceWrites.remove(write),
      onError: (Object _, StackTrace _) =>
          _pendingPreferenceWrites.remove(write),
    );
    return write;
  }

  static ThemeMode readThemeModeSync() {
    final storedMode = AppPreferences.getStringSync(_themeModeKey);
    return ThemeMode.values.firstWhere(
      (mode) => mode.name == storedMode,
      orElse: () => ThemeMode.system,
    );
  }

  static ThemeAccentPreset readAppThemeColorSync() {
    final storedColor = AppPreferences.getStringSync(_appThemeColorKey);
    final migrated = switch (storedColor) {
      'coral' => 'red',
      'lavender' => 'purple',
      'periwinkle' => 'indigo',
      'mint' => 'teal',
      'lightGreen' => 'green',
      'lime' => 'olive',
      'amber' => 'yellow',
      'peach' => 'brown',
      _ => storedColor,
    };
    return ThemeAccentPreset.values.firstWhere(
      (preset) => preset.name == migrated,
      orElse: () => ThemeAccentPreset.rose,
    );
  }

  static int? readCustomThemeColorSync() {
    final stored = AppPreferences.getIntSync(_customThemeColorKey);
    if (stored == null || stored == 0) return null;
    return stored | 0xFF000000;
  }

  void _loadThemeSync({bool readPreferences = true}) {
    if (readPreferences) {
      _themeMode = readThemeModeSync();
      _pureBlackTheme = AppPreferences.getBoolSync(_pureBlackThemeKey) ?? false;
      _barGlassEnabled =
          AppPreferences.getBoolSync(_barGlassEnabledKey) ?? false;
      _appThemeColor = readAppThemeColorSync();
      _customThemeColorValue = readCustomThemeColorSync();
      _useSystemAccentColor =
          AppPreferences.getBoolSync(_useSystemAccentColorKey) ?? false;
    }
    for (final field in _allPersistedFields) {
      field.syncPersisted();
    }
  }

  void _notifyIfActive() {
    if (!_disposed) notifyListeners();
  }

  void _bumpAllMutations() {
    for (final field in _allPersistedFields) {
      field.mutation++;
    }
  }

  void setSystemAccentColor(Color? color) {
    if (_disposed) return;
    final normalized = color == null
        ? null
        : Color(color.toARGB32() | 0xFF000000);
    if (_systemAccentColor == normalized) return;
    _systemAccentColor = normalized;
    _systemAccentColorNotifier.value = normalized;
    if (!_useSystemAccentColor) return;
    _rebuildThemes();
    _notifyIfActive();
  }

  @override
  void dispose() {
    _disposed = true;
    _systemAccentColorNotifier.dispose();
    super.dispose();
  }

  Future<bool> _commitFields(
    List<({_PersistedField<Object?> field, String key, Object pref, Object? next})>
    changes, {
    VoidCallback? onVisualChange,
  }) async {
    if (_disposed) return false;
    if (changes.isEmpty) return true;
    final reloadGeneration = _reloadGeneration;
    final mutations = [
      for (final c in changes) ++c.field.mutation,
    ];
    for (final c in changes) {
      c.field.value = c.next;
    }
    // Queue the entire operation, including compensation, before notifying
    // listeners that may synchronously enqueue another theme change.
    final write = _writeInOrder(() async {
      final platformWriter = _preferenceWriter == _writePreference;
      final previous = <Object?>[];
      var written = 0;
      for (final c in changes) {
        // Capture raw values so absent keys and legacy preset names survive.
        previous.add(
          platformWriter
              ? switch (c.pref) {
                  String() => AppPreferences.getStringSync(c.key),
                  bool() => AppPreferences.getBoolSync(c.key),
                  int() => AppPreferences.getIntSync(c.key),
                  _ => throw StateError('Unsupported theme preference'),
                }
              : switch (c.field.persisted) {
                  Enum value => value.name,
                  null => 0,
                  Object value => value,
                },
        );
        if (!await _preferenceWriter(c.key, c.pref)) break;
        written++;
      }
      final saved = written == changes.length;
      if (reloadGeneration != _reloadGeneration) return saved;
      if (saved) {
        for (final c in changes) {
          c.field.persisted = c.next;
        }
        return true;
      }

      // SharedPreferences updates its memory cache even on a rejected write.
      // Restore that key too when using the platform writer.
      final last = platformWriter ? written : written - 1;
      for (var i = last; i >= 0; i--) {
        if (reloadGeneration != _reloadGeneration) return false;
        final c = changes[i];
        if (mutations[i] != c.field.mutation) {
          if (i < written) c.field.persisted = c.next;
          continue;
        }
        final value = previous[i];
        final restored = value == null
            ? await AppPreferences.remove(c.key)
            : await _preferenceWriter(c.key, value);
        if (!restored && i < written) c.field.persisted = c.next;
      }
      var rolledBack = false;
      for (var i = 0; i < changes.length; i++) {
        final field = changes[i].field;
        if (mutations[i] == field.mutation && field.value != field.persisted) {
          field.value = field.persisted;
          rolledBack = true;
        }
      }
      if (rolledBack) {
        onVisualChange?.call();
        _notifyIfActive();
      }
      return false;
    });
    onVisualChange?.call();
    _notifyIfActive();
    return write;
  }

  Future<bool> setThemeMode(ThemeMode value) => _commitFields(
    _themeMode == value
        ? const []
        : [(field: _themeModeField, key: _themeModeKey, pref: value.name, next: value)],
  );

  Future<bool> setPureBlackTheme(bool value) => _commitFields(
    _pureBlackTheme == value
        ? const []
        : [(field: _pureBlackThemeField, key: _pureBlackThemeKey, pref: value, next: value)],
    onVisualChange: () {
      _themeCache.removeWhere((key, _) => key.$2 == Brightness.dark);
      _darkWindowBorderColor = null;
    },
  );

  Future<bool> setBarGlassEnabled(bool value) => _commitFields(
    _barGlassEnabled == value
        ? const []
        : [(field: _barGlassEnabledField, key: _barGlassEnabledKey, pref: value, next: value)],
    onVisualChange: _rebuildThemes,
  );

  Future<bool> setAppThemeColor(ThemeAccentPreset value) {
    final clearingCustom = _customThemeColorValue != null;
    final clearingSystem = _useSystemAccentColor;
    if (_appThemeColor == value && !clearingCustom && !clearingSystem) {
      return Future<bool>.value(!_disposed);
    }
    return _commitFields([
      (field: _appThemeColorField, key: _appThemeColorKey, pref: value.name, next: value),
      if (clearingCustom)
        (field: _customThemeColorField, key: _customThemeColorKey, pref: 0, next: null),
      if (clearingSystem)
        (field: _useSystemAccentColorField, key: _useSystemAccentColorKey, pref: false, next: false),
    ], onVisualChange: _rebuildThemes);
  }

  Future<bool> setCustomThemeColor(Color? value) {
    final normalized = value == null ? null : (value.toARGB32() | 0xFF000000);
    final clearingSystem = normalized != null && _useSystemAccentColor;
    if (_customThemeColorValue == normalized && !clearingSystem) {
      return Future<bool>.value(!_disposed);
    }
    return _commitFields([
      (field: _customThemeColorField, key: _customThemeColorKey, pref: normalized ?? 0, next: normalized),
      if (clearingSystem)
        (field: _useSystemAccentColorField, key: _useSystemAccentColorKey, pref: false, next: false),
    ], onVisualChange: _rebuildThemes);
  }

  Future<bool> setUseSystemAccentColor(bool value) => _commitFields(
    _useSystemAccentColor == value
        ? const []
        : [(field: _useSystemAccentColorField, key: _useSystemAccentColorKey, pref: value, next: value)],
    onVisualChange: _rebuildThemes,
  );

  @override
  Future<void> reloadPersistedState() async {
    if (_disposed) return;
    final generation = ++_reloadGeneration;
    _bumpAllMutations();
    if (_pendingPreferenceWrites.isNotEmpty) {
      await _preferenceWriteTail;
      if (_disposed || generation != _reloadGeneration) return;
    }
    final previousMode = _themeMode;
    final previousPureBlack = _pureBlackTheme;
    final previousBarGlass = _barGlassEnabled;
    final previousColor = _appThemeColor;
    final previousCustom = _customThemeColorValue;
    final previousSystem = _useSystemAccentColor;
    _loadThemeSync();
    if (_themeMode == previousMode &&
        _pureBlackTheme == previousPureBlack &&
        _barGlassEnabled == previousBarGlass &&
        _appThemeColor == previousColor &&
        _customThemeColorValue == previousCustom &&
        _useSystemAccentColor == previousSystem) {
      return;
    }
    _rebuildThemes();
    _notifyIfActive();
  }

  void _rebuildThemes() {
    _themeCache.clear();
    _lightWindowBorderColor = null;
    _darkWindowBorderColor = null;
  }

  ColorScheme _colorSchemeFor(
    Brightness brightness, {
    bool highContrast = false,
  }) {
    final pureBlack = _pureBlackTheme && brightness == Brightness.dark;
    final customSeed = activeCustomSeedColor;
    if (customSeed != null) {
      return buildAppColorScheme(
        seedColor: customSeed,
        brightness: brightness,
        pureBlack: pureBlack,
        highContrast: highContrast,
      );
    }
    return _appThemeColor.colorScheme(
      brightness,
      pureBlack: pureBlack,
      highContrast: highContrast,
    );
  }

  ThemeData _buildTheme(
    ColorScheme scheme, {
    bool highContrast = false,
    Locale? locale,
  }) {
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final fontFamilyFallback = appFontFamilyFallbackFor(
      platform: defaultTargetPlatform,
      locale: locale,
    );
    final tabularDigits = fontFamilyFallback == null
        ? _tabularDigits
        : _tabularDigits.copyWith(fontFamilyFallback: fontFamilyFallback);
    final tabularTextTheme = fontFamilyFallback == null
        ? _tabularTextTheme
        : _buildTabularTextTheme(tabularDigits);
    const mobileText = TextTheme(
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
      bodyMedium: TextStyle(fontSize: 14, height: 1.5),
      bodyLarge: TextStyle(fontSize: 15, height: 1.5),
      labelLarge: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.1,
        height: 1.35,
      ),
      labelMedium: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        height: 1.35,
      ),
      labelSmall: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        height: 1.35,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        height: 1.4,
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
      titleLarge: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 18,
        height: 1.3,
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
    );
    final bodyText = isWindows ? _windowsTextTheme : mobileText;

    final effectivePureBlack =
        _pureBlackTheme && scheme.brightness == Brightness.dark;
    final baseTokens = switch ((scheme.brightness, highContrast)) {
      (Brightness.dark, true) => AppDesignTokens.highContrastDark,
      (Brightness.dark, false) => AppDesignTokens.dark,
      (Brightness.light, true) => AppDesignTokens.highContrastLight,
      (Brightness.light, false) => AppDesignTokens.light,
    };
    final tokens = baseTokens.copyWith(
      barGlassEnabled: _barGlassEnabled,
      pureBlack: effectivePureBlack,
    );
    final floatingSurface = appFloatingSurfaceColor(scheme);

    const buttonShape = StadiumBorder();
    final textTheme = applyAppTextThemeColors(
      bodyText,
      scheme,
      highContrast: highContrast,
    ).merge(tabularTextTheme);
    final primaryTextTheme = bodyText
        .merge(tabularTextTheme)
        .apply(bodyColor: scheme.onPrimary, displayColor: scheme.onPrimary);
    final inputBorderColor = effectivePureBlack || highContrast
        ? scheme.outline
        : scheme.outlineVariant;
    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(tokens.radiusControl),
      borderSide: BorderSide(color: inputBorderColor),
    );
    final focusedInputBorder = inputBorder.copyWith(
      borderSide: BorderSide(
        color: scheme.primary,
        width: isWindows ? 2.0 : 1.5,
      ),
    );
    final overlayBorder = BorderSide(
      color: appOverlayBorderColor(scheme, tokens, elevated: true),
    );
    final pickerShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tokens.radiusOverlay),
      side: overlayBorder,
    );
    final pickerActionStyle = appEditPanelActionStyle(
      platform: isWindows ? TargetPlatform.windows : defaultTargetPlatform,
    );
    final pickerTitleStyle = textTheme.titleMedium?.copyWith(
      fontWeight: isWindows ? FontWeight.w600 : FontWeight.w800,
    );

    final effects = AppInteractionEffects.forPlatform(
      isWindows ? TargetPlatform.windows : defaultTargetPlatform,
    );
    final buttonAnimationDuration = isWindows
        ? effects.buttonDuration(AppButtonFeedbackKind.surface, pressed: false)
        : Duration.zero;
    ButtonStyle buttonInk(ButtonStyle style) => appButtonPressInk(
      style.copyWith(
        animationDuration: style.animationDuration ?? buttonAnimationDuration,
      ),
      appPressedTint(scheme),
    );

    return ThemeData(
      useMaterial3: true,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      extensions: <ThemeExtension<dynamic>>[tokens],
      visualDensity: VisualDensity.standard,
      colorScheme: scheme,
      fontFamilyFallback: fontFamilyFallback,
      textTheme: textTheme,
      primaryTextTheme: primaryTextTheme,
      tooltipTheme: appTooltipTheme(
        base: TooltipThemeData(
          triggerMode: TooltipTriggerMode.manual,
          waitDuration: isWindows ? const Duration(milliseconds: 600) : null,
        ),
        colorScheme: scheme,
        textTheme: textTheme,
        tokens: tokens,
        platform: defaultTargetPlatform,
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: AppPageTransitionsBuilder(),
          TargetPlatform.fuchsia: AppPageTransitionsBuilder(),
          TargetPlatform.iOS: AppPageTransitionsBuilder(),
          TargetPlatform.linux: AppPageTransitionsBuilder(),
          TargetPlatform.macOS: AppPageTransitionsBuilder(),
          TargetPlatform.windows: AppPageTransitionsBuilder(
            platform: TargetPlatform.windows,
          ),
        },
      ),
      hoverColor: appHoverTint(scheme),
      checkboxTheme: const CheckboxThemeData(
        mouseCursor: WidgetStateMouseCursor.clickable,
      ),
      radioTheme: const RadioThemeData(
        mouseCursor: WidgetStateMouseCursor.clickable,
      ),
      switchTheme: appSwitchTheme(scheme),
      focusColor: scheme.primary.withValues(alpha: 0.12),
      highlightColor: Colors.transparent,
      splashColor: appPressedTint(scheme),
      scaffoldBackgroundColor: scheme.surface,
      canvasColor: scheme.surface,
      dividerColor: appOverlayBorderColor(scheme, tokens),
      dividerTheme: DividerThemeData(
        color: appOverlayBorderColor(scheme, tokens),
      ),
      splashFactory: AppTapHighlightFactory.forPlatform(defaultTargetPlatform),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        elevation: 0,
        margin: EdgeInsets.zero,
        shadowColor: scheme.shadow.withValues(alpha: 0.08),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusCard),
          side: effectivePureBlack || highContrast
              ? BorderSide(color: appOverlayBorderColor(scheme, tokens))
              : BorderSide.none,
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        useIndicator: true,
        indicatorShape: const CircleBorder(),
        minWidth: 88,
        minExtendedWidth: isWindows ? 208 : 250,
        selectedIconTheme: IconThemeData(color: scheme.primary, size: 22),
        unselectedIconTheme: IconThemeData(
          color: scheme.onSurfaceVariant,
          size: 21,
        ),
        selectedLabelTextStyle: tabularDigits.copyWith(
          fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
          color: scheme.primary,
        ),
        unselectedLabelTextStyle: tabularDigits.copyWith(
          fontWeight: isWindows ? FontWeight.w400 : FontWeight.w600,
          color: scheme.onSurfaceVariant,
        ),
        indicatorColor: scheme.primaryContainer,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: buttonInk(
          appButtonStyle(
            ButtonStyle(
              minimumSize: const WidgetStatePropertyAll(
                Size(
                  AppControlMetrics.buttonMinWidth,
                  AppControlMetrics.buttonHeight,
                ),
              ),
              padding: const WidgetStatePropertyAll(AppControlMetrics.pillPadding),
              side: isWindows
                  ? WidgetStateProperty.resolveWith(
                      (states) =>
                          states.contains(WidgetState.focused) &&
                              !states.contains(WidgetState.disabled)
                          ? BorderSide(color: scheme.primary, width: 2)
                          : null,
                    )
                  : null,
            ),
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: appSurfaceButtonStyle(
          style: FilledButton.styleFrom(
            minimumSize: const Size(
              AppControlMetrics.buttonMinWidth,
              AppControlMetrics.buttonHeight,
            ),
            padding: AppControlMetrics.pillPadding,
            shape: buttonShape,
            textStyle: tabularDigits.copyWith(
              fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
            ),
          ),
          colorScheme: scheme,
          platform: isWindows ? TargetPlatform.windows : defaultTargetPlatform,
          defaultBackgroundColor: scheme.primary,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: appSurfaceButtonStyle(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(
              AppControlMetrics.buttonMinWidth,
              AppControlMetrics.buttonHeight,
            ),
            padding: AppControlMetrics.pillPadding,
            shape: buttonShape,
            side: BorderSide(color: inputBorderColor),
            textStyle: tabularDigits.copyWith(
              fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
            ),
          ),
          colorScheme: scheme,
          platform: isWindows ? TargetPlatform.windows : defaultTargetPlatform,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: buttonInk(
          appTextButtonStyle(
            style:
                TextButton.styleFrom(
                  minimumSize: const Size(
                    48,
                    AppControlMetrics.compactButtonHeight,
                  ),
                  padding: AppControlMetrics.textButtonPadding,
                  shape: buttonShape,
                ).copyWith(
                  side: isWindows
                      ? WidgetStateProperty.resolveWith(
                          (states) =>
                              states.contains(WidgetState.focused) &&
                                  !states.contains(WidgetState.disabled)
                              ? BorderSide(color: scheme.primary, width: 2)
                              : null,
                        )
                      : null,
                ),
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: buttonInk(
          appIconButtonStyle(
            IconButton.styleFrom(
              minimumSize: Size(
                tokens.minimumTapTarget,
                tokens.minimumTapTarget,
              ),
              visualDensity: VisualDensity.standard,
              shape: const CircleBorder(),
            ).copyWith(
              side: isWindows
                  ? WidgetStateProperty.resolveWith(
                      (states) =>
                          states.contains(WidgetState.focused) &&
                              !states.contains(WidgetState.disabled)
                          ? BorderSide(color: scheme.primary, width: 2)
                          : null,
                    )
                  : null,
            ),
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: appSegmentedButtonStyle(
          colorScheme: scheme,
          platform: isWindows ? TargetPlatform.windows : defaultTargetPlatform,
        ),
      ),
      chipTheme: appChipTheme(
        colorScheme: scheme,
        platform: isWindows ? TargetPlatform.windows : defaultTargetPlatform,
        tokens: tokens,
        baseLabelStyle: textTheme.labelLarge,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        thumbShape: RoundSliderThumbShape(
          enabledThumbRadius: isWindows ? 7 : 9,
        ),
        overlayShape: RoundSliderOverlayShape(
          overlayRadius: isWindows ? 12 : 18,
        ),
        activeTrackColor: scheme.primary,
        inactiveTrackColor: scheme.outlineVariant.withValues(alpha: 0.55),
        thumbColor: scheme.primary,
        overlayColor: scheme.primary.withValues(alpha: 0.12),
      ),
      listTileTheme: ListTileThemeData(
        // A passive ListTile can be the visual child of a clickable entry.
        mouseCursor: const WidgetStateProperty.fromMap({
          WidgetState.disabled: MouseCursor.defer,
          WidgetState.any: SystemMouseCursors.click,
        }),
        dense: false,
        minLeadingWidth: 24,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        minVerticalPadding: 8,
        titleAlignment: ListTileTitleAlignment.center,
        textColor: scheme.onSurface,
        titleTextStyle: textTheme.titleMedium,
        subtitleTextStyle: textTheme.bodySmall,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusCard),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        mouseCursor: WidgetStateMouseCursor.clickable,
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        hoverColor: appHoverTint(scheme),
        splashColor: appPressedTint(scheme),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusCard),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return tabularDigits.copyWith(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          );
        }),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        labelStyle: textTheme.bodyMedium,
        hintStyle: textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
        helperStyle: textTheme.bodySmall,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        constraints: BoxConstraints(minHeight: tokens.minimumTapTarget - 4),
        fillColor: scheme.surfaceContainer,
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: focusedInputBorder,
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: floatingSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 12,
        shadowColor: scheme.shadow.withValues(alpha: 0.28),
        shape: pickerShape,
        headerHelpStyle: pickerTitleStyle,
        cancelButtonStyle: pickerActionStyle,
        confirmButtonStyle: pickerActionStyle,
        rangePickerBackgroundColor: floatingSurface,
        rangePickerSurfaceTintColor: Colors.transparent,
        rangePickerElevation: 12,
        rangePickerShadowColor: scheme.shadow.withValues(alpha: 0.28),
        rangePickerShape: pickerShape,
        rangePickerHeaderBackgroundColor: floatingSurface,
        rangePickerHeaderForegroundColor: scheme.onSurface,
        rangePickerHeaderHelpStyle: pickerTitleStyle,
      ),
      timePickerTheme: TimePickerThemeData(
        backgroundColor: floatingSurface,
        elevation: 12,
        shape: pickerShape,
        helpTextStyle: pickerTitleStyle,
        cancelButtonStyle: pickerActionStyle,
        confirmButtonStyle: pickerActionStyle,
        inputDecorationTheme: InputDecorationThemeData(
          contentPadding: EdgeInsets.zero,
          filled: true,
          fillColor: scheme.surfaceContainer,
          border: inputBorder,
          enabledBorder: inputBorder,
          focusedBorder: focusedInputBorder,
          hintStyle: tabularDigits.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        toolbarHeight: AppPageHeaderMetrics.toolbarHeight,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: floatingSurface,
        contentTextStyle: tabularDigits.copyWith(
          color: scheme.onSurface,
          fontWeight: FontWeight.w500,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: floatingSurface,
        elevation: 0,
        shadowColor: scheme.shadow.withValues(alpha: 0.14),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusOverlay),
          side: overlayBorder,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: floatingSurface,
        modalBackgroundColor: floatingSurface,
        modalBarrierColor: scheme.scrim.withValues(
          alpha: kSecondaryOverlayConfig.backgroundOpacity,
        ),
        surfaceTintColor: Colors.transparent,
        shadowColor: scheme.shadow.withValues(alpha: 0.24),
        elevation: 0,
        modalElevation: 8,
        dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.42),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(tokens.radiusOverlay),
          ),
          side: overlayBorder,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        mouseCursor: WidgetStateMouseCursor.clickable,
        color: floatingSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusSection),
          side: overlayBorder,
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.dragged) ||
              states.contains(WidgetState.hovered)) {
            return 8;
          }
          return highContrast ? 5 : 4;
        }),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.dragged)) {
            return scheme.primary;
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.primary.withValues(alpha: 0.7);
          }
          return scheme.onSurfaceVariant.withValues(
            alpha: highContrast
                ? 0.85
                : scheme.brightness == Brightness.dark
                ? 0.58
                : 0.45,
          );
        }),
        trackColor: WidgetStateProperty.all(Colors.transparent),
        crossAxisMargin: 4,
        mainAxisMargin: 4,
        radius: const Radius.circular(AppRadius.small),
      ),
    );
  }
}
