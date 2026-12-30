import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../app/theme/theme_provider.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/cache/app_cache_service.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';

double sessionDetailVeilBaseAlpha({
  required bool isDark,
  required bool pureBlack,
  required bool highContrast,
}) {
  if (pureBlack && highContrast) return 0.94;
  if (pureBlack) return 0.90;
  if (highContrast) return 0.88;
  return isDark ? 0.80 : 0.82;
}

typedef SessionDetailCoverRevision = ({String scope, int epoch, int revision});

typedef _CoverSeedKey = ({String path, SessionDetailCoverRevision revision});

typedef _CoverSchemeKey = ({
  String path,
  SessionDetailCoverRevision revision,
  Brightness brightness,
  double contrast,
});

const int _kCoverExtractMaxDimension = 48;
const int _kFallbackSeedArgb = 0xFF4285F4;

final _coverSeedColors = <_CoverSeedKey, Color>{};
final _pendingSeedColors = <_CoverSeedKey, Future<Color>>{};
final _coverSchemes = <_CoverSchemeKey, ColorScheme>{};
final _pendingCoverSchemes = <_CoverSchemeKey, Future<ColorScheme>>{};

Color? _cachedCoverSeedColor(_CoverSeedKey key) {
  final seed = _coverSeedColors.remove(key);
  if (seed != null) _coverSeedColors[key] = seed;
  return seed;
}

ColorScheme? _cachedCoverScheme(_CoverSchemeKey key) {
  final scheme = _coverSchemes.remove(key);
  if (scheme != null) _coverSchemes[key] = scheme;
  return scheme;
}

ColorScheme _schemeFromSeedColor(
  Color seedColor, {
  required Brightness brightness,
  required double contrast,
}) => ColorScheme.fromSeed(
  seedColor: seedColor,
  brightness: brightness,
  dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
  contrastLevel: contrast,
);

/// Extracts a dominant seed color from RGBA8888 bytes in a background isolate.
int _selectSeedColorFromRgba(Uint8List rgba) {
  final pixelCount = rgba.length >> 2;
  if (pixelCount == 0) return _kFallbackSeedArgb;

  final buckets = <int, List<int>>{};
  var opaquePixels = 0;

  for (var offset = 0; offset < rgba.length; offset += 4) {
    final a = rgba[offset + 3];
    if (a < 128) continue;
    final r = rgba[offset];
    final g = rgba[offset + 1];
    final b = rgba[offset + 2];
    opaquePixels++;
    final key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
    final acc = buckets[key];
    if (acc == null) {
      buckets[key] = <int>[1, r, g, b];
    } else {
      acc[0] += 1;
      acc[1] += r;
      acc[2] += g;
      acc[3] += b;
    }
  }

  if (opaquePixels == 0 || buckets.isEmpty) {
    return _kFallbackSeedArgb;
  }

  final huePopulation = List<int>.filled(360, 0);
  final candidates =
      <({int argb, int count, int hue, double sat, double val})>[];
  var dominantCount = -1;
  var dominantArgb = _kFallbackSeedArgb;

  for (final acc in buckets.values) {
    final count = acc[0];
    final r = (acc[1] + (count >> 1)) ~/ count;
    final g = (acc[2] + (count >> 1)) ~/ count;
    final b = (acc[3] + (count >> 1)) ~/ count;
    final argb = 0xFF000000 | (r << 16) | (g << 8) | b;
    if (count > dominantCount) {
      dominantCount = count;
      dominantArgb = argb;
    }

    final maxC = math.max(r, math.max(g, b));
    final minC = math.min(r, math.min(g, b));
    final delta = maxC - minC;
    final val = maxC / 255.0;
    final sat = maxC == 0 ? 0.0 : delta / maxC;
    if (delta == 0) continue;

    double hueDeg;
    if (maxC == r) {
      hueDeg = 60.0 * (((g - b) / delta) % 6.0);
    } else if (maxC == g) {
      hueDeg = 60.0 * (((b - r) / delta) + 2.0);
    } else {
      hueDeg = 60.0 * (((r - g) / delta) + 4.0);
    }
    if (hueDeg < 0) hueDeg += 360.0;
    final hue = hueDeg.round() % 360;
    if (sat >= 0.12 && val >= 0.12 && val <= 0.96) {
      huePopulation[hue] += count;
      candidates.add((argb: argb, count: count, hue: hue, sat: sat, val: val));
    }
  }

  if (candidates.isEmpty) {
    return dominantArgb;
  }

  var bestScore = -1.0;
  var bestArgb = dominantArgb;
  final invOpaque = 1.0 / opaquePixels;

  for (final candidate in candidates) {
    var excited = 0;
    for (var offset = -14; offset <= 14; offset++) {
      final h = (candidate.hue + offset + 360) % 360;
      excited += huePopulation[h];
    }
    final hueShare = excited * invOpaque;
    final bucketShare = candidate.count * invOpaque;
    // Favor vibrant, readable mid-tone accents while respecting coverage.
    final lightnessPenalty = (candidate.val - 0.58).abs();
    final chromaScore = candidate.sat * (1.0 - lightnessPenalty * 0.55);
    final score = hueShare * 68.0 + bucketShare * 12.0 + chromaScore * 20.0;
    if (score > bestScore) {
      bestScore = score;
      bestArgb = candidate.argb;
    }
  }

  return bestArgb;
}

