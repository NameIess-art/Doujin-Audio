import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../ui/color_contrast.dart';
import 'app_tap_highlight.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';

// Balanced default pill padding (horizontal 16, vertical 10) so StadiumBorder
// buttons never look stubby or cramped around short labels.
const appPillPadding = AppControlMetrics.pillPadding;

ButtonStyle appCompactIconButtonStyle({
  double size = AppControlMetrics.rowIconButtonSize,
  double iconSize = AppControlMetrics.standardIconSize,
  OutlinedBorder? shape,
  Color? foregroundColor,
  Color? backgroundColor,
  MaterialTapTargetSize? tapTargetSize,
  TargetPlatform? platform,
  bool allowThemeHighlight = true,
}) => appIconButtonStyle(
  IconButton.styleFrom(
    fixedSize: Size.square(size),
    minimumSize: Size.square(size),
    maximumSize: Size.square(size),
    padding: EdgeInsets.zero,
    iconSize: iconSize,
    visualDensity: VisualDensity.standard,
    tapTargetSize:
        tapTargetSize ??
        (platform != null
            ? AppControlMetrics.compactTapTargetSize(platform)
            : MaterialTapTargetSize.shrinkWrap),
    shape: shape,
    foregroundColor: foregroundColor,
    backgroundColor: backgroundColor,
  ),
  null,
  allowThemeHighlight,
);

ButtonStyle appCompactTextButtonStyle({
  OutlinedBorder? shape,
  double minHeight = AppControlMetrics.compactButtonHeight,
  double minWidth = 0,
  double iconSize = AppControlMetrics.buttonIconSize,
  EdgeInsetsGeometry padding = AppControlMetrics.compactTextButtonPadding,
  Color? foregroundColor,
  TextStyle? textStyle,
  MaterialTapTargetSize? tapTargetSize,
  TargetPlatform? platform,
  bool showPointerFeedback = true,
  bool scaleOnPress = false,
}) => appTextButtonStyle(
  style: TextButton.styleFrom(
    alignment: Alignment.center,
    foregroundColor: foregroundColor,
    minimumSize: Size(minWidth, minHeight),
    padding: padding,
    iconSize: iconSize,
    shape: shape,
    tapTargetSize:
        tapTargetSize ??
        (platform != null
            ? AppControlMetrics.compactTapTargetSize(platform)
            : MaterialTapTargetSize.shrinkWrap),
    textStyle: textStyle,
  ),
  showPointerFeedback: showPointerFeedback,
  scaleOnPress: scaleOnPress,
);

ButtonStyle appCompactOutlinedButtonStyle(
  BuildContext context, {
  double minHeight = AppControlMetrics.compactButtonHeight,
  double minWidth = 0,
  double iconSize = AppControlMetrics.buttonIconSize,
  EdgeInsetsGeometry padding = AppControlMetrics.compactTextButtonPadding,
  Color? foregroundColor,
  Color? backgroundColor,
  BorderSide? side,
  TextStyle? textStyle,
  OutlinedBorder? shape,
  MaterialTapTargetSize? tapTargetSize,
}) {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  return appSurfaceButtonStyle(
    style: OutlinedButton.styleFrom(
      alignment: Alignment.center,
      foregroundColor: foregroundColor,
      backgroundColor: backgroundColor,
      minimumSize: Size(minWidth, minHeight),
      padding: padding,
      iconSize: iconSize,
      side: side,
      shape: shape ?? AppDesignTokens.of(context).buttonShape,
      visualDensity: VisualDensity.standard,
      tapTargetSize:
          tapTargetSize ?? AppControlMetrics.compactTapTargetSize(theme.platform),
      textStyle: textStyle,
    ),
    colorScheme: cs,
    platform: theme.platform,
  );
}

ButtonStyle appTonalButtonStyle(
  BuildContext context, {
  double minHeight = AppControlMetrics.buttonHeight,
  double minWidth = AppControlMetrics.buttonMinWidth,
  double iconSize = AppControlMetrics.buttonIconSize,
  EdgeInsetsGeometry padding = AppControlMetrics.pillPadding,
  Color? backgroundColor,
  Color? foregroundColor,
  TextStyle? textStyle,
  MaterialTapTargetSize? tapTargetSize,
}) {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final effectiveBackground = backgroundColor ?? cs.secondaryContainer;
  return appSurfaceButtonStyle(
    style: FilledButton.styleFrom(
      alignment: Alignment.center,
      elevation: 0,
      minimumSize: Size(minWidth, minHeight),
      padding: padding,
      iconSize: iconSize,
      visualDensity: VisualDensity.standard,
      tapTargetSize:
          tapTargetSize ??
          AppControlMetrics.compactTapTargetSize(theme.platform),
      shape: AppDesignTokens.of(context).buttonShape,
      backgroundColor: effectiveBackground,
      foregroundColor: foregroundColor ?? cs.onSecondaryContainer,
      textStyle:
          textStyle ??
          theme.textTheme.labelLarge?.copyWith(
            fontWeight: theme.platform == TargetPlatform.windows
                ? FontWeight.w600
                : FontWeight.w700,
          ),
    ),
    colorScheme: cs,
    platform: theme.platform,
    defaultBackgroundColor: backgroundColor != null
        ? cs.secondaryContainer
        : effectiveBackground,
  );
}

ButtonStyle appButtonStyle([ButtonStyle? style]) {
  final base = (style ?? const ButtonStyle()).copyWith(
    mouseCursor: WidgetStateProperty.resolveWith(
      (states) =>
          style?.mouseCursor?.resolve(states) ??
          WidgetStateMouseCursor.clickable.resolve(states),
    ),
  );
  final tint = style?.overlayColor?.resolve(const {WidgetState.pressed});
  return tint == null || style?.splashFactory != null
      ? base
      : appButtonPressInk(base, tint);
}

// Material also paints a pressed InkHighlight whose ticker can be muted by
// navigation. Keep the press in the self-expiring splash, preserving hover/focus.
ButtonStyle appButtonPressInk(ButtonStyle style, Color tint) => style.copyWith(
  splashFactory: AppTapHighlightFactory(
    showQuickTap: true,
    animateRipple: false,
    fixedColor: tint,
  ),
  overlayColor: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.pressed)
        ? Colors.transparent
        : style.overlayColor?.resolve(states),
  ),
);

// Used when the control already paints its own state-dependent fill.
ButtonStyle _buttonStyleWithoutPointerInk([ButtonStyle? style]) =>
    appButtonStyle(style).copyWith(
      splashFactory: NoSplash.splashFactory,
      overlayColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.hovered) ||
                states.contains(WidgetState.pressed)
            ? Colors.transparent
            : style?.overlayColor?.resolve(states),
      ),
    );

