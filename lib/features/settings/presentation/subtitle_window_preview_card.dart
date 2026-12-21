import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/subtitle_window_visual.dart';
import '../../../app/state/subtitle_settings_provider.dart';

class SubtitleWindowPreviewCard extends StatelessWidget {
  const SubtitleWindowPreviewCard({
    super.key,
    this.settings,
    required this.height,
    this.maxHeight,
    required this.title,
    required this.sampleText,
    this.animateChanges,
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardRadius = BorderRadius.circular(
      AppDesignTokens.of(context).radiusOverlay,
    );

    return RepaintBoundary(
      child: ConstrainedBox(
        key: const ValueKey<String>('subtitle_window_preview_card'),
        constraints: BoxConstraints(
          minHeight: height,
          maxHeight: maxHeight ?? double.infinity,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: cardRadius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [cs.surfaceContainerLow, cs.surfaceContainer],
            ),
            border: Border.all(
              color: appOverlayBorderColor(cs, AppDesignTokens.of(context)),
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
                    color: cs.primary.withValues(alpha: isDark ? 0.24 : 0.14),
                  ),
                ),
                Positioned(
                  right: -22,
                  bottom: -34,
                  child: _PreviewOrb(
                    size: 148,
                    color: cs.secondary.withValues(alpha: isDark ? 0.18 : 0.12),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight:
                              Theme.of(context).platform ==
                                  TargetPlatform.windows
                              ? FontWeight.w600
                              : FontWeight.w900,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Flexible(
                        child: Center(
                          heightFactor: 1,
                          child: RepaintBoundary(
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                Widget buildVisual(
                                  SubtitleSettingsState activeSettings,
                                  bool animate,
                                ) {
                                  final horizontalChrome =
                                      40.0 + activeSettings.borderDepth * 8.0;
                                  final availableTextWidth =
                                      (constraints.maxWidth - horizontalChrome)
                                          .clamp(0.0, 480.0);
                                  final visual = SubtitleWindowVisual(
                                    settings: activeSettings,
                                    text: sampleText,
                                    maxTextWidth: availableTextWidth,
                                    animateChanges: animate,
                                    fallbackBackgroundColor: Colors.black,
                                  );
                                  if (maxHeight == null) return visual;
                                  return FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: visual,
                                  );
                                }

                                final providedSettings = settings;
                                if (providedSettings != null) {
                                  return buildVisual(
                                    providedSettings,
                                    animateChanges ?? true,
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
                                      animateChanges ??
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