Future<Color> _loadCoverSeedColor(_CoverSeedKey key) {
  final cached = _cachedCoverSeedColor(key);
  if (cached != null) return SynchronousFuture(cached);
  return _pendingSeedColors.putIfAbsent(key, () async {
    final lease = AppCacheService.protectPaths([key.path]);
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      // Read directly from disk rather than PaintingBinding.imageCache so
      // manual artwork replacement at the same path always reads fresh bytes
      // without touching the displayed cover's cache or running an extra GPU
      // PictureRecorder pass on the UI thread.
      buffer = await ui.ImmutableBuffer.fromFilePath(key.path);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcW = descriptor.width;
      final srcH = descriptor.height;
      int? targetW;
      int? targetH;
      if (srcW > _kCoverExtractMaxDimension ||
          srcH > _kCoverExtractMaxDimension) {
        if (srcW >= srcH) {
          targetW = _kCoverExtractMaxDimension;
          targetH = math.max(
            1,
            (srcH * _kCoverExtractMaxDimension / srcW).round(),
          );
        } else {
          targetH = _kCoverExtractMaxDimension;
          targetW = math.max(
            1,
            (srcW * _kCoverExtractMaxDimension / srcH).round(),
          );
        }
      }
      codec = await descriptor.instantiateCodec(
        targetWidth: targetW,
        targetHeight: targetH,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData();
      image.dispose();
      image = null;
      if (byteData == null) {
        throw const FileSystemException('Unable to read cover pixels');
      }
      final rgba = Uint8List.fromList(
        byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        ),
      );
      final seedArgb = await Isolate.run(() => _selectSeedColorFromRgba(rgba));
      final seedColor = Color(seedArgb);
      _coverSeedColors[key] = seedColor;
      if (_coverSeedColors.length > 64) {
        _coverSeedColors.remove(_coverSeedColors.keys.first);
      }
      return seedColor;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
      lease.release();
      unawaited(_pendingSeedColors.remove(key));
    }
  });
}

Future<ColorScheme> _loadCoverScheme(_CoverSchemeKey key) {
  final cached = _cachedCoverScheme(key);
  if (cached != null) return SynchronousFuture(cached);
  final seedKey = (path: key.path, revision: key.revision);
  final cachedSeed = _cachedCoverSeedColor(seedKey);
  if (cachedSeed != null) {
    final scheme = _schemeFromSeedColor(
      cachedSeed,
      brightness: key.brightness,
      contrast: key.contrast,
    );
    _storeCoverScheme(key, scheme);
    return SynchronousFuture(scheme);
  }
  return _pendingCoverSchemes.putIfAbsent(key, () async {
    try {
      final seedColor = await _loadCoverSeedColor(seedKey);
      final scheme = _schemeFromSeedColor(
        seedColor,
        brightness: key.brightness,
        contrast: key.contrast,
      );
      _storeCoverScheme(key, scheme);
      return scheme;
    } finally {
      unawaited(_pendingCoverSchemes.remove(key));
    }
  });
}