ButtonStyle appIconButtonStyle([
  ButtonStyle? style,
  WidgetStatesController? pointerStates,
  bool allowThemeHighlight = true,
]) => _iconButtonStyle(
  style,
  pointerStates,
  allowThemeHighlight: allowThemeHighlight,
);

ButtonStyle appTransportIconButtonStyle(ButtonStyle style) =>
    _iconButtonStyle(style, null, isTransportControl: true);

ButtonStyle _iconButtonStyle(
  ButtonStyle? style,
  WidgetStatesController? pointerStates, {
  bool isTransportControl = false,
  bool allowThemeHighlight = true,
}) =>
    (allowThemeHighlight
            ? appButtonStyle(style)
            : _buttonStyleWithoutPointerInk(style))
        .copyWith(
          backgroundBuilder: pointerStates == null
              ? _touchButtonLayer(style)
              : style?.backgroundBuilder,
          foregroundBuilder: (context, states, icon) {
            final backgroundColor = style?.backgroundColor?.resolve(states);
            if (pointerStates != null) {
              return AppButtonIcon(
                states: pointerStates,
                backgroundColor: backgroundColor,
                allowThemeHighlight: allowThemeHighlight,
                child: icon!,
              );
            }
            return _ButtonIconFeedback(
              pressed: states.contains(WidgetState.pressed),
              hovered: states.contains(WidgetState.hovered),
              enabled: !states.contains(WidgetState.disabled),
              allowThemeHighlight: allowThemeHighlight,
              isTransportControl: isTransportControl,
              backgroundColor: backgroundColor,
              child: icon!,
            );
          },
        );

bool _hasReadableContrast(
  Color foreground,
  Color? background, {
  double minContrast = 3.0,
}) {
  if (foreground.a == 0) return false;
  if (background == null || background.a <= 0.2) return true;
  return appColorContrastRatio(foreground, background) >= minContrast;
}

/// Computes the hover/press accent shift when a button's resting foreground is
/// already [accent]. Very light accents (such as dark monochrome `#F5F5F7`)
/// step subtly darker so pointer feedback stays clearly visible.
Color appAccentFeedbackColor(ColorScheme cs, Color accent) {
  if (accent.computeLuminance() > 0.78) {
    return Color.lerp(accent, cs.onSurfaceVariant, 0.28)!;
  }
  return Color.lerp(
    accent,
    cs.brightness == Brightness.dark ? Colors.white : cs.onPrimaryContainer,
    cs.brightness == Brightness.dark ? 0.32 : 0.35,
  )!;
}

double _reducedMotionOpacity(bool reduceMotion, bool pressed, bool hovered) =>
    reduceMotion && pressed
    ? 0.72
    : reduceMotion && hovered
    ? 0.85
    : 1.0;

Duration _surfaceAnimationDuration(BuildContext context) =>
    !TickerMode.valuesOf(context).enabled ||
        MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : AppInteractionEffects.of(
        context,
      ).buttonDuration(AppButtonFeedbackKind.surface, pressed: false);

/// Computes the icon transform, opacity, color, and duration for pointer button
/// feedback while respecting [TickerMode], reduced motion, and Windows hover.
({double scale, double opacity, Color? color, Duration duration})
resolveAppButtonIconFeedback({
  required BuildContext context,
  required bool pressed,
  required bool hovered,
  required bool enabled,
  Color? baseColor,
  Color? backgroundColor,
  bool allowThemeHighlight = true,
  bool isTransportControl = false,
}) {
  final theme = Theme.of(context);
  final effects = AppInteractionEffects.of(context);
  final isWindows = theme.platform == TargetPlatform.windows;
  final visible = TickerMode.valuesOf(context).enabled;
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final isPressed = visible && enabled && pressed;
  final isHovered = visible && enabled && hovered && isWindows;
  final cs = theme.colorScheme;
  final highlight =
      allowThemeHighlight &&
      (isHovered || (isPressed && !isTransportControl)) &&
      _hasReadableContrast(cs.primary, backgroundColor);
  final color = !highlight
      ? baseColor
      : baseColor != null && baseColor.toARGB32() == cs.primary.toARGB32()
      ? appAccentFeedbackColor(cs, cs.primary)
      : cs.primary;
  return (
    scale: !reduceMotion && isPressed
        ? effects.iconPressScale(transport: isTransportControl)
        : 1.0,
    opacity: _reducedMotionOpacity(reduceMotion, isPressed, isHovered),
    color: color,
    duration: !visible || reduceMotion || !enabled
        ? Duration.zero
        : effects.buttonDuration(
            AppButtonFeedbackKind.icon,
            pressed: isPressed,
            transport: isTransportControl,
          ),
  );
}

({double? scale, double opacity, Color? color, Duration duration})
resolveAppTextButtonFeedback({
  bool hoverOnAndroid = false,
  required BuildContext context,
  required bool pressed,
  required bool hovered,
  required bool enabled,
  Color? baseColor,
  Color? backgroundColor,
  Color? accentColor,
  bool scaleOnPress = false,
}) {
  final theme = Theme.of(context);
  final effects = AppInteractionEffects.of(context);
  final isWindows = theme.platform == TargetPlatform.windows;
  final visible = TickerMode.valuesOf(context).enabled;
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final isPressed = visible && enabled && pressed;
  final isHovered = visible && enabled && hovered && (isWindows || hoverOnAndroid);
  final cs = theme.colorScheme;
  final accent = accentColor ?? cs.primary;
  final canHighlight =
      (isHovered || isPressed) &&
      _hasReadableContrast(accent, backgroundColor, minContrast: 4.5);
  final color = !canHighlight
      ? baseColor
      : baseColor == accent
      ? appAccentFeedbackColor(cs, accent)
      : accent;
  final pressedScale = effects.textPressScale(
    scaleOnPress: theme.platform != TargetPlatform.android || scaleOnPress,
  );
  return (
    scale: pressedScale == null
        ? null
        : (!reduceMotion && isPressed ? pressedScale : 1.0),
    opacity: _reducedMotionOpacity(reduceMotion, isPressed, isHovered),
    color: color,
    duration: !visible || reduceMotion || !enabled
        ? Duration.zero
        : effects.buttonDuration(
            AppButtonFeedbackKind.text,
            pressed: isPressed,
          ),
  );
}

