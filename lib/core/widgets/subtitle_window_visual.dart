import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/color_contrast.dart';

final RegExp _kanaPattern = RegExp(r'[\u3040-\u30FF\u31F0-\u31FF\uFF66-\uFF9F]');

/// Maps persisted subtitle font family tokens to the concrete typeface used by
/// each platform's floating subtitle window so live preview matches native rendering.
String? resolveSubtitleFontFamily(
  String family, {
  required TargetPlatform platform,
  String? languageCode,
  String? text,
}) {
  if (platform == TargetPlatform.windows) {
    final normalizedLanguage = languageCode?.toLowerCase() ?? '';
    return switch (family) {
      '' || 'sans-serif' => switch (normalizedLanguage) {
        'ja' => 'Yu Gothic UI',
        'zh' => 'Microsoft YaHei UI',
        _ => (text != null && _kanaPattern.hasMatch(text))
            ? 'Yu Gothic UI'
            : 'Segoe UI',
      },
      'serif' => 'Times New Roman',
      'monospace' => 'Consolas',
      _ => family,
    };
  }
  if (family.isEmpty) return null;
  return family;
}

Color subtitleWindowBorderColor(Color background) =>
    appReadableOnColor(background).withAlpha(0x40);

abstract interface class SubtitleWindowVisualStyle {
  String get fontFamily;
  Color? get fontColor;
  double get backgroundOpacity;
  Color? get backgroundColor;
  double get borderDepth;
  double get fontSize;
}

class SubtitleWindowVisual extends StatelessWidget {
  const SubtitleWindowVisual({
    super.key,
    required this.settings,
    required this.text,
    required this.maxTextWidth,
    this.animateChanges = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
    this.fallbackBackgroundColor,
    this.fixedWidth,
    this.sourceLabel,
    this.enforceWindowsBaselineHeight = false,
  });

  final SubtitleWindowVisualStyle settings;
  final String text;
  final double maxTextWidth;
  final bool animateChanges;
  final EdgeInsetsGeometry padding;
  final Color? fallbackBackgroundColor;
  Color get effectiveTextColor => settings.fontColor ?? Colors.white;
  Color get effectiveBackgroundColor =>
      (settings.backgroundColor ?? fallbackBackgroundColor ?? Colors.black)
          .withValues(alpha: settings.backgroundOpacity);

  final double? fixedWidth;
  final String? sourceLabel;
  final bool enforceWindowsBaselineHeight;

  @override
  Widget build(BuildContext context) {
    final backgroundColor = effectiveBackgroundColor;
    final textScaler = Theme.of(context).platform == TargetPlatform.windows
        ? TextScaler.noScaling
        : null;
    final source = sourceLabel?.trim();

    final borderWidth = settings.borderDepth > 0
        ? settings.borderDepth * 4
        : 0.0;

    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final animDuration = animateChanges && !reducedMotion
        ? AppDesignTokens.of(context).motionFast
        : Duration.zero;

    final baselineHeight = enforceWindowsBaselineHeight
        ? math.max(
            44.0,
            settings.fontSize * 1.4 + padding.vertical + 2 * borderWidth,
          )
        : 0.0;
    return AnimatedContainer(
      key: const ValueKey<String>('subtitle_window_visual_surface'),
      duration: animDuration,
      curve: Curves.easeOutCubic,
      width: fixedWidth,
      constraints: BoxConstraints(minHeight: baselineHeight),
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(
          (settings.fontSize * 0.9).clamp(0.0, 24.0),
        ),
        border: borderWidth > 0
            ? Border.all(
                color: subtitleWindowBorderColor(backgroundColor),
                width: borderWidth,
              )
            : null,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxTextWidth),
        child: AnimatedDefaultTextStyle(
          duration: animDuration,
          curve: Curves.easeOutCubic,
          style: TextStyle(
            inherit: false,
            color: effectiveTextColor,
            fontWeight: FontWeight.normal,
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: settings.fontSize,
            fontFamily: resolveSubtitleFontFamily(
              settings.fontFamily,
              platform: Theme.of(context).platform,
              languageCode: Localizations.maybeLocaleOf(context)?.languageCode,
              text: text,
            ),
            fontFamilyFallback: Theme.of(
              context,
            ).textTheme.bodyMedium?.fontFamilyFallback,
            shadows: const [
              Shadow(
                color: Color(0x80000000),
                blurRadius: 4,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: source == null || source.isEmpty
              ? Align(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    textScaler: textScaler,
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        source,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textScaler: textScaler,
                        style: TextStyle(
                          fontSize: settings.fontSize * 0.72,
                          color: effectiveTextColor.withValues(
                            alpha: effectiveTextColor.a * 0.75,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      text,
                      textAlign: TextAlign.center,
                      textScaler: textScaler,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