void _storeCoverScheme(_CoverSchemeKey key, ColorScheme scheme) {
  _coverSchemes.remove(key);
  _coverSchemes[key] = scheme;
  if (_coverSchemes.length > 32) {
    _coverSchemes.remove(_coverSchemes.keys.first);
  }
}

/// Prewarms a cover's detail palette off the main thread during idle time so
/// the first frame of playback detail opens with its final theme already warm.
Future<void> prewarmSessionDetailCoverPalette({
  required String coverPath,
  required SessionDetailCoverRevision coverRevision,
  required Brightness brightness,
  required double contrast,
}) async {
  if (coverPath.isEmpty) return;
  final key = (
    path: coverPath,
    revision: coverRevision,
    brightness: brightness,
    contrast: contrast,
  );
  if (_cachedCoverScheme(key) != null) return;
  try {
    await _loadCoverScheme(key);
  } on Exception {
    // Prewarm failures are non-fatal; detail falls back when opened.
  }
}

Color _detailReadableAccent(
  Color candidate,
  Color surface, {
  required bool isDark,
  required bool pureBlack,
  required bool highContrast,
}) {
  final minContrast = highContrast ? 4.5 : 3.5;
  final baseAlpha = sessionDetailVeilBaseAlpha(
    isDark: isDark,
    pureBlack: pureBlack,
    highContrast: highContrast,
  );
  final worstBackdrop = Color.alphaBlend(
    surface.withValues(alpha: baseAlpha),
    isDark ? Colors.white : Colors.black,
  );
  var accent = appReadableAccentColor(
    candidate,
    surface,
    targetContrast: minContrast,
  );
  if (appColorContrastRatio(accent, worstBackdrop) < minContrast) {
    accent = appReadableAccentColor(
      accent,
      worstBackdrop,
      targetContrast: minContrast,
    );
  }
  if (appColorContrastRatio(accent, surface) < minContrast) {
    accent = appReadableAccentColor(
      accent,
      surface,
      targetContrast: minContrast,
    );
  }
  if (highContrast) {
    const minOnContrast = 7.0;
    if (appColorContrastRatio(
          accent,
          appReadableOnColor(accent, minContrast: minOnContrast),
        ) <
        minOnContrast) {
      final hsl = HSLColor.fromColor(accent);
      for (var step = 1; step <= 20; step++) {
        final nextLightness = isDark
            ? (hsl.lightness + step * 0.03).clamp(0.0, 0.92)
            : (hsl.lightness - step * 0.03).clamp(0.08, 1.0);
        final next = hsl.withLightness(nextLightness).toColor();
        final onNext = appReadableOnColor(next, minContrast: minOnContrast);
        if (appColorContrastRatio(next, onNext) >= minOnContrast &&
            appColorContrastRatio(next, surface) >= minContrast &&
            appColorContrastRatio(next, worstBackdrop) >= minContrast) {
          accent = next;
          break;
        }
      }
    }
  }
  return accent;
}

Color _ensureReadableOnColor(
  Color background,
  Color candidate, {
  required double minContrast,
}) {
  if (appColorContrastRatio(candidate, background) >= minContrast) {
    return candidate;
  }
  return appReadableOnColor(background, minContrast: minContrast);
}

ColorScheme _detailCoverScheme(
  ColorScheme scheme,
  bool pureBlack,
  bool highContrast,
) {
  final isDark = scheme.brightness == Brightness.dark;
  final effectivePureBlack = pureBlack && isDark;
  final ramp = applyAppSurfaceRamp(
    scheme,
    seedColor: scheme.primary,
    pureBlack: effectivePureBlack,
    highContrast: highContrast,
  );
  final accent = _detailReadableAccent(
    ramp.primary,
    ramp.surface,
    isDark: isDark,
    pureBlack: effectivePureBlack,
    highContrast: highContrast,
  );
  final minOnContrast = highContrast ? 7.0 : 4.5;
  final onPrimary = appReadableOnColor(accent, minContrast: minOnContrast);
  return ramp.copyWith(
    primary: accent,
    onPrimary: onPrimary,
    onPrimaryContainer: _ensureReadableOnColor(
      ramp.primaryContainer,
      ramp.onPrimaryContainer,
      minContrast: minOnContrast,
    ),
    onSecondaryContainer: _ensureReadableOnColor(
      ramp.secondaryContainer,
      ramp.onSecondaryContainer,
      minContrast: minOnContrast,
    ),
    onTertiaryContainer: _ensureReadableOnColor(
      ramp.tertiaryContainer,
      ramp.onTertiaryContainer,
      minContrast: minOnContrast,
    ),
    surfaceTint: accent,
  );
}