Widget _identityForegroundBuilder(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => child ?? const SizedBox.shrink();

/// Computes whole-button motion feedback for large pill/surface action buttons,
/// distinct from icon-only buttons.
({double scale, bool pressed, bool hovered, Duration duration})
resolveAppSurfaceButtonFeedback({
  required BuildContext context,
  required bool pressed,
  required bool hovered,
  required bool enabled,
}) {
  final effects = AppInteractionEffects.of(context);
  final visible = TickerMode.valuesOf(context).enabled;
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final isPressed = visible && enabled && pressed;
  final isHovered = visible && enabled && hovered;
  return (
    scale: !reduceMotion && isPressed ? effects.surfacePressScale : 1.0,
    pressed: isPressed,
    hovered: isHovered,
    duration: !visible || reduceMotion || !enabled
        ? Duration.zero
        : effects.buttonDuration(
            AppButtonFeedbackKind.surface,
            pressed: isPressed,
          ),
  );
}

Color appHoverTint(ColorScheme colors) => colors.primary.withValues(
  alpha: colors.brightness == Brightness.dark ? 0.14 : 0.08,
);

Color appPressedTint(ColorScheme colors) => colors.primary.withValues(
  alpha: colors.brightness == Brightness.dark ? 0.22 : 0.14,
);

Color appSurfaceHighlight(
  ColorScheme colors,
  Color background, {
  required bool pressed,
  required bool hovered,
}) {
  if (!pressed && !hovered) return background;
  return Color.alphaBlend(
    _surfaceTint(colors, background, pressed),
    background,
  );
}

Color appLabelledButtonHighlight(
  ColorScheme colors, {
  required Color foreground,
  required Color background,
}) {
  final surface = Color.alphaBlend(background, colors.surface);
  if (foreground != colors.primary &&
      _hasReadableContrast(colors.primary, surface, minContrast: 4.5)) {
    return colors.primary;
  }
  // Filled actions need a foreground that still reads against their fill.
  for (final factor in const [0.20, 0.12, 0.08]) {
    final tinted = Color.lerp(foreground, surface, factor)!;
    if (_hasReadableContrast(tinted, surface, minContrast: 4.5)) {
      return tinted;
    }
  }
  final fallback = Color.lerp(foreground, surface, 0.12)!;
  return _hasReadableContrast(fallback, surface) ? fallback : foreground;
}

Color _surfaceTint(ColorScheme colors, Color background, bool pressed) {
  final tint = pressed ? appPressedTint(colors) : appHoverTint(colors);
  // On filled controls, pick a tint that remains visible in monochrome themes.
  if (background.a < 0.85 || _hasReadableContrast(colors.primary, background)) {
    return tint;
  }
  final foreground =
      ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? Colors.white
      : Colors.black;
  return foreground.withValues(alpha: tint.a);
}

ButtonStyle appSurfaceButtonStyle({
  ButtonStyle? style,
  required ColorScheme colorScheme,
  required TargetPlatform platform,
  Color defaultBackgroundColor = Colors.transparent,
  Duration? animationDuration,
}) {
  final base = _buttonStyleWithoutPointerInk(style);
  final android = platform == TargetPlatform.android;
  final resolvedDuration =
      animationDuration ??
      AppInteractionEffects.forPlatform(
        platform,
      ).buttonDuration(AppButtonFeedbackKind.surface, pressed: false);
  Color? restingBackground(Set<WidgetState> states) =>
      style?.backgroundColor?.resolve(_restingStates(states));

  final surface = base.copyWith(
    animationDuration: android ? Duration.zero : resolvedDuration,
    foregroundBuilder: _identityForegroundBuilder,
    side: platform == TargetPlatform.windows
        ? WidgetStateProperty.resolveWith((states) {
            final baseSide = style?.side?.resolve(states);
            if (!states.contains(WidgetState.focused) ||
                states.contains(WidgetState.disabled)) {
              return baseSide;
            }
            final bg = restingBackground(states) ?? defaultBackgroundColor;
            final ringColor = _hasReadableContrast(colorScheme.primary, bg)
                ? colorScheme.primary
                : colorScheme.onSurface;
            return BorderSide(color: ringColor, width: 2);
          })
        : base.side,
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      final background = restingBackground(states);
      if (states.contains(WidgetState.disabled)) return background;
      final pressed = states.contains(WidgetState.pressed);
      if (android && pressed) return background;
      final hovered = states.contains(WidgetState.hovered);
      if (!pressed && !hovered) return background;
      return appSurfaceHighlight(
        colorScheme,
        background ?? defaultBackgroundColor,
        pressed: pressed,
        hovered: hovered,
      );
    }),
  );
  if (!android) return surface;
  return appButtonPressInk(
    surface,
    _surfaceTint(
      colorScheme,
      restingBackground(const {}) ?? defaultBackgroundColor,
      true,
    ),
  );
}

Set<WidgetState> _restingStates(Set<WidgetState> states) =>
    states.difference(const {WidgetState.hovered, WidgetState.pressed});

ButtonStyle appTextButtonStyle({
  ButtonStyle? style,
  bool showPointerFeedback = true,
  bool scaleOnPress = false,
}) =>
    (showPointerFeedback
            ? appButtonStyle(style)
            : _buttonStyleWithoutPointerInk(style))
        .copyWith(
          backgroundBuilder: showPointerFeedback
              ? _touchButtonLayer(style)
              : _identityForegroundBuilder,
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => style?.backgroundColor?.resolve(_restingStates(states)),
          ),
          side: style?.side == null
              ? null
              : WidgetStateProperty.resolveWith(
                  (states) => style!.side!.resolve(_restingStates(states)),
                ),
          foregroundBuilder: !showPointerFeedback
              ? _identityForegroundBuilder
              : (context, states, child) => _TextButtonFeedback(
                  pressed: states.contains(WidgetState.pressed),
                  hovered: states.contains(WidgetState.hovered),
                  enabled: !states.contains(WidgetState.disabled),
                  scaleOnPress: scaleOnPress,
                  backgroundColor: style?.backgroundColor?.resolve(
                    _restingStates(states),
                  ),
                  child: child ?? const SizedBox.shrink(),
                ),
        );

ButtonLayerBuilder _touchButtonLayer(ButtonStyle? style) =>
    (context, states, child) => AppTouchFeedback(
      enabled: !states.contains(WidgetState.disabled),
      child:
          style?.backgroundBuilder?.call(context, states, child) ??
          child ??
          const SizedBox.shrink(),
    );

