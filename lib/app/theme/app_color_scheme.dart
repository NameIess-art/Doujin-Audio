import 'package:flutter/material.dart';

import '../../core/ui/color_contrast.dart';

export '../../core/ui/color_contrast.dart';

Color _tintDarkSurface(Color base, Color accent, double amount) =>
    Color.alphaBlend(accent.withValues(alpha: amount), base);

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
