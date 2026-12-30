import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_slider_themes.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';

import 'settings_preview_panel.dart';

String appearanceShapeSummaryLabel(
  AppLanguageProvider i18n,
  AppShapeSettings settings,
) {
  if (settings == AppShapeSettings.defaults) {
    return i18n.tr('appearance_shape_preset_capsule');
  }
  if (settings == AppShapeSettings.classicSoft) {
    return i18n.tr('appearance_shape_preset_classic_soft');
  }
  if (settings == AppShapeSettings.classicCrisp) {
    return i18n.tr('appearance_shape_preset_classic_crisp');
  }
  return i18n.tr('appearance_shape_custom');
}

class AppearanceShapeSettingsSheet extends ConsumerWidget {
  const AppearanceShapeSettingsSheet({super.key});

  static Future<void> show(BuildContext context) => AppBottomSheet.show<void>(
    context: context,
    builder: (_) => const AppearanceShapeSettingsSheet(),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    // Watch ThemeProvider directly because AppBottomSheet captures a static
    // Theme snapshot via InheritedTheme.capture when opened from SettingsTab.
    final themeProvider = ref.watch(themeProviderInstanceProvider);
    final shapeSettings = themeProvider.shapeSettings;
    final platform = Theme.of(context).platform;
    final theme = themeProvider.themeFor(
      MediaQuery.platformBrightnessOf(context),
      highContrast: MediaQuery.highContrastOf(context),
      locale: Localizations.maybeLocaleOf(context),
      platform: platform,
    );
    final cs = theme.colorScheme;
    final tokens = theme.extension<AppDesignTokens>() ?? AppDesignTokens.of(context);
    final isWindows = platform == TargetPlatform.windows;
    final sectionTitleStyle = theme.textTheme.labelMedium?.copyWith(
      color: cs.primary,
      fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
    );
    final labelStyle = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: isWindows ? FontWeight.w500 : FontWeight.w600,
    );

    void commit(Future<bool> Function() save) {
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
      unawaited(
        save().then((ok) {
          if (!ok && context.mounted) {
            showAppSnackBar(
              context,
              i18n.tr('operation_failed'),
              tone: AppFeedbackTone.destructive,
            );
          }
        }),
      );
    }

    final barLabels = <String>[
      i18n.tr('appearance_shape_bar_classic'),
      i18n.tr('appearance_shape_bar_capsule'),
    ];
    final buttonLabels = <String>[
      i18n.tr('appearance_shape_button_level_0'),
      i18n.tr('appearance_shape_button_level_1'),
      i18n.tr('appearance_shape_button_level_2'),
      i18n.tr('appearance_shape_button_level_3'),
    ];
    final iconButtonLabels = <String>[
      i18n.tr('appearance_shape_button_level_0'),
      i18n.tr('appearance_shape_button_level_1'),
      i18n.tr('appearance_shape_button_level_2'),
      i18n.tr('appearance_shape_icon_level_3'),
    ];
    final inputLabels = <String>[
      i18n.tr('appearance_shape_button_level_0'),
      i18n.tr('appearance_shape_button_level_1'),
      i18n.tr('appearance_shape_button_level_2'),
      i18n.tr('appearance_shape_surface_level_3'),
    ];
    final surfaceLabels = <String>[
      i18n.tr('appearance_shape_surface_level_0'),
      i18n.tr('appearance_shape_surface_level_1'),
      i18n.tr('appearance_shape_surface_level_2'),
      i18n.tr('appearance_shape_surface_level_3'),
    ];