ButtonStyle appSegmentedButtonStyle({
  AppDesignTokens? tokens,
  ButtonStyle? style,
  required ColorScheme colorScheme,
  required TargetPlatform platform,
}) {
  final base = style ?? const ButtonStyle();
  return appSurfaceButtonStyle(
    style: base.copyWith(
      shape:
          base.shape ??
          (tokens == null ? null : WidgetStatePropertyAll(tokens.buttonShape)),
      alignment: base.alignment ?? Alignment.center,
      padding:
          base.padding ??
          const WidgetStatePropertyAll(
            AppControlMetrics.segmentedButtonPadding,
          ),
      minimumSize:
          base.minimumSize ??
          const WidgetStatePropertyAll(Size(0, AppControlMetrics.buttonHeight)),
      tapTargetSize:
          base.tapTargetSize ??
          AppControlMetrics.compactTapTargetSize(platform),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            base.backgroundColor?.resolve(states) ??
            (states.contains(WidgetState.selected) &&
                    !states.contains(WidgetState.disabled)
                ? colorScheme.secondaryContainer
                : null),
      ),
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? colorScheme.primary.withValues(alpha: 0.12)
            : base.overlayColor?.resolve(states),
      ),
    ),
    colorScheme: colorScheme,
    platform: platform,
  );
}

Color appChipUnselectedFill(ColorScheme colorScheme) {
  final isDark = colorScheme.brightness == Brightness.dark;
  return colorScheme.surfaceContainerHighest.withValues(
    alpha: isDark ? 0.45 : 0.58,
  );
}

Color appChipSelectedFill(ColorScheme colorScheme, {Color? accentColor}) {
  final isDark = colorScheme.brightness == Brightness.dark;
  return (accentColor ?? colorScheme.primary).withValues(
    alpha: isDark ? 0.20 : 0.14,
  );
}

ChipThemeData appChipTheme({
  required ColorScheme colorScheme,
  required TargetPlatform platform,
  AppDesignTokens? tokens,
  TextStyle? baseLabelStyle,
}) {
  final isDark = colorScheme.brightness == Brightness.dark;
  final resolvedTokens =
      tokens ?? (isDark ? AppDesignTokens.dark : AppDesignTokens.light);
  return ChipThemeData(
    showCheckmark: false,
    padding: AppControlMetrics.chipPadding,
    labelPadding: EdgeInsets.zero,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(resolvedTokens.chipRadius),
    ),
    side: WidgetStateBorderSide.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return resolvedTokens.highContrast
            ? BorderSide(
                color: colorScheme.onSurface.withValues(alpha: 0.24),
                width: 0.8,
              )
            : BorderSide.none;
      }
      if (platform == TargetPlatform.windows &&
          states.contains(WidgetState.focused)) {
        return BorderSide(color: colorScheme.primary, width: 2);
      }
      if (states.contains(WidgetState.selected)) {
        return BorderSide(
          color: colorScheme.primary.withValues(
            alpha: resolvedTokens.highContrast
                ? 0.85
                : (isDark ? 0.48 : 0.36),
          ),
          width: 0.8,
        );
      }
      return resolvedTokens.highContrast
          ? BorderSide(
              color: colorScheme.outlineVariant.withValues(
                alpha: resolvedTokens.standardBorderAlpha,
              ),
              width: 0.8,
            )
          : BorderSide.none;
    }),
    color: appChipColor(colorScheme: colorScheme, platform: platform),
    labelStyle: (baseLabelStyle ?? const TextStyle(fontSize: 14)).copyWith(
      color: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? colorScheme.onSurface.withValues(alpha: 0.38)
            : states.contains(WidgetState.selected)
            ? colorScheme.primary
            : colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

WidgetStateProperty<Color?> appChipColor({
  required ColorScheme colorScheme,
  required TargetPlatform platform,
  Color? background,
  Color? selectedBackground,
}) => WidgetStateProperty.resolveWith((states) {
  if (states.contains(WidgetState.disabled)) return null;
  final base = states.contains(WidgetState.selected)
      ? (selectedBackground ?? appChipSelectedFill(colorScheme))
      : (background ?? appChipUnselectedFill(colorScheme));
  final pressed =
      platform != TargetPlatform.android &&
      states.contains(WidgetState.pressed);
  final hovered = states.contains(WidgetState.hovered);
  if (!pressed && !hovered) return base;
  return appSurfaceHighlight(
    colorScheme,
    base,
    pressed: pressed,
    hovered: hovered,
  );
});

class _AnimatedForegroundFeedback extends StatelessWidget {
  const _AnimatedForegroundFeedback({
    required this.scale,
    required this.opacity,
    required this.color,
    this.baseColor,
    required this.duration,
    required this.animateTint,
    required this.tintText,
    required this.child,
  });

  final double? scale;
  final double opacity;
  final Color? color;
  final Color? baseColor;
  final Duration duration;
  final bool animateTint;
  final bool tintText;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final effects = AppInteractionEffects.of(context);
    final targetColor = color;
    final effectiveColor = targetColor == null || opacity >= 1.0
        ? targetColor
        : targetColor.withValues(alpha: targetColor.a * opacity);
    final tintedChild = animateTint
        ? TweenAnimationBuilder<Color?>(
            tween: ColorTween(end: effectiveColor),
            duration: duration,
            curve: effects.iconTintCurve,
            child: child,
            builder: (context, resolvedColor, child) {
              if (resolvedColor == null) return child!;
              final iconWrapped = IconTheme.merge(
                data: IconThemeData(color: resolvedColor),
                child: child!,
              );
              return tintText
                  ? DefaultTextStyle.merge(
                      style: TextStyle(color: resolvedColor),
                      child: iconWrapped,
                    )
                  : iconWrapped;
            },
          )
        : child;

    final Widget content;
    if (animateTint || opacity >= 1.0) {
      content = tintedChild;
    } else {
      final resolvedBase = baseColor ?? IconTheme.of(context).color;
      final mergedColor =
          effectiveColor ??
          resolvedBase?.withValues(alpha: resolvedBase.a * opacity);
      if (mergedColor != null) {
        final iconWrapped = IconTheme.merge(
          data: IconThemeData(color: mergedColor),
          child: tintedChild,
        );
        content = tintText
            ? DefaultTextStyle.merge(
                style: TextStyle(color: mergedColor),
                child: iconWrapped,
              )
            : iconWrapped;
      } else {
        content = Opacity(opacity: opacity, child: tintedChild);
      }
    }
    final targetScale = scale;
    if (!effects.animateDecorativeScale || targetScale == null) return content;

    return TweenAnimationBuilder<double>(
      tween: Tween(end: targetScale),
      duration: duration,
      curve: targetScale == 1.0 ? kAppSpringBackCurve : Curves.easeOutCubic,
      child: content,
      // Paint the glyph directly so glass toolbars can composite it while scaled.
      builder: (context, value, child) =>
          Transform.scale(scale: value, transformHitTests: false, child: child),
    );
  }
}

