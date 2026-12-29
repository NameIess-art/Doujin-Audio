import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/ui/color_contrast.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/unified_popup_menu.dart';

const List<Color> _subtitleColorPresets = <Color>[
  Color(0xFFFFFFFF),
  Color(0xFF000000),
  Color(0xFFFFE57F),
  Color(0xFF80DEEA),
  Color(0xFFF8BBD0),
  Color(0xFFA5D6A7),
];

String _rgbHexLabel(int r, int g, int b) =>
    '#${r.toRadixString(16).padLeft(2, '0')}'
            '${g.toRadixString(16).padLeft(2, '0')}'
            '${b.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();

class SubtitleRgbControls extends StatelessWidget {
  const SubtitleRgbControls({
    super.key,
    required this.label,
    required this.resetTooltip,
    required this.currentColor,
    required this.defaultColor,
    required this.onChanged,
    required this.onChangeStart,
    required this.onChangeEnd,
    required this.onReset,
    required this.cs,
    required this.labelStyle,
  });
  final String label;
  final String resetTooltip;
  final Color? currentColor;
  final Color defaultColor;
  final ValueChanged<Color> onChanged;
  final VoidCallback onChangeStart;
  final VoidCallback onChangeEnd;
  final VoidCallback onReset;
  final ColorScheme cs;
  final TextStyle? labelStyle;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isAndroid = theme.platform == TargetPlatform.android;
    final tokens = AppDesignTokens.of(context);
    final color = currentColor ?? defaultColor;
    final r = (color.r * 255).round();
    final g = (color.g * 255).round();
    final b = (color.b * 255).round();
    final a = (color.a * 255).round();
    final resolvedColor = Color.fromARGB(a, r, g, b);
    final hexLabel = _rgbHexLabel(r, g, b);

    Widget channel(String name, int value, Color Function(int) update) =>
        _RgbSliderRow(
          group: label,
          label: name,
          onChangeStart: onChangeStart,
          onChangeEnd: onChangeEnd,
          value: value,
          cs: cs,
          onChanged: (v) => onChanged(update(v.round())),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: isAndroid ? 32 : 28),
          child: Row(
            children: [
              Expanded(child: Text(label, style: labelStyle)),
              Text(
                hexLabel,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: AppSpacing.tight),
              if (currentColor != null) ...[
                IconButton(
                  style: appCompactIconButtonStyle(
                    size: AppControlMetrics.compactIconButtonSize,
                    iconSize: AppControlMetrics.buttonIconSize,
                    platform: theme.platform,
                    foregroundColor: cs.onSurfaceVariant,
                  ),
                  icon: const Icon(Icons.restart_alt_rounded),
                  onPressed: onReset,
                  tooltip: resetTooltip,
                ),
                const SizedBox(width: AppSpacing.xxs),
              ],
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: resolvedColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: appOverlayBorderColor(cs, tokens)),
                ),
              ),
            ],
          ),
        ),
        if (!isAndroid) const SizedBox(height: AppSpacing.tight),
        Wrap(
          spacing: isAndroid ? 0 : 4,
          runSpacing: isAndroid ? 0 : 4,
          children: [
            for (final preset in _subtitleColorPresets)
              _SubtitleColorPresetDot(
                color: preset,
                selected:
                    (preset.toARGB32() & 0xFFFFFF) ==
                    (resolvedColor.toARGB32() & 0xFFFFFF),
                cs: cs,
                tokens: tokens,
                onTap: () {
                  onChangeStart();
                  onChanged(
                    Color.fromARGB(
                      a,
                      (preset.r * 255).round(),
                      (preset.g * 255).round(),
                      (preset.b * 255).round(),
                    ),
                  );
                  onChangeEnd();
                },
              ),
          ],
        ),
        if (!isAndroid) const SizedBox(height: 4),
        channel('R', r, (v) => Color.fromARGB(a, v, g, b)),
        channel('G', g, (v) => Color.fromARGB(a, r, v, b)),
        channel('B', b, (v) => Color.fromARGB(a, r, g, v)),
      ],
    );
  }
}

