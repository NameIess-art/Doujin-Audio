import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/app_slider_themes.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/widgets/unified_dropdown.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/subtitle_window_visual.dart';
import '../../../app/state/subtitle_settings_provider.dart';

import 'subtitle_window_preview_card.dart';
import 'subtitle_rgb_controls.dart';

class SubtitleWindowSettingsSheet extends ConsumerStatefulWidget {
  const SubtitleWindowSettingsSheet({super.key});

  @override
  ConsumerState<SubtitleWindowSettingsSheet> createState() =>
      _SubtitleWindowSettingsSheetState();
}

class _SubtitleWindowSettingsSheetState
    extends ConsumerState<SubtitleWindowSettingsSheet>
    with WidgetsBindingObserver {
  late final SubtitleSettingsNotifier _notifier;

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(subtitleSettingsProvider.notifier);
    WidgetsBinding.instance.addObserver(this);
  }

  void _endAppearanceEdit() => unawaited(_notifier.endAppearanceEdit());

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _endAppearanceEdit();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _endAppearanceEdit();
    super.dispose();
  }

  static List<String> _fontFamiliesFor(TargetPlatform platform) {
    if (platform == TargetPlatform.windows) {
      return const <String>[
        '',
        'sans-serif',
        'serif',
        'monospace',
        'SimSun',
        'KaiTi',
        'SimHei',
      ];
    }
    return const <String>['', 'sans-serif', 'serif', 'monospace'];
  }

  static String _fontFamilyLabel(AppLanguageProvider i18n, String family) {
    return switch (family) {
      '' => i18n.tr('system_default'),
      'sans-serif' => i18n.tr('subtitle_font_sans_serif'),
      'serif' => i18n.tr('subtitle_font_serif'),
      'monospace' => i18n.tr('subtitle_font_monospace'),
      'SimSun' => i18n.tr('subtitle_font_simsun'),
      'KaiTi' => i18n.tr('subtitle_font_kaiti'),
      'SimHei' => i18n.tr('subtitle_font_simhei'),
      _ => family,
    };
  }

  void _resetAllAppearance() {
    _notifier.beginAppearanceEdit();
    _notifier.setFontFamily('');
    _notifier.setFontSize(16);
    _notifier.setFontColor(null);
    _notifier.setBackgroundOpacity(0.2);
    _notifier.setBackgroundColor(null);
    _notifier.setBorderDepth(0.5);
    _endAppearanceEdit();
  }

  static const double _previewHeight = 136;
  static const double _previewSideInset = 20;
  static const double _previewBottomGap = 16;

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final platform = theme.platform;
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final labelStyle = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.w600,
    );

    final notifier = _notifier;
    Widget buildPreviewCard({double? maxHeight}) => SubtitleWindowPreviewCard(
      height: _previewHeight,
      maxHeight: maxHeight,
      title: i18n.tr('subtitle_window_preview'),
      lightTooltip: i18n.tr('theme_light'),
      darkTooltip: i18n.tr('theme_dark'),
      sampleText: i18n.tr('subtitle_preview_sample'),
    );
    final tokens = AppDesignTokens.of(context);
    Widget section(List<Widget> children) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(tokens.radiusCard),
        border: Border.all(color: appOverlayBorderColor(cs, tokens)),
      ),
      child: SliderTheme(
        data: appCompactSliderTheme(context),
        child: Column(children: children),
      ),
    );
    final controls = <Widget>[
      Consumer(
        builder: (context, ref, _) {
          final saveFailed = ref.watch(
            subtitleSettingsProvider.select((s) => s.appearanceSaveFailed),
          );
          if (!saveFailed) return const SizedBox.shrink();
          return AppOperationFeedback(
            message: i18n.tr('operation_failed_retry'),
            actionLabel: i18n.tr('retry'),
            onAction: () => unawaited(notifier.flushAppearancePersistence()),
          );
        },
      ),
      section([
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
          child: Consumer(
            builder: (context, ref, _) {
              final fontFamilies = _fontFamiliesFor(platform);
              final fontFamily = ref.watch(
                subtitleSettingsProvider.select((s) => s.fontFamily),
              );
              final selectedFamily = fontFamilies.contains(fontFamily)
                  ? fontFamily
                  : '';
              return UnifiedDropdownButtonFormField<String>(
                key: ValueKey(selectedFamily),
                initialValue: selectedFamily,
                expandWidth: true,
                blurBackground: false,
                decoration: InputDecoration(
                  labelText: i18n.tr('font_setting'),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                items: [
                  for (final family in fontFamilies)
                    DropdownMenuItem(
                      value: family,
                      child: Text(
                        _fontFamilyLabel(i18n, family),
                        style: TextStyle(
                          fontFamily: resolveSubtitleFontFamily(
                            family,
                            platform: platform,
                          ),
                        ),
                      ),
                    ),
                ],
                onChanged: (family) {
                  if (family != null) {
                    notifier.setFontFamily(family);
                  }
                },
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          child: Consumer(
            builder: (context, ref, _) {
              final fontSize = ref.watch(
                subtitleSettingsProvider.select((s) => s.fontSize),
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(i18n.tr('font_size'), style: labelStyle),
                      ),
                      Text(
                        '${fontSize.toStringAsFixed(0)} px',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: cs.onSurfaceVariant,
                          fontWeight: platform == TargetPlatform.windows
                              ? FontWeight.w600
                              : FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: fontSize,
                    min: 12,
                    max: 32,
                    divisions: 20,
                    onChangeStart: (_) => notifier.beginAppearanceEdit(),
                    onChanged: (v) => notifier.setFontSize(v),
                    onChangeEnd: (_) => _endAppearanceEdit(),
                  ),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 12),
          child: Consumer(
            builder: (context, ref, _) {
              final currentFontColor = ref.watch(
                subtitleSettingsProvider.select((s) => s.fontColor),
              );
              return SubtitleRgbControls(
                label: i18n.tr('font_color'),
                resetTooltip: i18n.tr('reset_to_default'),
                currentColor: currentFontColor,
                defaultColor: const Color(0xFFFFFFFF),
                cs: cs,
                labelStyle: labelStyle,
                onChanged: (c) => notifier.setFontColor(c),
                onChangeStart: notifier.beginAppearanceEdit,
                onChangeEnd: _endAppearanceEdit,
                onReset: () => notifier.setFontColor(null),
              );
            },
          ),
        ),
      ]),
      const SizedBox(height: 12),
      section([
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
          child: Consumer(
            builder: (context, ref, _) {
              final backgroundOpacity = ref.watch(
                subtitleSettingsProvider.select((s) => s.backgroundOpacity),
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          i18n.tr('background_transparency'),
                          style: labelStyle,
                        ),
                      ),
                      Text(
                        '${((1.0 - backgroundOpacity) * 100).toStringAsFixed(0)}%',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: cs.onSurfaceVariant,
                          fontWeight: platform == TargetPlatform.windows
                              ? FontWeight.w600
                              : FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: 1.0 - backgroundOpacity,
                    divisions: 100,
                    onChangeStart: (_) => notifier.beginAppearanceEdit(),
                    onChanged: (v) => notifier.setBackgroundOpacity(1.0 - v),
                    onChangeEnd: (_) => _endAppearanceEdit(),
                  ),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
          child: Consumer(
            builder: (context, ref, _) {
              final currentBgColor = ref.watch(
                subtitleSettingsProvider.select((s) => s.backgroundColor),
              );
              return SubtitleRgbControls(
                label: i18n.tr('background_color'),
                resetTooltip: i18n.tr('reset_to_default'),
                currentColor: currentBgColor,
                defaultColor: const Color(0xFF000000),
                cs: cs,
                labelStyle: labelStyle,
                onChanged: (c) => notifier.setBackgroundColor(c),
                onChangeStart: notifier.beginAppearanceEdit,
                onChangeEnd: _endAppearanceEdit,
                onReset: () => notifier.setBackgroundColor(null),
              );
            },
          ),
        ),
      ]),
      const SizedBox(height: 12),
      section([
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 12),
          child: Consumer(
            builder: (context, ref, _) {
              final borderDepth = ref.watch(
                subtitleSettingsProvider.select((s) => s.borderDepth),
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(i18n.tr('border_depth'), style: labelStyle),
                      ),
                      Text(
                        '${(borderDepth * 100).toStringAsFixed(0)}%',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: cs.onSurfaceVariant,
                          fontWeight: platform == TargetPlatform.windows
                              ? FontWeight.w600
                              : FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: borderDepth,
                    divisions: 100,
                    onChangeStart: (_) => notifier.beginAppearanceEdit(),
                    onChanged: (v) => notifier.setBorderDepth(v),
                    onChangeEnd: (_) => _endAppearanceEdit(),
                  ),
                ],
              );
            },
          ),
        ),
      ]),
    ];
    final panel = LayoutBuilder(
      builder: (context, constraints) {
        final pinPreview =
            !constraints.hasBoundedHeight || constraints.maxHeight >= 480;
        if (!pinPreview) {
          if (constraints.maxWidth >= 560 &&
              constraints.maxHeight >= _previewHeight + 20) {
            final sidePreviewMaxHeight = (constraints.maxHeight - 20).clamp(
              _previewHeight,
              double.infinity,
            );
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                _previewSideInset,
                0,
                _previewSideInset,
                20,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 220,
                    child: buildPreviewCard(maxHeight: sidePreviewMaxHeight),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: controls,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                buildPreviewCard(),
                const SizedBox(height: _previewBottomGap),
                ...controls,
              ],
            ),
          );
        }
        final pinnedPreviewMaxHeight = constraints.hasBoundedHeight
            ? (constraints.maxHeight * 0.44).clamp(
                _previewHeight,
                double.infinity,
              )
            : null;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                _previewSideInset,
                0,
                _previewSideInset,
                16,
              ),
              child: buildPreviewCard(maxHeight: pinnedPreviewMaxHeight),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: controls,
                ),
              ),
            ),
          ],
        );
      },
    );
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: AppBottomSheet.headerPadding,
            child: AppBottomSheetHeader(
              icon: Icons.subtitles_rounded,
              title: i18n.tr('subtitle_window_settings'),
              trailing: Consumer(
                builder: (context, ref, _) {
                  final hasCustomStyle = ref.watch(
                    subtitleSettingsProvider.select(
                      (s) =>
                          s.fontFamily.isNotEmpty ||
                          s.fontSize != 16 ||
                          s.fontColor != null ||
                          (s.backgroundOpacity - 0.2).abs() > 0.001 ||
                          s.backgroundColor != null ||
                          (s.borderDepth - 0.5).abs() > 0.001,
                    ),
                  );
                  return AppLabelledButton(
                    TextButton.icon,
                    key: const ValueKey('subtitle_reset_all_button'),
                    onPressed: hasCustomStyle ? _resetAllAppearance : null,
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    label: Text(i18n.tr('subtitle_reset')),
                  );
                },
              ),
            ),
          ),
          Flexible(child: panel.withWindowsSmoothScroll()),
        ],
      ),
    );
  }
}