Future<ColorScheme> sessionDetailCoverScheme({
  required String path,
  required SessionDetailCoverRevision revision,
  required Brightness brightness,
  required bool pureBlack,
  required bool highContrast,
}) async {
  final scheme = await _loadCoverScheme((
    path: path,
    revision: revision,
    brightness: brightness,
    contrast: highContrast ? 1.0 : 0.0,
  ));
  return _detailCoverScheme(scheme, pureBlack, highContrast);
}

/// Shares artwork colors without owning artwork discovery or playback state.
class SessionDetailTheme extends StatefulWidget {
  const SessionDetailTheme({
    super.key,
    required this.coverPathFuture,
    required this.initialCoverPath,
    required this.requestKey,
    required this.coverRevision,
    required this.queueColorValue,
    required this.child,
    this.transitionActive,
  });

  final Future<String?> coverPathFuture;
  final String? initialCoverPath;
  final Object requestKey;
  final ({String scope, int epoch, int revision}) coverRevision;
  final int? queueColorValue;
  final ValueListenable<bool>? transitionActive;
  final Widget child;

  @override
  State<SessionDetailTheme> createState() => _SessionDetailThemeState();

  static Animation<Color?>? surfaceOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DetailSurface>()?.color;
}

class _DetailSurface extends InheritedWidget {
  const _DetailSurface({required this.color, required super.child});

  final Animation<Color?> color;

  @override
  bool updateShouldNotify(_DetailSurface oldWidget) => color != oldWidget.color;
}

