import 'dart:async';
import 'dart:math' as math;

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

Map<String, AppShapeSettings> _shapePresets(
  TargetPlatform platform,
  AppShapeSettings current,
) {
  // Preserve the hidden preference when applying a desktop preset or reset.
  AppShapeSettings preset(AppShapeSettings value) =>
      platform == TargetPlatform.windows
      ? value.copyWith(menuBarStyle: current.menuBarStyle)
      : value;

  return {
    'appearance_shape_preset_capsule': preset(AppShapeSettings.defaults),
    'appearance_shape_preset_classic_soft': preset(
      AppShapeSettings.classicSoft,
    ),
    'appearance_shape_preset_classic_crisp': preset(
      AppShapeSettings.classicCrisp,
    ),
  };
}

String appearanceShapeSummaryLabel(
  AppLanguageProvider i18n,
  AppShapeSettings settings,
  TargetPlatform platform,
) {
  for (final entry in _shapePresets(platform, settings).entries) {
    if (settings == entry.value) return i18n.tr(entry.key);
  }
  return i18n.tr('appearance_shape_custom');
}

enum _PreviewPart {
  header('header_bar'),
  menu('menu_bar'),
  button('button_radius'),
  iconButton('icon_button_radius'),
  badge('badge_radius'),
  input('input_radius'),
  card('card_radius'),
  cover('cover_radius'),
  overlay('overlay_radius'),
  toast('toast_radius');

  const _PreviewPart(this.sliderName);
  final String sliderName;
}

class AppearanceShapeSettingsSheet extends ConsumerStatefulWidget {
  const AppearanceShapeSettingsSheet({super.key});

  static Future<void> show(BuildContext context) => AppBottomSheet.show<void>(
    context: context,
    builder: (_) => const AppearanceShapeSettingsSheet(),
  );

  @override
  ConsumerState<AppearanceShapeSettingsSheet> createState() =>
      _AppearanceShapeSettingsSheetState();
}