class _ButtonIconFeedback extends StatelessWidget {
  const _ButtonIconFeedback({
    required this.pressed,
    required this.hovered,
    required this.enabled,
    this.backgroundColor,
    this.allowThemeHighlight = true,
    this.isTransportControl = false,
    required this.child,
  });

  final bool pressed;
  final bool hovered;
  final bool enabled;
  final Color? backgroundColor;
  final bool allowThemeHighlight;
  final bool isTransportControl;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final baseColor = IconTheme.of(context).color;
    final feedback = resolveAppButtonIconFeedback(
      context: context,
      pressed: pressed || _AppTouchState.isPressed(context),
      hovered: hovered,
      enabled: enabled,
      baseColor: baseColor,
      backgroundColor: backgroundColor,
      allowThemeHighlight: allowThemeHighlight,
      isTransportControl: isTransportControl,
    );
    return _AnimatedForegroundFeedback(
      scale: feedback.scale,
      opacity: feedback.opacity,
      color: feedback.color,
      duration: feedback.duration,
      animateTint: allowThemeHighlight && (isWindows || !isTransportControl),
      tintText: true,
      child: child,
    );
  }
}

class _TextButtonFeedback extends StatelessWidget {
  const _TextButtonFeedback({
    this.hoverOnAndroid = false,
    required this.pressed,
    required this.hovered,
    required this.enabled,
    this.scaleOnPress = false,
    this.backgroundColor,
    this.accentColor,
    required this.child,
  });

  final bool pressed;
  final bool hovered;
  final bool enabled;
  final bool scaleOnPress;
  final bool hoverOnAndroid;
  final Color? backgroundColor;
  final Color? accentColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final baseColor = DefaultTextStyle.of(context).style.color;
    final feedback = resolveAppTextButtonFeedback(
      context: context,
      hoverOnAndroid: hoverOnAndroid,
      pressed: pressed || _AppTouchState.isPressed(context),
      hovered: hovered,
      enabled: enabled,
      baseColor: baseColor,
      backgroundColor: backgroundColor,
      accentColor: accentColor,
      scaleOnPress: scaleOnPress,
    );
    return _AnimatedForegroundFeedback(
      scale: feedback.scale,
      opacity: feedback.opacity,
      color: feedback.color,
      baseColor: baseColor,
      duration: feedback.duration,
      animateTint: true,
      tintText: true,
      child: child,
    );
  }
}

class AppButtonText extends StatelessWidget {
  const AppButtonText({
    super.key,
    this.hoverOnAndroid = false,
    required this.states,
    required this.label,
    this.labelSpan,
    this.style,
    this.accentColor,
    this.maxLines,
    this.overflow,
  });

  final WidgetStatesController states;
  final bool hoverOnAndroid;
  final String label;
  final TextSpan? labelSpan;
  final TextStyle? style;
  final Color? accentColor;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<Set<WidgetState>>(
        valueListenable: states,
        builder: (context, value, _) => DefaultTextStyle.merge(
          style: style,
          child: _TextButtonFeedback(
            hoverOnAndroid: hoverOnAndroid,
            pressed: value.contains(WidgetState.pressed),
            hovered: value.contains(WidgetState.hovered),
            enabled: !value.contains(WidgetState.disabled),
            accentColor: accentColor,
            child: labelSpan == null
                ? Text(label, maxLines: maxLines, overflow: overflow)
                : Text.rich(
                    labelSpan!,
                    semanticsLabel: label,
                    maxLines: maxLines,
                    overflow: overflow,
                  ),
          ),
        ),
      );
}

/// An inline text action with the same feedback as a Material text button.
class AppTextLink extends StatefulWidget {
  const AppTextLink({
    super.key,
    required this.label,
    required this.onTap,
    this.onHover,
    this.mouseCursor,
    this.labelSpan,
    this.style,
    this.padding = EdgeInsets.zero,
    this.maxLines,
    this.overflow,
  });

  final String label;
  final TextSpan? labelSpan;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onHover;
  final MouseCursor? mouseCursor;
  final TextStyle? style;
  final EdgeInsetsGeometry padding;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  State<AppTextLink> createState() => _AppTextLinkState();
}

class _AppTextLinkState extends State<AppTextLink> {
  final _states = WidgetStatesController();
  bool _focused = false;

  void _setHoverOnly(bool hovered) {
    _states.update(WidgetState.hovered, hovered);
    widget.onHover?.call(hovered);
  }

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final visible = TickerMode.valuesOf(context).enabled;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final showFocusRing = isWindows && widget.onTap != null && _focused;
    final textChild = Padding(
      padding: widget.padding,
      child: AppButtonText(
        states: _states,
        label: widget.label,
        labelSpan: widget.labelSpan,
        style: widget.style,
        maxLines: widget.maxLines,
        overflow: widget.overflow,
      ),
    );
    if (widget.onTap == null && widget.onHover != null) {
      return MouseRegion(
        cursor: widget.mouseCursor ?? SystemMouseCursors.contextMenu,
        onEnter: (_) => _setHoverOnly(true),
        onExit: (_) => _setHoverOnly(false),
        child: textChild,
      );
    }
    final linkRadius = BorderRadius.circular(
      AppDesignTokens.of(context).radiusSmall,
    );
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: showFocusRing
          ? BoxDecoration(
              borderRadius: linkRadius,
              border: Border.all(color: colors.primary, width: 2),
            )
          : const BoxDecoration(),
      child: InkWell(
        mouseCursor: widget.mouseCursor ?? WidgetStateMouseCursor.clickable,
        onTap: widget.onTap,
        onHover: widget.onHover,
        onFocusChange: (focused) {
          if (_focused == focused) return;
          setState(() => _focused = focused);
        },
        statesController: _states,
        borderRadius: linkRadius,
        hoverColor: appHoverTint(colors),
        hoverDuration: !visible || reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 50),
        focusColor: isWindows ? Colors.transparent : null,
        splashColor: appPressedTint(colors),
        highlightColor: Colors.transparent,
        splashFactory: AppTapHighlightFactory.button,
        child: AppTouchFeedback(
          enabled: widget.onTap != null,
          child: textChild,
        ),
      ),
    );
  }
}

/// Publishes Android touch feedback inside controls whose gesture stays native.
class AppTouchFeedback extends StatelessWidget {
  const AppTouchFeedback({
    super.key,
    required this.enabled,
    required this.child,
  });

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.android) return child;
    return AppButtonPointerRegion(
      enabled: enabled,
      touchOnly: true,
      builder: (context, states) =>
          _AppTouchState(notifier: states, child: child),
    );
  }
}

class _AppTouchState extends InheritedNotifier<WidgetStatesController> {
  const _AppTouchState({required super.notifier, required super.child});