class _SessionDetailThemeState extends State<SessionDetailTheme>
    with SingleTickerProviderStateMixin {
  ColorScheme? _scheme;
  (Brightness, double)? _appearance;
  (ThemeData, ColorScheme?, int?, bool, bool)? _themeInputs;
  _SessionDetailThemeTween? _themeTween;
  Animation<Color?>? _surface;
  (_SessionDetailThemeTween, double, ThemeData)? _displayedTheme;
  late final AnimationController _themeController;
  late final CurvedAnimation _themeProgress;
  int _request = 0;
  bool _snap = true;
  late final _commitKey = 'detail_palette_${identityHashCode(this)}';
  final _interaction = UiInteractionCoordinator.instance;
  bool _tickerModeEnabled = true;
  bool get _canResolve =>
      _tickerModeEnabled && widget.transitionActive?.value != true;
  bool get _canAnimate => _canResolve && !_interaction.isVisualUpdateDeferred;

  @override
  void initState() {
    super.initState();
    _themeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
      value: 1,
    );
    _themeProgress = CurvedAnimation(
      parent: _themeController,
      curve: Curves.easeInOut,
    );
    widget.transitionActive?.addListener(_handleTransition);
    _interaction.addListener(_handleTransition);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    final effectiveHighContrast =
        AppDesignTokens.of(context).highContrast ||
        MediaQuery.highContrastOf(context);
    final appearance = (
      Theme.of(context).brightness,
      effectiveHighContrast ? 1.0 : 0.0,
    );
    if (_appearance != appearance) {
      _appearance = appearance;
      _scheme = null;
      _updateRequest();
    }
    _handleTransition();
  }

  @override
  void didUpdateWidget(SessionDetailTheme oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionActive != widget.transitionActive) {
      oldWidget.transitionActive?.removeListener(_handleTransition);
      widget.transitionActive?.addListener(_handleTransition);
    }
    if (oldWidget.requestKey != widget.requestKey ||
        oldWidget.coverRevision != widget.coverRevision ||
        oldWidget.initialCoverPath != widget.initialCoverPath ||
        oldWidget.coverPathFuture != widget.coverPathFuture) {
      _updateRequest();
    }
    _handleTransition();
  }

  void _handleTransition() {
    // A full-page theme tick rebuilds its dependents and invalidates the moving
    // content's repaint boundary. Resume from this color after motion settles.
    if (!_canAnimate) {
      _themeController.stop(canceled: false);
    } else if (!_themeController.isCompleted && !_themeController.isAnimating) {
      _themeController.forward();
    }
    _interaction.scheduleCommitFrame();
  }

  ThemeData _currentTheme() {
    final tween = _themeTween!;
    final progress = _themeProgress.value;
    final displayed = _displayedTheme;
    if (displayed != null &&
        displayed.$1 == tween &&
        displayed.$2 == progress) {
      return displayed.$3;
    }
    final theme = tween.evaluate(_themeProgress);
    _displayedTheme = (tween, progress, theme);
    return theme;
  }

  _CoverSchemeKey _keyFor(String path) => (
    path: path,
    revision: widget.coverRevision,
    brightness: _appearance!.$1,
    contrast: _appearance!.$2,
  );

  void _updateRequest() {
    final request = ++_request;
    final path = widget.initialCoverPath;
    final cached = path == null ? null : _cachedCoverScheme(_keyFor(path));
    if (cached != null) {
      _scheme = cached;
      _snap = true;
    } else if (path != null) {
      final cachedSeed = _cachedCoverSeedColor((
        path: path,
        revision: widget.coverRevision,
      ));
      if (cachedSeed != null) {
        final key = _keyFor(path);
        final scheme = _schemeFromSeedColor(
          cachedSeed,
          brightness: key.brightness,
          contrast: key.contrast,
        );
        _storeCoverScheme(key, scheme);
        _scheme = scheme;
        _snap = true;
      }
    }
    final future = widget.coverPathFuture;
    final revision = widget.coverRevision;
    final appearance = _appearance!;
    _interaction.scheduleCommit(
      key: _commitKey,
      canRun: () => _canResolve,
      commit: () => unawaited(_resolve(request, future, revision, appearance)),
    );
  }

  Future<void> _resolve(
    int request,
    Future<String?> future,
    ({String scope, int epoch, int revision}) revision,
    (Brightness, double) appearance,
  ) async {
    String? path;
    try {
      path = await future;
    } on Exception {
      // A failed lookup uses the same queue/application fallback as no artwork.
    }
    if (!mounted || request != _request) return;
    // Discovery may finish after a new route starts moving or covers this page.
    // Gate extraction separately from waiting for the artwork path.
    _interaction.scheduleCommit(
      key: _commitKey,
      canRun: () => _canResolve,
      commit: () => unawaited(_extract(request, path, revision, appearance)),
    );
  }

  Future<void> _extract(
    int request,
    String? path,
    ({String scope, int epoch, int revision}) revision,
    (Brightness, double) appearance,
  ) async {
    if (!mounted || request != _request) return;
    ColorScheme? scheme;
    try {
      if (path != null && path.isNotEmpty) {
        scheme = await _loadCoverScheme((
          path: path,
          revision: revision,
          brightness: appearance.$1,
          contrast: appearance.$2,
        ));
      }
    } on Exception {
      // Artwork is optional; unreadable artwork restores this track's fallback.
      scheme = null;
    }
    if (!mounted || request != _request) return;
    _interaction.scheduleCommit(
      key: _commitKey,
      canRun: () => _canResolve,
      commit: () {
        if (!mounted || request != _request || scheme == _scheme) return;
        setState(() {
          _scheme = scheme;
          _snap = false;
        });
      },
    );
  }

  @override
  void dispose() {
    _request++;
    widget.transitionActive?.removeListener(_handleTransition);
    _interaction.removeListener(_handleTransition);
    _interaction.cancelCommit(_commitKey);
    _themeProgress.dispose();
    _themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final tokens = AppDesignTokens.of(context);
    final pureBlack = tokens.pureBlack;
    final effectiveHighContrast =
        tokens.highContrast || MediaQuery.highContrastOf(context);
    final queueColor = widget.queueColorValue;
    final inputs = (
      base,
      _scheme,
      queueColor,
      pureBlack,
      effectiveHighContrast,
    );
    final snap = _snap || MediaQuery.disableAnimationsOf(context);
    if (_themeInputs != inputs) {
      _themeInputs = inputs;
      // Reuse the complete theme: state-property callbacks use identity
      // equality, so recreating them would animate unchanged colors again.
      final effectiveCoverScheme = _scheme == null
          ? null
          : _detailCoverScheme(_scheme!, pureBlack, effectiveHighContrast);
      final target = effectiveCoverScheme != null
          ? _applyDetailColorScheme(base, effectiveCoverScheme)
          : queueColor != null
          ? createPlaybackQueueSessionDetailTheme(
              base,
              Color(queueColor),
              highContrast: effectiveHighContrast,
            )
          : base;
      final current = _themeTween == null ? target : _currentTheme();
      // Keep the large background continuous even when the control palette
      // advances in steps or a second cover arrives during the fade.
      _surface = ColorTween(
        begin: _surface?.value ?? current.colorScheme.surface,
        end: target.colorScheme.surface,
      ).animate(_themeProgress);
      _themeTween = _SessionDetailThemeTween(
        base: base,
        begin: current,
        end: target,
      );
      if (snap) {
        _themeController.value = 1;
      } else {
        _themeController.value = 0;
        if (_canAnimate) _themeController.forward();
      }
    } else if (snap && !_themeController.isCompleted) {
      _themeController.value = 1;
    }
    return _DetailSurface(
      color: _surface!,
      child: AnimatedBuilder(
        animation: _themeProgress,
        builder: (context, child) =>
            Theme(data: _currentTheme(), child: child!),
        child: widget.child,
      ),
    );
  }
}

