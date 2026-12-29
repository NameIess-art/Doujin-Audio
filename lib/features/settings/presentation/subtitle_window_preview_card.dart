import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_en.dart';
import '../../../app/localization/app_language_ja.dart';
import '../../../app/localization/app_language_zh.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/theme_provider.dart';
import '../../../core/platform/app_platform.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/subtitle_window_visual.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../app/state/subtitle_settings_provider.dart';
import '../../player/presentation/playback_providers.dart';

class SubtitleWindowPreviewCard extends StatefulWidget {
  const SubtitleWindowPreviewCard({
    super.key,
    this.settings,
    required this.height,
    this.maxHeight,
    required this.title,
    required this.sampleText,
    this.animateChanges,
    this.lightTooltip,
    this.darkTooltip,
    this.compact = false,
  });

  /// Optional static settings snapshot; when null, watches
  /// [subtitleSettingsProvider] inside the inner preview boundary so slider
  /// drags never repaint the outer shadow, gradient, clip, or decorative orbs.
  final SubtitleSettingsState? settings;
  final double height;
  final double? maxHeight;
  final String title;
  final String sampleText;
  final bool? animateChanges;
  final String? lightTooltip;
  final String? darkTooltip;
  final bool compact;

  @override
  State<SubtitleWindowPreviewCard> createState() =>
      _SubtitleWindowPreviewCardState();
}