  static bool isPressed(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_AppTouchState>()
          ?.notifier
          ?.value
          .contains(WidgetState.pressed) ??
      false;
}

class AppButtonIcon extends StatelessWidget {
  const AppButtonIcon({
    super.key,
    required this.states,
    this.backgroundColor,
    this.allowThemeHighlight = true,
    required this.child,
  });

  final WidgetStatesController states;
  final Color? backgroundColor;
  final bool allowThemeHighlight;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<Set<WidgetState>>(
        valueListenable: states,
        child: child,
        builder: (context, value, child) => _ButtonIconFeedback(
          pressed: value.contains(WidgetState.pressed),
          hovered: value.contains(WidgetState.hovered),
          enabled: !value.contains(WidgetState.disabled),
          backgroundColor: backgroundColor,
          allowThemeHighlight: allowThemeHighlight,
          child: child!,
        ),
      );
}

/// Observes the trigger when its control does not expose a states controller.
class AppButtonPointerRegion extends StatefulWidget {
  const AppButtonPointerRegion({
    super.key,
    this.enabled = true,
    this.statesController,
    this.cursor = MouseCursor.defer,
    this.touchOnly = false,
    this.opaque = true,
    required this.builder,
  });

  final bool enabled;
  final WidgetStatesController? statesController;
  final MouseCursor cursor;
  final bool touchOnly;
  final bool opaque;
  final Widget Function(BuildContext, WidgetStatesController) builder;

  @override
  State<AppButtonPointerRegion> createState() => _AppButtonPointerRegionState();
}

/// Suppresses pointer ink and lets chips opt into Android's brief press fill.
Widget appNoPointerInkTheme({
  required BuildContext context,
  required Widget child,
  bool androidPressHighlight = false,
}) => Theme(
  data: Theme.of(context).copyWith(
    hoverColor: Colors.transparent,
    highlightColor: Colors.transparent,
    splashColor: appPressedTint(Theme.of(context).colorScheme),
    splashFactory:
        androidPressHighlight &&
            Theme.of(context).platform == TargetPlatform.android
        ? AppTapHighlightFactory.button
        : NoSplash.splashFactory,
  ),
  child: child,
);

class _AppButtonPointerRegionState extends State<AppButtonPointerRegion> {
  WidgetStatesController? _ownedStates;
  WidgetStatesController get _states =>
      widget.statesController ?? (_ownedStates ??= WidgetStatesController());
  int? _pointer;
  Offset? _touchOrigin;
  Timer? _minimumTouchFeedback;

  @override
  void initState() {
    super.initState();
    _states.update(WidgetState.disabled, !widget.enabled);
  }

  @override
  void didUpdateWidget(covariant AppButtonPointerRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    _states.update(WidgetState.disabled, !widget.enabled);
    if (!widget.enabled ||
        oldWidget.statesController != widget.statesController) {
      _clearPress();
      _states.update(WidgetState.hovered, false);
    }
  }

  @override
  void dispose() {
    _minimumTouchFeedback?.cancel();
    _ownedStates?.dispose();
    super.dispose();
  }

  void _clearPress() {
    _pointer = null;
    _touchOrigin = null;
    _minimumTouchFeedback?.cancel();
    _minimumTouchFeedback = null;
    _states.update(WidgetState.pressed, false);
  }

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
    final listener = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (!widget.enabled ||
            _pointer != null ||
            event.buttons != kPrimaryButton ||
            (widget.touchOnly && event.kind != PointerDeviceKind.touch)) {
          return;
        }
        _minimumTouchFeedback?.cancel();
        _minimumTouchFeedback = null;
        _pointer = event.pointer;
        if (android && event.kind == PointerDeviceKind.touch) {
          _touchOrigin = event.position;
          _minimumTouchFeedback = Timer(kAppQuickTapFeedback, () {
            _minimumTouchFeedback = null;
            if (_pointer == null) _clearPress();
          });
        }
        _states.update(WidgetState.pressed, true);
      },
      onPointerMove: (event) {
        if (_pointer != event.pointer) return;
        final size = context.size;
        final origin = _touchOrigin;
        if (size == null ||
            !(Offset.zero & size).contains(event.localPosition) ||
            (origin != null &&
                (event.position - origin).distance >
                    computeHitSlop(
                      event.kind,
                      MediaQuery.gestureSettingsOf(context),
                    ))) {
          _clearPress();
        }
      },
      onPointerUp: (event) {
        if (_pointer != event.pointer) return;
        _pointer = null;
        _touchOrigin = null;
        if (_minimumTouchFeedback == null) _clearPress();
      },
      onPointerCancel: (event) {
        if (_pointer == event.pointer) _clearPress();
      },
      child: widget.builder(context, _states),
    );
    if (widget.touchOnly) return listener;
    return MouseRegion(
      cursor: widget.enabled ? widget.cursor : MouseCursor.defer,
      opaque: widget.opaque,
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: widget.enabled
          ? (_) => _states.update(WidgetState.hovered, true)
          : null,
      onExit: (_) => _states.update(WidgetState.hovered, false),
      child: listener,
    );
  }
}

class AppSurfaceButtonShell extends StatelessWidget {
  const AppSurfaceButtonShell({
    super.key,
    required this.enabled,
    required this.builder,
  });

  final bool enabled;
  final Widget Function(
    BuildContext context,
    ({double scale, bool pressed, bool hovered, Duration duration}) feedback,
  )
  builder;

  @override
  Widget build(BuildContext context) => AppButtonPointerRegion(
    enabled: enabled,
    builder: (context, states) => ValueListenableBuilder<Set<WidgetState>>(
      valueListenable: states,
      builder: (context, value, _) {
        final feedback = resolveAppSurfaceButtonFeedback(
          context: context,
          pressed: value.contains(WidgetState.pressed),
          hovered: value.contains(WidgetState.hovered),
          enabled: enabled,
        );
        final button = builder(context, feedback);
        if (!AppInteractionEffects.of(context).animateDecorativeScale) {
          return button;
        }

        return TweenAnimationBuilder<double>(
          tween: Tween(end: feedback.scale),
          duration: feedback.duration,
          curve: feedback.scale == 1.0
              ? kAppSpringBackCurve
              : Curves.easeOutCubic,
          child: button,
          builder: (context, scale, child) => Transform.scale(
            scale: scale,
            transformHitTests: false,
            child: child,
          ),
        );
      },
    ),
  );
}

// Material owns focus, gestures, semantics and label layout for both kinds of
// buttons. Share its controller with the icon without scaling the label.
typedef AppLabelledButtonConstructor =
    ButtonStyleButton Function({
      Key? key,
      required VoidCallback? onPressed,
      bool autofocus,
      ButtonStyle? style,
      WidgetStatesController? statesController,
      Widget? icon,
      required Widget label,
    });