class _SessionDetailThemeTween {
  _SessionDetailThemeTween({
    required this.base,
    required this.begin,
    required this.end,
  });

  // Keep the veil continuous while bounding full-tree ThemeData rebuilds.
  static const int _interpolationSteps = 6;

  final ThemeData base;
  final ThemeData begin;
  final ThemeData end;
  int? _cachedStep;
  ThemeData? _cachedTheme;

  ThemeData evaluate(Animation<double> animation) {
    final t = animation.value;
    if (t <= 0.0) return begin;
    if (t >= 1.0) return end;
    if (begin.colorScheme == end.colorScheme) return end;
    final step = (t * _interpolationSteps).round();
    if (step <= 0) return begin;
    if (step >= _interpolationSteps) return end;
    if (_cachedStep == step && _cachedTheme != null) return _cachedTheme!;
    final scheme = ColorScheme.lerp(
      begin.colorScheme,
      end.colorScheme,
      step / _interpolationSteps,
    );
    _cachedStep = step;
    return _cachedTheme = _applyDetailColorScheme(base, scheme);
  }
}

ThemeData _applyDetailColorScheme(ThemeData base, ColorScheme scheme) {
  final floatingSurface = appFloatingSurfaceColor(scheme);
  InputBorder? inputBorder(InputBorder? border, Color color) =>
      border?.copyWith(borderSide: border.borderSide.copyWith(color: color));
  ShapeBorder? surfaceBorder(ShapeBorder? shape) => shape is OutlinedBorder
      ? shape.copyWith(
          side: shape.side.copyWith(
            color: scheme.outlineVariant.withValues(alpha: shape.side.color.a),
          ),
        )
      : shape;
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    dividerColor: scheme.outlineVariant,
    hoverColor: appHoverTint(scheme),
    focusColor: scheme.primary.withValues(alpha: 0.12),
    splashColor: appPressedTint(scheme),
    switchTheme: appSwitchTheme(scheme),
    textTheme: applyAppTextThemeColors(
      base.textTheme,
      scheme,
      highContrast: base.extension<AppDesignTokens>()?.highContrast ?? false,
    ),
    tooltipTheme: appTooltipTheme(
      base: base.tooltipTheme,
      colorScheme: scheme,
      textTheme: base.textTheme,
      tokens:
          base.extension<AppDesignTokens>() ??
          (scheme.brightness == Brightness.dark
              ? AppDesignTokens.dark
              : AppDesignTokens.light),
      platform: base.platform,
    ),
    iconTheme: base.iconTheme.copyWith(color: scheme.onSurface),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
    ),
    cardTheme: base.cardTheme.copyWith(
      color: scheme.surfaceContainerLow,
      shape: surfaceBorder(base.cardTheme.shape),
    ),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: floatingSurface,
      modalBackgroundColor: floatingSurface,
      dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.42),
      shape: surfaceBorder(base.bottomSheetTheme.shape),
    ),
    dialogTheme: base.dialogTheme.copyWith(
      backgroundColor: floatingSurface,
      shape: surfaceBorder(base.dialogTheme.shape),
      titleTextStyle: base.textTheme.headlineSmall?.copyWith(
        color: scheme.onSurface,
      ),
      contentTextStyle: base.textTheme.bodyMedium?.copyWith(
        color: scheme.onSurface,
      ),
    ),
    popupMenuTheme: base.popupMenuTheme.copyWith(
      color: floatingSurface,
      shape: surfaceBorder(base.popupMenuTheme.shape),
    ),
    snackBarTheme: base.snackBarTheme.copyWith(
      backgroundColor: floatingSurface,
      contentTextStyle: base.snackBarTheme.contentTextStyle?.copyWith(
        color: scheme.onSurface,
      ),
    ),
    scrollbarTheme: base.scrollbarTheme.copyWith(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged)) return scheme.primary;
        if (states.contains(WidgetState.hovered)) {
          return scheme.primary.withValues(alpha: 0.7);
        }
        return scheme.outlineVariant.withValues(alpha: 0.5);
      }),
    ),
    sliderTheme: base.sliderTheme.copyWith(
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.primary.withValues(alpha: 0.22),
      thumbColor: scheme.primary,
      overlayColor: scheme.primary.withValues(alpha: 0.15),
    ),
    textButtonTheme: TextButtonThemeData(
      style: appButtonPressInk(
        appTextButtonStyle(
          style: (base.textButtonTheme.style ?? const ButtonStyle()).merge(
            ButtonStyle(
              foregroundColor: ButtonStyleButton.defaultColor(
                scheme.primary,
                scheme.onSurface.withValues(alpha: 0.38),
              ),
            ),
          ),
        ),
        appPressedTint(scheme),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: appSurfaceButtonStyle(
        style: (base.filledButtonTheme.style ?? const ButtonStyle()).merge(
          FilledButton.styleFrom(
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
            disabledBackgroundColor: scheme.onSurface.withValues(alpha: 0.12),
          ),
        ),
        colorScheme: scheme,
        platform: base.platform,
        defaultBackgroundColor: scheme.primary,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: appSurfaceButtonStyle(
        style: (base.outlinedButtonTheme.style ?? const ButtonStyle()).merge(
          ButtonStyle(
            side: WidgetStatePropertyAll(
              BorderSide(color: scheme.outlineVariant),
            ),
          ),
        ),
        colorScheme: scheme,
        platform: base.platform,
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      color: appChipColor(colorScheme: scheme, platform: base.platform),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: appSegmentedButtonStyle(
        tokens: base.extension<AppDesignTokens>(),
        colorScheme: scheme,
        platform: base.platform,
      ),
    ),
    listTileTheme: base.listTileTheme.copyWith(
      textColor: scheme.onSurface,
      titleTextStyle: base.listTileTheme.titleTextStyle?.copyWith(
        color: scheme.onSurface,
      ),
      subtitleTextStyle: base.listTileTheme.subtitleTextStyle?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      fillColor: scheme.surfaceContainer,
      border: inputBorder(
        base.inputDecorationTheme.border,
        scheme.outlineVariant,
      ),
      enabledBorder: inputBorder(
        base.inputDecorationTheme.enabledBorder,
        scheme.outlineVariant,
      ),
      disabledBorder: inputBorder(
        base.inputDecorationTheme.disabledBorder,
        scheme.outlineVariant,
      ),
      focusedBorder: inputBorder(
        base.inputDecorationTheme.focusedBorder,
        scheme.primary,
      ),
      labelStyle: base.inputDecorationTheme.labelStyle?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      hintStyle: base.inputDecorationTheme.hintStyle?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      helperStyle: base.inputDecorationTheme.helperStyle?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    ),
  );
}

// Flutter insets the track by the larger of the thumb and overlay radii.
const sessionDetailProgressTrackInset = 12.0;

SliderThemeData sessionDetailProgressSliderTheme(
  BuildContext context,
  Color primaryColor,
) => SliderTheme.of(context).copyWith(
  trackHeight: 3,
  thumbShape: const RoundSliderThumbShape(
    enabledThumbRadius: 6,
    elevation: 2,
    pressedElevation: 5,
  ),
  overlayShape: const RoundSliderOverlayShape(
    overlayRadius: sessionDetailProgressTrackInset,
  ),
  activeTrackColor: primaryColor,
  inactiveTrackColor: primaryColor.withValues(alpha: 0.22),
  thumbColor: primaryColor,
  overlayColor: primaryColor.withValues(alpha: 0.15),
);

const sessionDetailVolumeTrackInset = 14.0;

SliderThemeData sessionDetailVolumeSliderTheme(
  BuildContext context, {
  required bool isBoosted,
}) {
  final accent = isBoosted
      ? AppDesignTokens.of(context).warning
      : Theme.of(context).colorScheme.primary;
  return SliderTheme.of(context).copyWith(
    trackHeight: 6,
    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
    overlayShape: const RoundSliderOverlayShape(
      overlayRadius: sessionDetailVolumeTrackInset,
    ),
    activeTrackColor: accent,
    thumbColor: accent,
    overlayColor: accent.withValues(alpha: 0.14),
  );
}

BoxDecoration sessionDetailPlayButtonDecoration(
  BuildContext context,
  Color primaryColor, {
  required bool enabled,
  bool compactShadow = false,
  double? buttonSize,
}) {
  final theme = Theme.of(context);
  final tokens = AppDesignTokens.of(context);
  final cornerRadius = buttonSize == null
      ? tokens.iconButtonCornerRadius
      : tokens.iconButtonRadiusFor(buttonSize);
  return BoxDecoration(
    shape: cornerRadius == null ? BoxShape.circle : BoxShape.rectangle,
    borderRadius: cornerRadius == null
        ? null
        : BorderRadius.circular(cornerRadius),
    color: enabled ? primaryColor : theme.colorScheme.surfaceContainerHighest,
    boxShadow: enabled
        ? [
            BoxShadow(
              color: primaryColor.withValues(
                alpha: compactShadow
                    ? (theme.brightness == Brightness.dark ? 0.26 : 0.18)
                    : (theme.brightness == Brightness.dark ? 0.38 : 0.24),
              ),
              blurRadius: compactShadow ? 8 : 18,
              offset: Offset(0, compactShadow ? 2 : 4),
            ),
          ]
        : null,
  );
}

ThemeData createPlaybackQueueSessionDetailTheme(
  ThemeData base,
  Color queueColor, {
  bool highContrast = false,
}) {
  final tokens = base.extension<AppDesignTokens>();
  final isDark = base.brightness == Brightness.dark;
  final effectivePureBlack = (tokens?.pureBlack ?? false) && isDark;
  final effectiveHighContrast = highContrast || (tokens?.highContrast ?? false);
  final generated = ColorScheme.fromSeed(
    seedColor: queueColor,
    brightness: base.brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    contrastLevel: effectiveHighContrast ? 1.0 : 0.0,
  );
  final accent = _detailReadableAccent(
    queueColor,
    base.colorScheme.surface,
    isDark: isDark,
    pureBlack: effectivePureBlack,
    highContrast: effectiveHighContrast,
  );
  final minOnAccentContrast = effectiveHighContrast ? 7.0 : 4.5;
  final onAccent = _ensureReadableOnColor(
    accent,
    generated.onPrimary,
    minContrast: minOnAccentContrast,
  );
  final scheme = base.colorScheme.copyWith(
    primary: accent,
    onPrimary: onAccent,
    primaryContainer: generated.primaryContainer,
    onPrimaryContainer: _ensureReadableOnColor(
      generated.primaryContainer,
      generated.onPrimaryContainer,
      minContrast: minOnAccentContrast,
    ),
    secondary: generated.secondary,
    onSecondary: generated.onSecondary,
    secondaryContainer: generated.secondaryContainer,
    onSecondaryContainer: _ensureReadableOnColor(
      generated.secondaryContainer,
      generated.onSecondaryContainer,
      minContrast: minOnAccentContrast,
    ),
    tertiary: generated.tertiary,
    onTertiary: generated.onTertiary,
    tertiaryContainer: generated.tertiaryContainer,
    onTertiaryContainer: _ensureReadableOnColor(
      generated.tertiaryContainer,
      generated.onTertiaryContainer,
      minContrast: minOnAccentContrast,
    ),
    surfaceTint: accent,
  );
  return _applyDetailColorScheme(base, scheme);
}