    Widget buildSection(String title, List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: AppSpacing.tight),
          child: Text(title, style: sectionTitleStyle),
        ),
        Container(
          decoration: settingsSectionDecoration(cs, tokens),
          padding: AppControlMetrics.cardContentPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: AppSpacing.sm,
            children: children,
          ),
        ),
      ],
    );

    Widget buildDiscreteSlider({
      required Key sliderKey,
      required String title,
      required int value,
      required List<String> labels,
      required ValueChanged<int> onChanged,
    }) {
      final maxIndex = labels.length - 1;
      final clamped = value.clamp(0, maxIndex);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: labelStyle)),
              Text(
                labels[clamped],
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.primary,
                  fontWeight: isWindows ? FontWeight.w600 : FontWeight.w700,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: appCompactSliderTheme(context).copyWith(
              tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 2.5),
              activeTickMarkColor: cs.onPrimary.withValues(alpha: 0.7),
              inactiveTickMarkColor: cs.onSurfaceVariant.withValues(alpha: 0.4),
            ),
            child: SizedBox(
              height: isWindows ? 28 : 36,
              child: Slider(
                key: sliderKey,
                value: clamped.toDouble(),
                max: maxIndex.toDouble(),
                divisions: maxIndex,
                label: labels[clamped],
                onChanged: (raw) {
                  final next = raw.round().clamp(0, maxIndex);
                  if (next != clamped) onChanged(next);
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (var i = 0; i < labels.length; i++)
                  Text(
                    labels[i],
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: i == clamped
                          ? cs.onSurface
                          : cs.onSurfaceVariant.withValues(alpha: 0.72),
                      fontWeight: i == clamped
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    }

    final presets = <(String, String, AppShapeSettings)>[
      (
        'appearance_shape_preset_capsule',
        i18n.tr('appearance_shape_preset_capsule'),
        AppShapeSettings.defaults,
      ),
      (
        'appearance_shape_preset_classic_soft',
        i18n.tr('appearance_shape_preset_classic_soft'),
        AppShapeSettings.classicSoft,
      ),
      (
        'appearance_shape_preset_classic_crisp',
        i18n.tr('appearance_shape_preset_classic_crisp'),
        AppShapeSettings.classicCrisp,
      ),
    ];

    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: [
            for (final (presetKey, label, preset) in presets)
              ChoiceChip(
                key: ValueKey<String>(presetKey),
                label: Text(label),
                selected: shapeSettings == preset,
                onSelected: (selected) {
                  if (!selected || shapeSettings == preset) return;
                  commit(() => themeProvider.setShapeSettings(preset));
                },
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        buildSection(i18n.tr('appearance_shape_group_bars'), [
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>('appearance_header_bar_slider'),
            title: i18n.tr('appearance_shape_header_bar'),
            value: shapeSettings.headerBarStyle == AppBarStyle.capsule ? 1 : 0,
            labels: barLabels,
            onChanged: (next) => commit(
              () => themeProvider.setHeaderBarStyle(
                next == 1 ? AppBarStyle.capsule : AppBarStyle.classic,
              ),
            ),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>('appearance_menu_bar_slider'),
            title: i18n.tr('appearance_shape_menu_bar'),
            value: shapeSettings.menuBarStyle == AppBarStyle.capsule ? 1 : 0,
            labels: barLabels,
            onChanged: (next) => commit(
              () => themeProvider.setMenuBarStyle(
                next == 1 ? AppBarStyle.capsule : AppBarStyle.classic,
              ),
            ),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        buildSection(i18n.tr('appearance_shape_group_controls'), [
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_button_radius_slider',
            ),
            title: i18n.tr('appearance_shape_buttons'),
            value: shapeSettings.buttonRadiusLevel,
            labels: buttonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setButtonRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_icon_button_radius_slider',
            ),
            title: i18n.tr('appearance_shape_icon_buttons'),
            value: shapeSettings.iconButtonRadiusLevel,
            labels: iconButtonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setIconButtonRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_badge_radius_slider',
            ),
            title: i18n.tr('appearance_shape_badges'),
            value: shapeSettings.badgeRadiusLevel,
            labels: buttonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setBadgeRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_input_radius_slider',
            ),
            title: i18n.tr('appearance_shape_inputs'),
            value: shapeSettings.inputRadiusLevel,
            labels: inputLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setInputRadiusLevel(next)),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        buildSection(i18n.tr('appearance_shape_group_surfaces'), [
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>('appearance_card_radius_slider'),
            title: i18n.tr('appearance_shape_cards'),
            value: shapeSettings.cardRadiusLevel,
            labels: surfaceLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setCardRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_cover_radius_slider',
            ),
            title: i18n.tr('appearance_shape_covers'),
            value: shapeSettings.coverRadiusLevel,
            labels: surfaceLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setCoverRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_overlay_radius_slider',
            ),
            title: i18n.tr('appearance_shape_overlays'),
            value: shapeSettings.overlayRadiusLevel,
            labels: surfaceLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setOverlayRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            sliderKey: const ValueKey<String>(
              'appearance_toast_radius_slider',
            ),
            title: i18n.tr('appearance_shape_toasts'),
            value: shapeSettings.toastRadiusLevel,
            labels: buttonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setToastRadiusLevel(next)),
          ),
        ]),
      ],
    );

    final panel = SettingsPreviewPanel(
      controls: controls,
      previewBuilder: (height, compact) {
        final preview = _AppearanceShapePreviewCard(
          tokens: tokens,
          isWindows: isWindows,
        );
        if (!compact) return preview;
        // Scale the whole sample so its fixed-size controls retain their proportions.
        return LayoutBuilder(
          builder: (context, constraints) => FittedBox(
            child: SizedBox(
              width: constraints.maxWidth * 148 / height,
              height: 148,
              child: preview,
            ),
          ),
        );
      },
    );

    return Theme(
      data: theme,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: AppBottomSheet.headerPadding,
              child: AppBottomSheetHeader(
                icon: Icons.rounded_corner_rounded,
                title: i18n.tr('appearance_shape_settings'),
                trailing: AppLabelledButton(
                  TextButton.icon,
                  key: const ValueKey<String>('appearance_shape_reset_button'),
                  style: appCompactTextButtonStyle(platform: platform),
                  onPressed: shapeSettings.isDefault
                      ? null
                      : () => commit(themeProvider.resetShapeSettings),
                  icon: const Icon(
                    Icons.restart_alt_rounded,
                    size: AppControlMetrics.buttonIconSize,
                  ),
                  label: Text(i18n.tr('appearance_shape_reset')),
                ),
              ),
            ),
            Flexible(child: panel.withWindowsSmoothScroll()),
          ],
        ),
      ),
    );
  }
}

