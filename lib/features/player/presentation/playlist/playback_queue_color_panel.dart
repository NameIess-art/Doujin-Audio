import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/widgets/app_slider_themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../app/theme/theme_provider.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../../../core/widgets/app_edit_panel.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';

const List<Color> _queuePresetColors = [
  Color(0xFF0F9D8A), // Teal
  Color(0xFF2563EB), // Blue
  Color(0xFF7C3AED), // Purple
  Color(0xFFE11D48), // Rose
  Color(0xFFD97706), // Amber
];

class PlaybackQueueColorPanel extends StatefulWidget {
  const PlaybackQueueColorPanel({
    super.key,
    required this.colorValue,
    required this.onColorChanged,
    required this.height,
    required this.onBack,
  });

  final int? colorValue;
  final ValueChanged<int?> onColorChanged;
  final double height;
  final VoidCallback onBack;

  @override
  State<PlaybackQueueColorPanel> createState() =>
      _PlaybackQueueColorPanelState();
}

class _PlaybackQueueColorPanelState extends State<PlaybackQueueColorPanel> {
  static const String _throttleKey = 'playback_queue_color_panel';
  static final RegExp _hexPattern = RegExp(r'^#?([0-9a-fA-F]{6})$');
  int? _draggingColorValue;
  bool _isDragging = false;
  bool _hslMode = false;
  double? _preservedHue;