class AppLabelledButton extends StatelessWidget {
  const AppLabelledButton(
    this.button, {
    super.key,
    this.style,
    this.autofocus = false,
    required this.onPressed,
    required this.icon,
    required this.label,
  });

  final AppLabelledButtonConstructor button;
  final ButtonStyle? style;
  final bool autofocus;
  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    if (button == TextButton.icon) {
      return button(
        onPressed: onPressed,
        autofocus: autofocus,
        style: appTextButtonStyle(
          style: style,
          scaleOnPress: true,
        ),
        icon: icon,
        label: label,
      );
    }
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final defaultBg = switch (button) {
      _ when button == FilledButton.tonalIcon => cs.secondaryContainer,
      _ when button == ElevatedButton.icon => cs.surfaceContainerLow,
      _ when button == OutlinedButton.icon => Colors.transparent,
      _ => cs.primary,
    };
    final defaultFg = switch (button) {
      _ when button == FilledButton.tonalIcon => cs.onSecondaryContainer,
      _ when button == ElevatedButton.icon || button == OutlinedButton.icon =>
        cs.primary,
      _ => cs.onPrimary,
    };
    final surfaceStyle = appSurfaceButtonStyle(
      style: style,
      colorScheme: cs,
      platform: theme.platform,
      defaultBackgroundColor: defaultBg,
      animationDuration: _surfaceAnimationDuration(context),
    );
    return AppSurfaceButtonShell(
      enabled: onPressed != null,
      builder: (context, feedback) {
        var resolvedStyle = surfaceStyle;
        if (feedback.pressed || feedback.hovered) {
          const resting = <WidgetState>{};
          final background =
              style?.backgroundColor?.resolve(resting) ?? defaultBg;
          final foreground = appLabelledButtonHighlight(
            cs,
            foreground: style?.foregroundColor?.resolve(resting) ?? defaultFg,
            background: appSurfaceHighlight(
              cs,
              background,
              pressed: feedback.pressed,
              hovered: feedback.hovered,
            ),
          );
          final tint = WidgetStatePropertyAll(foreground);
          resolvedStyle = surfaceStyle.copyWith(
            foregroundColor: tint,
            iconColor: tint,
          );
        }
        return button(
          onPressed: onPressed,
          autofocus: autofocus,
          style: resolvedStyle,
          icon: icon,
          label: label,
        );
      },
    );
  }
}

class AppPlaybackTooltip extends StatelessWidget {
  const AppPlaybackTooltip({
    super.key,
    required this.message,
    required this.child,
    this.shortcut,
  });

  static const Duration windowsWaitDuration = Duration(milliseconds: 600);

  final String? message;
  final String? shortcut;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.windows) return child;
    final label = message;
    if (label == null || label.isEmpty) return child;
    final tooltipText = shortcut == null || shortcut!.isEmpty
        ? label
        : '$label ($shortcut)';
    return Semantics(
      label: label,
      child: Tooltip(
        message: tooltipText,
        waitDuration: windowsWaitDuration,
        excludeFromSemantics: true,
        child: TooltipVisibility(visible: false, child: child),
      ),
    );
  }
}

class AppOverlayIconButton extends StatelessWidget {
  const AppOverlayIconButton({
    super.key,
    this.buttonKey,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.buttonSize = AppPageHeaderMetrics.buttonSize,
    this.foregroundColor = Colors.white,
  });

  static const iconShadows = [
    Shadow(color: Color(0xA6000000), offset: Offset(0, 2), blurRadius: 5),
  ];

  final Key? buttonKey;
  final Widget icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double buttonSize;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final visible = TickerMode.valuesOf(context).enabled;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final size = Size.square(buttonSize);
    return IconButton(
      key: buttonKey,
      onPressed: onPressed,
      tooltip: tooltip,
      style: appIconButtonStyle(
        IconButton.styleFrom(
          fixedSize: size,
          minimumSize: size,
          maximumSize: size,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          iconSize: 22,
          shape: AppDesignTokens.of(context).iconButtonShapeFor(buttonSize),
        ).copyWith(
          animationDuration: !visible || reduceMotion
              ? Duration.zero
              : AppInteractionEffects.of(
                  context,
                ).buttonDuration(AppButtonFeedbackKind.icon, pressed: false),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return Colors.transparent;
            }
            if (states.contains(WidgetState.pressed)) {
              return Colors.black.withValues(alpha: 0.48);
            }
            if (isWindows && states.contains(WidgetState.hovered)) {
              return Colors.black.withValues(alpha: 0.32);
            }
            return Colors.transparent;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return colors.onSurface.withValues(alpha: 0.38);
            }
            return foregroundColor;
          }),
        ),
        null,
        false,
      ),
      icon: IconTheme.merge(
        data: const IconThemeData(shadows: iconShadows),
        child: icon,
      ),
    );
  }
}

class AppConnectionTestButton extends StatelessWidget {
  const AppConnectionTestButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.isTesting,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final bool isTesting;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IconButton.filled(
      tooltip: tooltip,
      onPressed: isTesting ? null : onPressed,
      style: appCompactIconButtonStyle(
        backgroundColor: cs.primary,
        foregroundColor: cs.onPrimary,
        tapTargetSize: Theme.of(context).platform == TargetPlatform.windows
            ? MaterialTapTargetSize.shrinkWrap
            : MaterialTapTargetSize.padded,
        allowThemeHighlight: false,
      ),
      icon: isTesting
          ? SizedBox.square(
              dimension: AppControlMetrics.buttonIconSize,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: cs.onPrimary,
              ),
            )
          : const Icon(Icons.network_check_rounded),
    );
  }
}

class AppPillButton extends StatelessWidget {
  const AppPillButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.autofocus = false,
  }) : _outlined = false;

  const AppPillButton.outlined({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.autofocus = false,
  }) : _outlined = true;

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final bool autofocus;
  final bool _outlined;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final feedbackStyle = appSurfaceButtonStyle(
      style: style,
      colorScheme: theme.colorScheme,
      platform: theme.platform,
      defaultBackgroundColor: _outlined
          ? Colors.transparent
          : theme.colorScheme.primary,
      animationDuration: _surfaceAnimationDuration(context),
    );
    return AppSurfaceButtonShell(
      enabled: onPressed != null,
      builder: (context, _) => _outlined
          ? OutlinedButton(
              onPressed: onPressed,
              autofocus: autofocus,
              style: feedbackStyle,
              child: child,
            )
          : FilledButton(
              onPressed: onPressed,
              autofocus: autofocus,
              style: feedbackStyle,
              child: child,
            ),
    );
  }
}