class _SubtitleWindowPreviewCardState extends State<SubtitleWindowPreviewCard> {
  bool? _dark;
  double? _windowsOverlayWidth;
  StreamSubscription<double>? _windowsWidthSubscription;
  bool _windowsWidthSyncStarted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.settings == null &&
        !_windowsWidthSyncStarted &&
        AppPlatform.isWindows &&
        Theme.of(context).platform == TargetPlatform.windows) {
      _windowsWidthSyncStarted = true;
      final overlay = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(subtitleOverlayControllerProvider);
      _windowsWidthSubscription = overlay.windowsOverlayWidthChanges
          .listen((width) {
            if (!mounted || width == _windowsOverlayWidth) return;
            setState(() => _windowsOverlayWidth = width);
          });
      unawaited(
        overlay.getWindowsOverlayWidth().then((width) {
          if (!mounted || width == null || width == _windowsOverlayWidth) {
            return;
          }
          setState(() => _windowsOverlayWidth = width);
        }),
      );
    }
  }

  @override
  void dispose() {
    unawaited(_windowsWidthSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isDark = _dark ?? cs.brightness == Brightness.dark;
    final previewColors = isDark == (cs.brightness == Brightness.dark)
        ? cs
        : buildAppColorScheme(
            seedColor: cs.primary,
            brightness: isDark ? Brightness.dark : Brightness.light,
            pureBlack: tokens.pureBlack,
            highContrast: tokens.highContrast,
          );
    final cardRadius = BorderRadius.circular(tokens.radiusOverlay);

    return RepaintBoundary(
      child: ConstrainedBox(
        key: const ValueKey<String>('subtitle_window_preview_card'),
        constraints: BoxConstraints(
          minHeight: widget.height,
          maxHeight: widget.maxHeight ?? double.infinity,
        ),
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : tokens.motionFast,
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            borderRadius: cardRadius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                previewColors.surfaceContainerLow,
                previewColors.surfaceContainerHighest,
              ],
            ),
            border: Border.all(
              color: appOverlayBorderColor(previewColors, tokens),
            ),
            boxShadow: [
              BoxShadow(
                color: cs.shadow.withValues(alpha: isDark ? 0.26 : 0.12),
                blurRadius: 26,
                spreadRadius: -10,
                offset: const Offset(0, 16),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: cardRadius,
            child: Stack(
              children: [
                Positioned(
                  left: -18,
                  top: -24,
                  child: _PreviewOrb(
                    size: 132,
                    color: previewColors.primary.withValues(
                      alpha: isDark ? 0.24 : 0.14,
                    ),
                  ),
                ),
                Positioned(
                  right: -22,
                  bottom: -34,
                  child: _PreviewOrb(
                    size: 148,
                    color: previewColors.secondary.withValues(
                      alpha: isDark ? 0.18 : 0.12,
                    ),
                  ),
                ),
                Padding(
                  padding: widget.compact
                      ? const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: AppSpacing.xs,
                        )
                      : AppControlMetrics.cardContentPadding,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!widget.compact) ...[
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(
                                      fontWeight:
                                          Theme.of(context).platform ==
                                              TargetPlatform.windows
                                          ? FontWeight.w600
                                          : FontWeight.w900,
                                      color: previewColors.onSurface,
                                    ),
                              ),
                            ),
                            IconButton(
                              style: appCompactIconButtonStyle(
                                size: AppControlMetrics.compactIconButtonSize,
                                foregroundColor: previewColors.onSurface,
                              ),
                              tooltip: isDark
                                  ? widget.lightTooltip
                                  : widget.darkTooltip,
                              onPressed: () => setState(() => _dark = !isDark),
                              icon: AnimatedSwitcher(
                                duration:
                                    MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : tokens.motionFast,
                                child: Icon(
                                  isDark
                                      ? Icons.light_mode_rounded
                                      : Icons.dark_mode_rounded,
                                  key: ValueKey<bool>(isDark),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.tight),
                      ],
                      Flexible(
                        child: Center(
                          heightFactor: 1,
                          child: RepaintBoundary(
                            child: Builder(
                              builder: (context) {
                                final windowWidth =
                                    Theme.of(context).platform ==
                                        TargetPlatform.windows
                                    ? (_windowsOverlayWidth ?? 600.0).clamp(
                                        160.0,
                                        double.infinity,
                                      )
                                    : (MediaQuery.sizeOf(context).width -
                                              MediaQuery.viewPaddingOf(
                                                context,
                                              ).horizontal -
                                              32.0)
                                          .clamp(160.0, double.infinity);
                                Widget buildVisual(
                                  SubtitleSettingsState activeSettings,
                                  bool animate,
                                ) {
                                  final horizontalChrome =
                                      40.0 + activeSettings.borderDepth * 8.0;
                                  final windows = Theme.of(context).platform ==
                                      TargetPlatform.windows;
                                  final visual = SubtitleWindowVisual(
                                    settings: activeSettings,
                                    text: widget.sampleText,
                                    maxTextWidth: windowWidth - horizontalChrome,
                                    fixedWidth: windows ? windowWidth : null,
                                    enforceWindowsBaselineHeight: windows,
                                    animateChanges: animate,
                                  );
                                  final backdrop = Color.lerp(
                                    previewColors.surfaceContainerLow,
                                    previewColors.surfaceContainerHighest,
                                    0.5,
                                  )!;
                                  final background = Color.alphaBlend(
                                    visual.effectiveBackgroundColor,
                                    backdrop,
                                  );
                                  final contrast = appColorContrastRatio(
                                    Color.alphaBlend(
                                      visual.effectiveTextColor,
                                      background,
                                    ),
                                    background,
                                  );
                                  final fitted = FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: visual,
                                  );
                                  final content = widget.maxHeight == null
                                      ? fitted
                                      : SingleChildScrollView(
                                          primary: windows ? null : false,
                                          child: fitted,
                                        ).withWindowsSmoothScroll();
                                  if (contrast >= 3.0) return content;
                                  final language = Localizations.localeOf(
                                    context,
                                  ).languageCode;
                                  final labels = switch (language) {
                                    'zh' => appLanguageZh,
                                    'ja' => appLanguageJa,
                                    _ => appLanguageEn,
                                  };
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(child: content),
                                      const SizedBox(width: 4),
                                      Tooltip(
                                        message: labels['subtitle_low_contrast']!,
                                        child: Icon(
                                          Icons.warning_amber_rounded,
                                          size: 16,
                                          color: previewColors.error,
                                        ),
                                      ),
                                    ],
                                  );
                                }

                                final providedSettings = widget.settings;
                                if (providedSettings != null) {
                                  return buildVisual(
                                    providedSettings,
                                    widget.animateChanges ?? true,
                                  );
                                }
                                return Consumer(
                                  builder: (context, ref, _) {
                                    final liveSettings = ref.watch(
                                      subtitleSettingsProvider,
                                    );
                                    final notifier = ref.read(
                                      subtitleSettingsProvider.notifier,
                                    );
                                    return buildVisual(
                                      liveSettings,
                                      widget.animateChanges ??
                                          !notifier.isEditingAppearance,
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewOrb extends StatelessWidget {
  const _PreviewOrb({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color,
              color.withValues(alpha: color.a * 0.25),
              color.withValues(alpha: 0),
            ],
            stops: const [0, 0.42, 1],
          ),
        ),
      ),
    );
  }
}