class _AppearanceShapeSettingsSheetState
    extends ConsumerState<AppearanceShapeSettingsSheet> {
  _PreviewPart? _highlight;

  void _showPart(_PreviewPart? part) {
    if (_highlight != part) setState(() => _highlight = part);
  }

  @override
  Widget build(BuildContext context) {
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
    final tokens =
        theme.extension<AppDesignTokens>() ?? AppDesignTokens.of(context);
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
      required _PreviewPart part,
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
              tickMarkShape: const RoundSliderTickMarkShape(
                tickMarkRadius: 2.5,
              ),
              activeTickMarkColor: cs.onPrimary.withValues(alpha: 0.7),
              inactiveTickMarkColor: cs.onSurfaceVariant.withValues(alpha: 0.4),
            ),
            child: SizedBox(
              height: isWindows ? 28 : 36,
              child: Slider(
                key: ValueKey('appearance_${part.sliderName}_slider'),
                onChangeStart: (_) => _showPart(part),
                value: clamped.toDouble(),
                max: maxIndex.toDouble(),
                divisions: maxIndex,
                label: labels[clamped],
                onChanged: (raw) {
                  _showPart(part);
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

    final presets = _shapePresets(platform, shapeSettings);
    final defaults = presets['appearance_shape_preset_capsule']!;

    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: [
            for (final MapEntry(key: presetKey, value: preset)
                in presets.entries)
              ChoiceChip(
                key: ValueKey<String>(presetKey),
                label: Text(i18n.tr(presetKey)),
                selected: shapeSettings == preset,
                onSelected: (selected) {
                  if (!selected || shapeSettings == preset) return;
                  _showPart(null);
                  commit(() => themeProvider.setShapeSettings(preset));
                },
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        buildSection(i18n.tr('appearance_shape_group_bars'), [
          buildDiscreteSlider(
            part: _PreviewPart.header,
            title: i18n.tr('appearance_shape_header_bar'),
            value: shapeSettings.headerBarStyle == AppBarStyle.capsule ? 1 : 0,
            labels: barLabels,
            onChanged: (next) => commit(
              () => themeProvider.setHeaderBarStyle(
                next == 1 ? AppBarStyle.capsule : AppBarStyle.classic,
              ),
            ),
          ),
          if (!isWindows)
            buildDiscreteSlider(
              part: _PreviewPart.menu,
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
            part: _PreviewPart.button,
            title: i18n.tr('appearance_shape_buttons'),
            value: shapeSettings.buttonRadiusLevel,
            labels: buttonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setButtonRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            part: _PreviewPart.iconButton,
            title: i18n.tr('appearance_shape_icon_buttons'),
            value: shapeSettings.iconButtonRadiusLevel,
            labels: iconButtonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setIconButtonRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            part: _PreviewPart.badge,
            title: i18n.tr('appearance_shape_badges'),
            value: shapeSettings.badgeRadiusLevel,
            labels: buttonLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setBadgeRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            part: _PreviewPart.input,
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
            part: _PreviewPart.card,
            title: i18n.tr('appearance_shape_cards'),
            value: shapeSettings.cardRadiusLevel,
            labels: surfaceLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setCardRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            part: _PreviewPart.cover,
            title: i18n.tr('appearance_shape_covers'),
            value: shapeSettings.coverRadiusLevel,
            labels: surfaceLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setCoverRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            part: _PreviewPart.overlay,
            title: i18n.tr('appearance_shape_overlays'),
            value: shapeSettings.overlayRadiusLevel,
            labels: surfaceLabels,
            onChanged: (next) =>
                commit(() => themeProvider.setOverlayRadiusLevel(next)),
          ),
          buildDiscreteSlider(
            part: _PreviewPart.toast,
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
      previewBuilder: (height, _) => LayoutBuilder(
        builder: (context, constraints) {
          // Keep the miniature proportional even in a short landscape sheet.
          final width = constraints.maxWidth;
          if (width <= 0) return const SizedBox.shrink();
          final scale = math.max(1.0, math.max(158 / height, 300 / width));
          return ExcludeSemantics(
            child: FittedBox(
              child: SizedBox(
                width: width * scale,
                height: height * scale,
                child: _AppearanceShapePreviewCard(
                  tokens: tokens,
                  isWindows: isWindows,
                  highlight: _highlight,
                  i18n: i18n,
                ),
              ),
            ),
          );
        },
      ),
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
                  onPressed: shapeSettings == defaults
                      ? null
                      : () {
                          _showPart(null);
                          commit(
                            () => themeProvider.setShapeSettings(defaults),
                          );
                        },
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
    required this.highlight,
    required this.i18n,
  });

  final AppDesignTokens tokens;
  final bool isWindows;
  final _PreviewPart? highlight;
  final AppLanguageProvider i18n;

  // Keep adjacent radius levels visually distinct at miniature scale.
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

    Widget label(String text, Color color, {double size = 11}) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        color: color,
        fontSize: size,
        height: 1.1,
        fontWeight: FontWeight.w600,
      ),
    );

    Widget sample(
      _PreviewPart part,
      String key,
      BorderRadius radius,
      Color color,
      Widget child, {
      double? width,
      double? height,
      EdgeInsetsGeometry? padding,
      bool outlined = false,
      Gradient? gradient,
    }) {
      final active = part == highlight;
      return AnimatedContainer(
        key: ValueKey(key),
        duration: animDuration,
        curve: animCurve,
        width: width,
        height: height,
        padding: padding,
        clipBehavior: part == _PreviewPart.overlay ? Clip.antiAlias : Clip.none,
        decoration: BoxDecoration(
          color: color,
          gradient: gradient,
          borderRadius: radius,
          border: outlined ? Border.all(color: borderColor) : null,
          boxShadow: part == _PreviewPart.overlay
              ? appOverlayBoxShadows(cs)
              : active
              ? [
                  BoxShadow(
                    color: cs.primary.withValues(alpha: 0.28),
                    blurRadius: 6,
                    spreadRadius: 2,
                  ),
                ]
              : null,
        ),
        foregroundDecoration: active
            ? BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: part == _PreviewPart.button
                      ? cs.onPrimary
                      : cs.primary,
                  width: 2,
                ),
              )
            : null,
        child: child,
      );
    }

    final classicHeader = tokens.isClassicHeaderBarStyle;
    final classicMenu = tokens.isClassicMenuBarStyle;
    final capsule = BorderRadius.circular(tokens.radiusCapsule);
    final header = Padding(
      padding: classicHeader
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: sample(
        _PreviewPart.header,
        classicHeader
            ? 'appearance_preview_header_classic'
            : 'appearance_preview_header_capsule',
        classicHeader ? BorderRadius.zero : capsule,
        classicHeader
            ? appClassicBarSurfaceColor(cs, tokens)
            : appFloatingChromeColor(cs),
        Row(
          children: [
            Icon(Icons.library_music_rounded, size: 16, color: cs.primary),
            const SizedBox(width: 6),
            Expanded(
              child: label(i18n.tr('music_library'), cs.onSurface, size: 12),
            ),
            Flexible(
              child: sample(
                _PreviewPart.input,
                'appearance_preview_input',
                inputRadius,
                cs.surfaceContainerHighest,
                Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 14,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: label(i18n.tr('search'), cs.onSurfaceVariant),
                    ),
                  ],
                ),
                height: 23,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
          ],
        ),
        height: 35,
        outlined: true,
        padding: const EdgeInsets.only(left: 12, right: 6),
      ),
    );

    final work = sample(
      _PreviewPart.card,
      'appearance_preview_work_card',
      cardRadius,
      cs.surfaceContainer,
      Row(
        children: [
          sample(
            _PreviewPart.cover,
            'appearance_preview_cover',
            coverRadius,
            cs.primary,
            const Center(
              child: Icon(
                Icons.nights_stay_rounded,
                size: 26,
                color: Colors.white,
              ),
            ),
            width: 46,
            height: 46,
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF657ABA), Color(0xFF182547)],
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                label(
                  i18n.tr('appearance_preview_track'),
                  cs.onSurface,
                  size: 13,
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    sample(
                      _PreviewPart.badge,
                      'appearance_preview_badge',
                      badgeRadius,
                      cs.secondaryContainer,
                      Center(
                        child: label('FLAC', cs.onSecondaryContainer, size: 9),
                      ),
                      height: 16,
                      width: 34,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: label('03:24', cs.onSurfaceVariant, size: 10),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          sample(
            _PreviewPart.button,
            'appearance_preview_button',
            buttonRadius,
            cs.primary,
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.play_arrow_rounded, color: cs.onPrimary, size: 16),
                Flexible(child: label(i18n.tr('play'), cs.onPrimary)),
              ],
            ),
            width: 64,
            height: 28,
          ),
          const SizedBox(width: 6),
          sample(
            _PreviewPart.iconButton,
            'appearance_preview_icon_button',
            iconButtonRadius,
            cs.primaryContainer,
            Icon(
              Icons.playlist_add_rounded,
              size: 18,
              color: cs.onPrimaryContainer,
            ),
            width: 28,
            height: 28,
          ),
        ],
      ),
      padding: const EdgeInsets.all(7),
      outlined: true,
    );

    final toast = sample(
      _PreviewPart.toast,
      'appearance_preview_toast',
      toastRadius,
      cs.inverseSurface,
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle_rounded, size: 14, color: cs.inversePrimary),
          const SizedBox(width: 4),
          Flexible(
            child: label(i18n.tr('queue_added_audio'), cs.onInverseSurface),
          ),
        ],
      ),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
    );

    final dockedMenu = classicMenu && !isWindows;
    final menu = sample(
      _PreviewPart.menu,
      classicMenu
          ? 'appearance_preview_menu_classic'
          : 'appearance_preview_menu_capsule',
      classicMenu ? BorderRadius.zero : capsule,
      classicMenu
          ? appClassicBarSurfaceColor(cs, tokens)
          : appFloatingChromeColor(cs),
      Flex(
        direction: isWindows ? Axis.vertical : Axis.horizontal,
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: classicMenu ? classicMenuRadius : capsule,
            ),
            child: SizedBox(
              width: 26,
              height: 21,
              child: Icon(
                Icons.library_music_rounded,
                size: 15,
                color: cs.onPrimaryContainer,
              ),
            ),
          ),
          Icon(Icons.queue_music_rounded, size: 16, color: cs.onSurfaceVariant),
          Icon(Icons.person_rounded, size: 16, color: cs.onSurfaceVariant),
          if (dockedMenu) Flexible(child: toast),
        ],
      ),
      width: isWindows ? 36 : (classicMenu ? double.infinity : 110),
      height: isWindows ? null : (classicMenu ? 37 : 30),
      outlined: true,
    );

    return sample(
      _PreviewPart.overlay,
      'appearance_shape_preview_card',
      frameRadius,
      cs.surface,
      Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isWindows)
            Padding(
              padding: classicMenu
                  ? EdgeInsets.zero
                  : const EdgeInsets.fromLTRB(6, 8, 0, 8),
              child: menu,
            ),
          Expanded(
            child: Column(
              children: [
                header,
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    child: work,
                  ),
                ),
                if (dockedMenu)
                  menu
                else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 7),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (!isWindows) ...[menu, const SizedBox(width: 10)],
                        Flexible(child: toast),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      outlined: true,
    );
  }
}
