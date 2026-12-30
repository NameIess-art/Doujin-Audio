import 'dart:async';
import 'package:flutter/material.dart';
import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart';
import 'top_page_header.dart';
import 'unified_popup_menu.dart';

class HeaderSearchField extends StatefulWidget {
  const HeaderSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.hint,
    required this.clearLabel,
  });
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final String hint;
  final String clearLabel;
  @override
  State<HeaderSearchField> createState() => _HeaderSearchFieldState();
}

class _HeaderSearchFieldState extends State<HeaderSearchField> {
  Timer? _timer;
  late String _text;
  final FocusNode _focusNode = FocusNode();
  void _listen() {
    _text = widget.controller.text;
    widget.controller.addListener(_changed);
  }

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(HeaderSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _timer?.cancel();
      oldWidget.controller.removeListener(_changed);
      _listen();
    }
  }

  void _changed() {
    final text = widget.controller.text;
    if (text == _text) return;
    _text = text;
    _timer?.cancel();
    if (text.trim().isEmpty) {
      widget.onChanged('');
      return;
    }
    _timer = Timer(
      const Duration(milliseconds: 180),
      () => widget.onChanged(text.trim()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.controller.removeListener(_changed);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicBarStyle;
    final clearSize = isClassic ? 34.0 : AppPageHeaderMetrics.buttonSize;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, _focusNode]),
      builder: (context, _) {
        final hasText = widget.controller.text.isNotEmpty;
        final focusSide = _focusNode.hasFocus
            ? appInputFocusBorderSide(cs, theme.platform)
            : BorderSide.none;
        final field = MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.5,
          child: TextSelectionTheme(
            data: TextSelectionThemeData(
              cursorColor: cs.primary,
              selectionColor: cs.primary.withValues(alpha: 0.24),
              selectionHandleColor: cs.primary,
            ),
            child: TextField(
              contextMenuBuilder: buildAppEditableTextMenu,
              controller: widget.controller,
              focusNode: _focusNode,
              cursorColor: cs.primary,
              textInputAction: TextInputAction.search,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: isClassic ? 13.5 : 14,
              ),
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                filled: false,
                fillColor: Colors.transparent,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: cs.onSurfaceVariant,
                  size: isClassic ? 18 : 20,
                ),
                prefixIconConstraints: BoxConstraints.tightFor(
                  width: clearSize,
                  height: clearSize,
                ),
                suffixIcon: hasText
                    ? IconButton(
                        tooltip: widget.clearLabel,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: widget.controller.clear,
                        style: appCompactIconButtonStyle(
                          size: clearSize,
                          iconSize: AppControlMetrics.buttonIconSize,
                          shape: isClassic
                              ? const RoundedRectangleBorder(
                                  borderRadius: AppRadius.borderSmall,
                                )
                              : HeaderFloatingButton.highlightShape,
                          foregroundColor: cs.onSurfaceVariant,
                        ),
                      )
                    : null,
                suffixIconConstraints: BoxConstraints.tightFor(
                  width: clearSize,
                  height: clearSize,
                ),
                hintText: widget.hint,
                hintStyle: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontSize: isClassic ? 13.5 : 14,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.only(right: AppSpacing.xs),
                isDense: true,
              ),
              onSubmitted: (value) {
                _timer?.cancel();
                widget.onChanged(value.trim());
              },
            ),
          ),
        );
        if (isClassic) {
          final isDark = theme.brightness == Brightness.dark;
          final restBorderColor = appOverlayBorderColor(cs, tokens);
          final box = SizedBox(
            height: 34,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainer
                    : cs.surfaceContainerHigh.withValues(alpha: 0.72),
                borderRadius: AppRadius.borderSmall,
                border: Border.all(
                  color: _focusNode.hasFocus ? cs.primary : restBorderColor,
                  width: _focusNode.hasFocus ? 1.5 : 1.0,
                ),
              ),
              child: ClipRRect(
                borderRadius: AppRadius.borderSmall,
                child: field,
              ),
            ),
          );
          return ClassicHeaderScope.inBottomBarOf(context)
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                  child: box,
                )
              : box;
        }
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(shape: StadiumBorder(side: focusSide)),
          child: HeaderFloatingSurface(clipContent: true, child: field),
        );
      },
    );
  }
}