class _AppearanceShapePreviewCard extends StatelessWidget {
  const _AppearanceShapePreviewCard({
    required this.tokens,
    required this.isWindows,
  });

  final AppDesignTokens tokens;
  final bool isWindows;

  // Scale preview radii proportionally to the miniature 136px preview frame so
  // every discrete slider stop produces a distinct, immediately visible step.
  static const _previewFrameRadii = <double>[6.0, 11.0, 16.0, 22.0];
  static const _previewCardRadii = <double>[4.0, 7.0, 10.0, 14.0];
  static const _previewCoverRadii = <double>[2.0, 4.5, 7.0, 11.0];
  static const _previewButtonRadii = <double>[3.0, 6.0, 9.0, 999.0];
  static const _previewBadgeRadii = <double>[2.0, 4.0, 5.5, 999.0];
  static const _previewInputRadii = <double>[3.0, 5.5, 8.0, 11.0];
  static const _previewIconButtonRadii = <double>[3.5, 6.5, 9.5, 999.0];
  static const _previewToastRadii = <double>[3.0, 5.5, 8.0, 999.0];
  static const _previewMenuIndicatorRadii = <double>[3.0, 5.0, 6.5, 8.0];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final borderColor = appOverlayBorderColor(cs, tokens);
    final animDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    const animCurve = Curves.easeOutCubic;

    final cardIdx = tokens.cardRadiusLevel.clamp(0, 3);
    final coverIdx = tokens.coverRadiusLevel.clamp(0, 3);
    final overlayIdx = tokens.overlayRadiusLevel.clamp(0, 3);
    final toastIdx = tokens.toastRadiusLevel.clamp(0, 3);
    final buttonIdx = tokens.buttonRadiusLevel.clamp(0, 3);
    final badgeIdx = tokens.badgeRadiusLevel.clamp(0, 3);
    final inputIdx = tokens.inputRadiusLevel.clamp(0, 3);
    final iconIdx = tokens.iconButtonRadiusLevel.clamp(0, 3);