class _SubtitleColorPresetDot extends StatelessWidget {
  const _SubtitleColorPresetDot({
    required this.color,
    required this.selected,
    required this.cs,
    required this.tokens,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final ColorScheme cs;
  final AppDesignTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hex = _rgbHexLabel(
      (color.r * 255).round(),
      (color.g * 255).round(),
      (color.b * 255).round(),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: hex,
      child: Tooltip(
        message: hex,
        child: Material(
          type: MaterialType.transparency,
          child: AppEntryInkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox.square(
              dimension: Theme.of(context).platform == TargetPlatform.android
                  ? 40
                  : 30,
              child: Center(
                child: AnimatedContainer(
                  duration: tokens.motionFast,
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected
                          ? cs.primary
                          : appOverlayBorderColor(cs, tokens),
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: appReadableOnColor(color),
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RgbSliderRow extends StatefulWidget {
  const _RgbSliderRow({
    required this.group,
    required this.label,
    required this.value,
    required this.cs,
    required this.onChanged,
    required this.onChangeStart,
    required this.onChangeEnd,
  });

  final String label;
  final String group;
  final int value;
  final ColorScheme cs;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeStart;
  final VoidCallback onChangeEnd;

  @override
  State<_RgbSliderRow> createState() => _RgbSliderRowState();
}

class _RgbSliderRowState extends State<_RgbSliderRow> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value.toString());
    _focusNode = FocusNode()..addListener(_handleFocusChange);
  }

  @override
  void didUpdateWidget(covariant _RgbSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_editing && widget.value != oldWidget.value) {
      _syncControllerText(widget.value.toString());
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _syncControllerText(String nextText) {
    if (_controller.text == nextText) return;
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
  }

  void _handleFocusChange() {
    if (!_focusNode.hasFocus) _submit();
  }

  void _submit() {
    if (!_editing) return;
    _editing = false;
    final parsed = int.tryParse(_controller.text.trim());
    if (parsed != null) {
      final clamped = parsed.clamp(0, 255);
      _syncControllerText(clamped.toString());
      if (clamped != widget.value) {
        widget.onChanged(clamped.toDouble());
      }
    } else {
      _syncControllerText(widget.value.toString());
    }
    widget.onChangeEnd();
  }

  void _handleTextChanged(String text) {
    if (!_editing) {
      _editing = true;
      widget.onChangeStart();
    }
    final parsed = int.tryParse(text.trim());
    if (parsed != null &&
        parsed >= 0 &&
        parsed <= 255 &&
        parsed != widget.value) {
      widget.onChanged(parsed.toDouble());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = AppDesignTokens.of(context);
    final isAndroid = theme.platform == TargetPlatform.android;
    final channel = '${widget.group} ${widget.label}';
    final channelAccent = switch (widget.label) {
      'R' => widget.cs.error,
      'G' => tokens.success,
      _ => widget.cs.primary,
    };
    return Row(
      children: [
        SizedBox(
          width: 20,
          child: ExcludeSemantics(
            child: Text(
              widget.label,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: isAndroid ? FontWeight.w700 : FontWeight.w600,
                color: widget.cs.onSurfaceVariant,
              ),
            ),
          ),
        ),
        Expanded(
          child: MergeSemantics(
            child: Semantics(
              label: channel,
              child: SizedBox(
                height: isAndroid ? 38 : 28,
                child: Slider(
                  activeColor: Color.lerp(
                    widget.cs.primary,
                    channelAccent,
                    0.45,
                  ),
                  semanticFormatterCallback: (value) => value.round().toString(),
                  value: widget.value.toDouble(),
                  max: 255,
                  divisions: 255,
                  onChangeStart: (_) {
                    _submit();
                    _focusNode.unfocus();
                    widget.onChangeStart();
                  },
                  onChanged: widget.onChanged,
                  onChangeEnd: (_) {
                    widget.onChangeEnd();
                  },
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          width: math.max(
            58.0,
            54.0 * MediaQuery.textScalerOf(context).scale(1),
          ),
          child: MergeSemantics(
            child: Semantics(
              label: channel,
              child: TextField(
                contextMenuBuilder: buildAppEditableTextMenu,
                controller: _controller,
                focusNode: _focusNode,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(3),
                ],
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: widget.cs.onSurface,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  // Keep these inline values compact beside the sliders.
                  constraints: const BoxConstraints(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: isAndroid ? 8 : 6,
                  ),
                ),
                onChanged: _handleTextChanged,
                onSubmitted: (_) => _submit(),
                onEditingComplete: _submit,
                onTapOutside: (_) => _submit(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
