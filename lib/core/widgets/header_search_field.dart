import 'dart:async';
import 'package:flutter/material.dart';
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
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, _focusNode]),
      builder: (context, _) {
        final hasText = widget.controller.text.isNotEmpty;
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: StadiumBorder(
              side: _focusNode.hasFocus
                  ? BorderSide(color: cs.primary, width: 2)
                  : BorderSide.none,
            ),
          ),
          child: HeaderFloatingSurface(
            clipContent: true,
            child: MediaQuery.withClampedTextScaling(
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
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(fontSize: 14),
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                filled: false,
                fillColor: Colors.transparent,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: cs.onSurfaceVariant,
                  size: 20,
                ),
                prefixIconConstraints: const BoxConstraints.tightFor(
                  width: 38,
                  height: 38,
                ),
                suffixIcon: hasText
                    ? IconButton(
                        tooltip: widget.clearLabel,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: widget.controller.clear,
                        style: appCompactIconButtonStyle(
                          size: AppPageHeaderMetrics.buttonSize,
                          iconSize: AppControlMetrics.buttonIconSize,
                          shape: HeaderFloatingButton.highlightShape,
                          foregroundColor: cs.onSurfaceVariant,
                        ),
                      )
                    : null,
                suffixIconConstraints: const BoxConstraints.tightFor(
                  width: 38,
                  height: 38,
                ),
                hintText: widget.hint,
                hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontSize: 14,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.only(right: 10),
                isDense: true,
              ),
                onSubmitted: (value) {
                  _timer?.cancel();
                  widget.onChanged(value.trim());
                },
              ),
            ),
            ),
          ),
        );
      },
    );
  }
}