    final frameRadius = BorderRadius.circular(_previewFrameRadii[overlayIdx]);
    final cardRadius = BorderRadius.circular(_previewCardRadii[cardIdx]);
    final coverRadius = BorderRadius.circular(_previewCoverRadii[coverIdx]);
    final buttonRadius = BorderRadius.circular(_previewButtonRadii[buttonIdx]);
    final badgeRadius = BorderRadius.circular(_previewBadgeRadii[badgeIdx]);
    final inputRadius = BorderRadius.circular(_previewInputRadii[inputIdx]);
    final iconButtonRadius = BorderRadius.circular(
      _previewIconButtonRadii[iconIdx],
    );
    final toastRadius = BorderRadius.circular(_previewToastRadii[toastIdx]);
    final classicMenuRadius = BorderRadius.circular(
      _previewMenuIndicatorRadii[cardIdx],
    );

    Widget headerBar() {
      if (tokens.isClassicHeaderBarStyle) {
        return Container(
          key: const ValueKey<String>('appearance_preview_header_classic'),
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: appClassicBarSurfaceColor(cs, tokens),
            border: Border(
              bottom: BorderSide(color: appClassicBarBorderColor(cs, tokens)),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 8,
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(tokens.radiusMicro),
                ),
              ),
              const Spacer(),
              AnimatedContainer(
                duration: animDuration,
                curve: animCurve,
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(
                    tokens.classicRadiusControl * 0.75,
                  ),
                ),
              ),
            ],
          ),
        );
      }
      return Padding(
        key: const ValueKey<String>('appearance_preview_header_capsule'),
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
        child: Row(
          children: [
            Container(
              height: 20,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: appFloatingChromeColor(cs),
                borderRadius: BorderRadius.circular(tokens.radiusCapsule),
                border: Border.all(color: borderColor.withValues(alpha: 0.6)),
              ),
              alignment: Alignment.center,
              child: Container(
                width: 34,
                height: 6,
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(tokens.radiusMicro),
                ),
              ),
            ),
            const Spacer(),
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: appFloatingChromeColor(cs),
                shape: BoxShape.circle,
                border: Border.all(color: borderColor.withValues(alpha: 0.6)),
              ),
            ),
          ],
        ),
      );
    }

    Widget menuBar() {
      if (tokens.isClassicMenuBarStyle) {
        return Container(
          key: const ValueKey<String>('appearance_preview_menu_classic'),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
          decoration: BoxDecoration(
            color: appClassicBarSurfaceColor(cs, tokens),
            border: Border(
              top: BorderSide(color: appClassicBarBorderColor(cs, tokens)),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              AnimatedContainer(
                duration: animDuration,
                curve: animCurve,
                width: 32,
                height: 18,
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: classicMenuRadius,
                ),
              ),
              Container(
                width: 20,
                height: 6,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(tokens.radiusMicro),
                ),
              ),
              Container(
                width: 20,
                height: 6,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(tokens.radiusMicro),
                ),
              ),
            ],
          ),
        );
      }
      return Padding(
        key: const ValueKey<String>('appearance_preview_menu_capsule'),
        padding: const EdgeInsets.fromLTRB(26, 2, 26, 6),
        child: Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: appFloatingChromeColor(cs),
            borderRadius: BorderRadius.circular(tokens.radiusCapsule),
            border: Border.all(color: borderColor.withValues(alpha: 0.65)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              Container(
                width: 28,
                height: 14,
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: BorderRadius.circular(tokens.radiusCapsule),
                ),
              ),
              Container(
                width: 14,
                height: 6,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(tokens.radiusCapsule),
                ),
              ),
              Container(
                width: 14,
                height: 6,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(tokens.radiusCapsule),
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget sidebar() {
      final activeRadius = tokens.isClassicMenuBarStyle
          ? classicMenuRadius
          : BorderRadius.circular(tokens.radiusCapsule);
      return Container(
        key: ValueKey<String>(
          tokens.isClassicMenuBarStyle
              ? 'appearance_preview_menu_classic'
              : 'appearance_preview_menu_capsule',
        ),
        width: 44,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        decoration: BoxDecoration(
          color: landscapeNavigationBackground(cs),
          border: Border(right: BorderSide(color: borderColor)),
        ),
        child: Column(
          children: [
            AnimatedContainer(
              duration: animDuration,
              curve: animCurve,
              height: 22,
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                borderRadius: activeRadius,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              width: 18,
              height: 6,
              decoration: BoxDecoration(
                color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(tokens.radiusMicro),
              ),
            ),
            const SizedBox(height: 10),
            Container(
              width: 18,
              height: 6,
              decoration: BoxDecoration(
                color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(tokens.radiusMicro),
              ),
            ),
          ],
        ),
      );
    }

    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Expanded(
            flex: 6,
            child: AnimatedContainer(
              key: const ValueKey<String>('appearance_preview_work_card'),
              duration: animDuration,
              curve: animCurve,
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: cardRadius,
                border: Border.all(color: borderColor.withValues(alpha: 0.55)),
              ),
              child: Row(
                children: [
                  AspectRatio(
                    aspectRatio: 1,
                    child: AnimatedContainer(
                      key: const ValueKey<String>('appearance_preview_cover'),
                      duration: animDuration,
                      curve: animCurve,
                      decoration: BoxDecoration(
                        color: cs.primaryContainer.withValues(alpha: 0.8),
                        borderRadius: coverRadius,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          height: 7,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: cs.onSurface.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(
                              tokens.radiusMicro,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        AnimatedContainer(
                          key: const ValueKey<String>(
                            'appearance_preview_badge',
                          ),
                          duration: animDuration,
                          curve: animCurve,
                          height: 13,
                          width: 34,
                          decoration: BoxDecoration(
                            color: cs.secondaryContainer,
                            borderRadius: badgeRadius,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 5,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: AnimatedContainer(
                        key: const ValueKey<String>(
                          'appearance_preview_button',
                        ),
                        duration: animDuration,
                        curve: animCurve,
                        height: 22,
                        decoration: BoxDecoration(
                          color: cs.primary,
                          borderRadius: buttonRadius,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    AnimatedContainer(
                      key: const ValueKey<String>(
                        'appearance_preview_icon_button',
                      ),
                      duration: animDuration,
                      curve: animCurve,
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: cs.secondaryContainer,
                        borderRadius: iconButtonRadius,
                      ),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 13,
                        color: cs.onSecondaryContainer,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                AnimatedContainer(
                  key: const ValueKey<String>('appearance_preview_input'),
                  duration: animDuration,
                  curve: animCurve,
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainer,
                    borderRadius: inputRadius,
                    border: Border.all(
                      color: borderColor.withValues(alpha: 0.75),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 11,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                      const SizedBox(width: 4),
                      Container(
                        width: 28,
                        height: 4,
                        decoration: BoxDecoration(
                          color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(
                            tokens.radiusMicro,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 5),
                AnimatedContainer(
                  key: const ValueKey<String>('appearance_preview_toast'),
                  duration: animDuration,
                  curve: animCurve,
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: appFloatingSurfaceColor(cs),
                    borderRadius: toastRadius,
                    border: Border.all(
                      color: borderColor.withValues(alpha: 0.65),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.25),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Container(
                          height: 5,
                          decoration: BoxDecoration(
                            color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(
                              tokens.radiusMicro,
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
        ],
      ),
    );

    final mainColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        headerBar(),
        Expanded(child: body),
        if (!isWindows) menuBar(),
      ],
    );

    return AnimatedContainer(
      key: const ValueKey<String>('appearance_shape_preview_card'),
      duration: animDuration,
      curve: animCurve,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: frameRadius,
        border: Border.all(color: borderColor),
        boxShadow: appOverlayBoxShadows(cs),
      ),
      child: isWindows
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                sidebar(),
                Expanded(child: mainColumn),
              ],
            )
          : mainColumn,
    );
  }
}