  @override
  void didUpdateWidget(covariant PlaybackQueueColorPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isDragging && oldWidget.colorValue != widget.colorValue) {
      _draggingColorValue = null;
      _preservedHue = null;
    }
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelThrottledCommit(_throttleKey);
    super.dispose();
  }

  int _colorWithChannel(Color baseColor, String channel, int next) {
    final r = channel == 'R' ? next : (baseColor.r * 255).round();
    final g = channel == 'G' ? next : (baseColor.g * 255).round();
    final b = channel == 'B' ? next : (baseColor.b * 255).round();
    return Color.fromARGB(255, r, g, b).toARGB32();
  }

  int _colorWithHslChannel(Color baseColor, String channel, int next) {
    final hsl = HSLColor.fromColor(baseColor);
    final hue = channel == 'H'
        ? next.clamp(0, 360).toDouble()
        : (_preservedHue ?? hsl.hue);
    final saturation = channel == 'S'
        ? (next.clamp(0, 100) / 100.0)
        : hsl.saturation;
    final lightness = channel == 'L'
        ? (next.clamp(0, 100) / 100.0)
        : hsl.lightness;
    _preservedHue = hue;
    return HSLColor.fromAHSL(1.0, hue % 360.0, saturation, lightness)
        .toColor()
        .toARGB32();
  }

  Future<void> _editHexColor(
    BuildContext context,
    Color currentColor,
    Color accentColor,
  ) async {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final initialHex =
        '#${(currentColor.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    final parsed = await showAppTextInputPanel<int>(
      context: context,
      header: AppEditPanelHeader(
        icon: Icons.palette_outlined,
        title: i18n.tr('edit_queue_color'),
        accentColor: accentColor,
      ),
      surfaceKey: const ValueKey('playback_queue_color_hex_surface'),
      inputKey: const ValueKey('playback_queue_color_hex_input'),
      initialValue: initialHex,
      decoration: const InputDecoration(hintText: '#RRGGBB'),
      cancelLabel: i18n.tr('cancel'),
      submitLabel: i18n.tr('confirm'),
      parse: (text) {
        final match = _hexPattern.firstMatch(text.trim());
        if (match == null) return null;
        final rgb = int.tryParse(match.group(1)!, radix: 16);
        if (rgb == null) return null;
        return 0xFF000000 | rgb;
      },
    );
    if (!mounted || parsed == null) return;
    _preservedHue = null;
    _commitImmediateColor(parsed);
  }

  void _commitImmediateColor(int? nextColorValue) {
    _isDragging = false;
    UiInteractionCoordinator.instance.cancelThrottledCommit(_throttleKey);
    setState(() {
      _draggingColorValue = nextColorValue;
    });
    widget.onColorChanged(nextColorValue);
  }

  @override
  Widget build(BuildContext context) {
    final value = _draggingColorValue ?? widget.colorValue;
    final color = value == null
        ? Theme.of(context).colorScheme.primary
        : Color(value);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final panelSurface = appFloatingSurfaceColor(cs);
    final readableColor = appReadableAccentColor(color, panelSurface);
    final hexCode =
        '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

    return SizedBox(
      key: const ValueKey('playback_queue_color_panel'),
      width: double.infinity,
      height: widget.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: Row(
                children: [
                  Expanded(
                    child: AppEditPanelHeader(
                      icon: Icons.palette_outlined,
                      iconKey: const ValueKey('playback_queue_color_header_icon'),
                      title: i18n.tr('edit_queue_color'),
                      accentColor: readableColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Builder(
                    builder: (context) {
                      final isAndroid =
                          Theme.of(context).platform == TargetPlatform.android;
                      return IconButton(
                        style: appIconButtonStyle(IconButton.styleFrom()),
                        key: const ValueKey('playback_queue_color_back'),
                        tooltip: i18n.tr('back'),
                        visualDensity: isAndroid
                            ? VisualDensity.standard
                            : VisualDensity.compact,
                        constraints: BoxConstraints(
                          minWidth: isAndroid ? 48 : 36,
                          minHeight: isAndroid ? 48 : 36,
                        ),
                        padding: EdgeInsets.zero,
                        icon: const Icon(Icons.arrow_back_rounded),
                        onPressed: widget.onBack,
                      );
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: AppSpacing.md),
                    Row(
                      children: [
                        Material(
                          color: cs.surfaceContainerHighest,
                          shape: StadiumBorder(
                            side: BorderSide(
                              color: appOverlayBorderColor(
                                cs,
                                AppDesignTokens.of(context),
                              ),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: AppEntryInkWell(
                            key: const ValueKey(
                              'playback_queue_color_mode_toggle',
                            ),
                            borderRadius: BorderRadius.circular(999),
                            onTap: () {
                              setState(() {
                                _hslMode = !_hslMode;
                                _preservedHue = _hslMode
                                    ? HSLColor.fromColor(color).hue
                                    : null;
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              child: Text(
                                _hslMode ? 'HSL' : 'RGB',
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: color,
                            border: Border.all(
                              color: appOverlayBorderColor(
                                cs,
                                AppDesignTokens.of(context),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        AppEntryInkWell(
                          key: const ValueKey('playback_queue_color_hex_button'),
                          borderRadius: BorderRadius.circular(
                            AppDesignTokens.of(context).radiusSmall,
                          ),
                          onTap: () =>
                              _editHexColor(context, color, readableColor),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: Text(
                              hexCode,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                    decoration: TextDecoration.underline,
                                    decorationColor: cs.onSurfaceVariant
                                        .withValues(alpha: 0.35),
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    // Preset color palette: one row of five
                    Row(
                      children: [
                        for (int i = 0; i < _queuePresetColors.length; i++)
                          Expanded(
                            child: Center(
                              child: _buildPresetColorButton(
                                context: context,
                                cs: cs,
                                presetColor: _queuePresetColors[i],
                                currentColor: color,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (_hslMode) ...[
                      for (final channel in <(String, int, int, String)>[
                        (
                          'H',
                          (_preservedHue ?? HSLColor.fromColor(color).hue)
                              .round(),
                          360,
                          '°',
                        ),
                        (
                          'S',
                          (HSLColor.fromColor(color).saturation * 100).round(),
                          100,
                          '%',
                        ),
                        (
                          'L',
                          (HSLColor.fromColor(color).lightness * 100).round(),
                          100,
                          '%',
                        ),
                      ]) ...[
                        _QueueColorSlider(
                          label: channel.$1,
                          value: channel.$2,
                          max: channel.$3,
                          suffix: channel.$4,
                          color: readableColor,
                          onChangeStart: (_) => _isDragging = true,
                          onChanged: (next) {
                            final nextColorValue = _colorWithHslChannel(
                              color,
                              channel.$1,
                              next,
                            );
                            setState(() {
                              _draggingColorValue = nextColorValue;
                            });
                            UiInteractionCoordinator.instance
                                .scheduleThrottledCommit(
                                  key: _throttleKey,
                                  commit: () =>
                                      widget.onColorChanged(nextColorValue),
                                );
                          },
                          onChangeEnd: (next) {
                            final nextColorValue = _colorWithHslChannel(
                              color,
                              channel.$1,
                              next,
                            );
                            _commitImmediateColor(nextColorValue);
                          },
                        ),
                        if (channel.$1 != 'L') const SizedBox(height: 16),
                      ],
                    ] else ...[
                      for (final channel in <(String, int)>[
                        ('R', (color.r * 255).round()),
                        ('G', (color.g * 255).round()),
                        ('B', (color.b * 255).round()),
                      ]) ...[
                        _QueueColorSlider(
                          label: channel.$1,
                          value: channel.$2,
                          color: readableColor,
                          onChangeStart: (_) => _isDragging = true,
                          onChanged: (next) {
                            final nextColorValue = _colorWithChannel(
                              color,
                              channel.$1,
                              next,
                            );
                            setState(() {
                              _draggingColorValue = nextColorValue;
                            });
                            UiInteractionCoordinator.instance
                                .scheduleThrottledCommit(
                                  key: _throttleKey,
                                  commit: () =>
                                      widget.onColorChanged(nextColorValue),
                                );
                          },
                          onChangeEnd: (next) {
                            final nextColorValue = _colorWithChannel(
                              color,
                              channel.$1,
                              next,
                            );
                            _commitImmediateColor(nextColorValue);
                          },
                        ),
                        if (channel.$1 != 'B') const SizedBox(height: 16),
                      ],
                    ],
                  ],
                ),
              ).withWindowsSmoothScroll(),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  style: appEditPanelActionStyle(),
                  onPressed: value == null
                      ? null
                      : () {
                          _isDragging = false;
                          UiInteractionCoordinator.instance.cancelThrottledCommit(
                            _throttleKey,
                          );
                          setState(() {
                            _draggingColorValue = null;
                          });
                          widget.onColorChanged(null);
                        },
                  child: Text(i18n.tr('reset_to_default')),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPresetColorButton({
    required BuildContext context,
    required ColorScheme cs,
    required Color presetColor,
    required Color currentColor,
  }) {
    final isSelected =
        (currentColor.toARGB32() & 0xFFFFFF) ==
        (presetColor.toARGB32() & 0xFFFFFF);
    final hex =
        '#${(presetColor.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;
    final swatch = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: isSelected
            ? [
                BoxShadow(
                  color: presetColor.withValues(alpha: 0.45),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: SizedBox.square(
        dimension: 36,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          decoration: BoxDecoration(
            color: presetColor,
            shape: BoxShape.circle,
            border: Border.all(
              color: isSelected
                  ? cs.onSurface
                  : cs.outlineVariant.withValues(alpha: 0.4),
              width: isSelected ? 2.5 : 1,
            ),
          ),
          child: isSelected
              ? Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: appReadableOnColor(presetColor),
                )
              : null,
        ),
      ),
    );
    return Tooltip(
      message: hex,
      child: Semantics(
        button: true,
        selected: isSelected,
        child: SizedBox.square(
          dimension: isAndroid ? 48 : 36,
          child: Stack(
            alignment: Alignment.center,
            children: [
              swatch,
              Positioned.fill(
                child: Material(
                  type: MaterialType.transparency,
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: AppEntryInkWell(
                    onTap: () {
                      _preservedHue = null;
                      _commitImmediateColor(presetColor.toARGB32());
                    },
                    customBorder: const CircleBorder(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QueueColorSlider extends StatelessWidget {
  const _QueueColorSlider({
    required this.label,
    required this.value,
    required this.color,
    this.max = 255,
    this.suffix = '',
    this.onChangeStart,
    required this.onChanged,
    this.onChangeEnd,
  });

  final String label;
  final int value;
  final Color color;
  final int max;
  final String suffix;
  final ValueChanged<int>? onChangeStart;
  final ValueChanged<int> onChanged;
  final ValueChanged<int>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 34,
      child: Row(
        children: [
          SizedBox(
            width: 18,
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SliderTheme(
              data: appPrecisionSliderTheme(
                context,
              ).copyWith(activeTrackColor: color, thumbColor: color),
              child: Slider(
                max: max.toDouble(),
                value: value.clamp(0, max).toDouble(),
                onChangeStart: onChangeStart == null
                    ? null
                    : (next) => onChangeStart!(next.round()),
                onChanged: (next) => onChanged(next.round()),
                onChangeEnd: onChangeEnd == null
                    ? null
                    : (next) => onChangeEnd!(next.round()),
              ),
            ),
          ),
          SizedBox(
            width: 38,
            child: Text(
              '$value$suffix',
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