/// Marks a modal action bar whose primary/secondary buttons should use the
/// compact bottom-sheet drawer styling instead of full-width pills.
class AppModalActionStyleScope extends InheritedWidget {
  const AppModalActionStyleScope({
    super.key,
    this.compact = true,
    required super.child,
  });

  final bool compact;

  static bool isCompactOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<AppModalActionStyleScope>()
            ?.compact ??
        false;
  }

  @override
  bool updateShouldNotify(AppModalActionStyleScope oldWidget) =>
      compact != oldWidget.compact;
}

Widget _buildButtonSpinner(Color color, {double size = AppControlMetrics.buttonIconSize}) =>
    SizedBox.square(
      dimension: size,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    );

Size _actionPillMinSize(bool fullWidth) => fullWidth
    ? const Size.fromHeight(AppControlMetrics.expandedButtonHeight)
    : const Size(
        AppControlMetrics.buttonMinWidth,
        AppControlMetrics.buttonHeight,
      );

EdgeInsetsGeometry _actionPillPadding(bool fullWidth) => fullWidth
    ? AppControlMetrics.expandedPillPadding
    : AppControlMetrics.pillPadding;

class AppPrimaryButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;
  final bool isLoading;
  final bool isDestructive;
  final bool autofocus;
  final bool expanded;
  final Color? backgroundColor;

  const AppPrimaryButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.isLoading = false,
    this.isDestructive = false,
    this.autofocus = false,
    this.expanded = true,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final compact = AppModalActionStyleScope.isCompactOf(context);

    final fill =
        backgroundColor ??
        (isDestructive ? colorScheme.error : colorScheme.primary);
    final foregroundColor = backgroundColor != null
        ? appReadableOnColor(fill)
        : isDestructive
        ? colorScheme.onError
        : colorScheme.onPrimary;

    final isWindows = theme.platform == TargetPlatform.windows;
    final fullWidth = expanded && !compact;
    final style = FilledButton.styleFrom(
      foregroundColor: foregroundColor,
      backgroundColor: fill,
      disabledBackgroundColor: isLoading ? fill.withValues(alpha: 0.72) : null,
      disabledForegroundColor: isLoading ? foregroundColor : null,
      minimumSize: _actionPillMinSize(fullWidth),
      padding: _actionPillPadding(fullWidth),
      iconSize: AppControlMetrics.buttonIconSize,
      tapTargetSize: AppControlMetrics.compactTapTargetSize(theme.platform),
      shape: AppDesignTokens.of(context).buttonShape,
      textStyle: theme.textTheme.labelLarge?.copyWith(
        fontWeight: isWindows ? FontWeight.w600 : FontWeight.bold,
      ),
    );

    if (isLoading) {
      return FilledButton.icon(
        iconAlignment: IconAlignment.end,
        onPressed: null,
        style: appButtonStyle(style),
        icon: _buildButtonSpinner(foregroundColor),
        label: Text(label),
      );
    }
    if (icon != null) {
      return AppLabelledButton(
        FilledButton.icon,
        onPressed: onPressed,
        autofocus: autofocus,
        style: style,
        icon: Icon(icon, size: AppControlMetrics.buttonIconSize),
        label: Text(label),
      );
    }
    return AppPillButton(
      onPressed: onPressed,
      autofocus: autofocus,
      style: style,
      child: Text(label),
    );
  }
}

class AppSecondaryButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;
  final bool isDestructive;
  final bool isLoading;
  final bool autofocus;
  final bool expanded;

  const AppSecondaryButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.isDestructive = false,
    this.isLoading = false,
    this.autofocus = false,
    this.expanded = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final compact = AppModalActionStyleScope.isCompactOf(context);
    final foregroundColor = isDestructive
        ? colorScheme.error
        : colorScheme.primary;
    final isWindows = theme.platform == TargetPlatform.windows;

    if (compact) {
      final compactStyle = appTextButtonStyle(
        style: TextButton.styleFrom(
          foregroundColor: foregroundColor,
          minimumSize: Size(expanded ? 56 : 0, AppControlMetrics.buttonHeight),
          padding: AppControlMetrics.textButtonPadding,
          tapTargetSize: isWindows ? MaterialTapTargetSize.shrinkWrap : null,
          shape: AppDesignTokens.of(context).buttonShape,
          textStyle: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      if (isLoading) {
        return TextButton.icon(
          iconAlignment: IconAlignment.end,
          onPressed: null,
          autofocus: autofocus,
          style: compactStyle,
          icon: _buildButtonSpinner(
            foregroundColor.withValues(alpha: 0.5),
            size: 16,
          ),
          label: Text(label),
        );
      }
      if (icon != null) {
        return TextButton.icon(
          onPressed: onPressed,
          autofocus: autofocus,
          style: compactStyle,
          icon: Icon(icon, size: AppControlMetrics.buttonIconSize),
          label: Text(label),
        );
      }
      return TextButton(
        onPressed: onPressed,
        autofocus: autofocus,
        style: compactStyle,
        child: Text(label),
      );
    }

    final style = OutlinedButton.styleFrom(
      foregroundColor: foregroundColor,
      minimumSize: _actionPillMinSize(expanded),
      padding: _actionPillPadding(expanded),
      iconSize: AppControlMetrics.buttonIconSize,
      tapTargetSize: AppControlMetrics.compactTapTargetSize(theme.platform),
      side: BorderSide(
        color: isDestructive
            ? colorScheme.error.withValues(alpha: 0.5)
            : colorScheme.outlineVariant,
      ),
      shape: AppDesignTokens.of(context).buttonShape,
      textStyle: theme.textTheme.labelLarge?.copyWith(
        fontWeight: isWindows ? FontWeight.w600 : FontWeight.bold,
      ),
    );

    if (isLoading) {
      return OutlinedButton.icon(
        iconAlignment: IconAlignment.end,
        onPressed: null,
        autofocus: autofocus,
        style: appButtonStyle(style),
        icon: _buildButtonSpinner(foregroundColor.withValues(alpha: 0.5)),
        label: Text(label),
      );
    }
    if (icon != null) {
      return AppLabelledButton(
        OutlinedButton.icon,
        onPressed: onPressed,
        autofocus: autofocus,
        style: style,
        icon: Icon(icon, size: AppControlMetrics.buttonIconSize),
        label: Text(label),
      );
    }
    return AppPillButton.outlined(
      onPressed: onPressed,
      autofocus: autofocus,
      style: style,
      child: Text(label),
    );
  }
}
