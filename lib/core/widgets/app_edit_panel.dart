import 'package:flutter/material.dart';

import '../ui/app_styles.dart';
import 'app_bottom_sheet.dart';
import 'app_buttons.dart';
import 'app_dialog.dart';
import 'interaction_effects.dart';
import 'app_transitions.dart';
import 'windows_smooth_scroll_controller.dart';
import 'unified_popup_menu.dart';

export 'app_dialog.dart' show AppEditPanelHeader;

const double _windowsSingleFieldPanelHeight = 200;
const double _androidSingleFieldPanelHeight = 216;

double _singleFieldPanelHeightFor(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.windows
    ? _windowsSingleFieldPanelHeight
    : _androidSingleFieldPanelHeight;

Future<T?> showAppInputPanel<T>({
  required BuildContext context,
  required AppEditPanelHeader header,
  double? preferredHeight,
  double maxWidth = AppModalWidth.compact,
  Key? surfaceKey,
  required Widget Function(BuildContext context, double? height) builder,
}) => showAppDialog<T>(
  context: context,
  maxWidth: maxWidth,
  // The queue name editor uses the root theme in the overlay route.
  captureLocalThemes: false,
  builder: (context) => Semantics(
    scopesRoute: true,
    namesRoute: true,
    explicitChildNodes: true,
    label: header.title,
    child: LayoutBuilder(
      builder: (context, constraints) => AppEditPanelSurface(
        surfaceKey: surfaceKey,
        child: builder(
          context,
          preferredHeight == null
              ? null
              : constraints.constrainHeight(preferredHeight),
        ),
      ),
    ),
  ),
);

Future<T?> showAppTextInputPanel<T>({
  required BuildContext context,
  required AppEditPanelHeader header,
  required String initialValue,
  required String cancelLabel,
  required String submitLabel,
  required T? Function(String) parse,
  String? Function(String)? validator,
  String? invalidMessage,
  TextInputType? keyboardType,
  InputDecoration decoration = const InputDecoration(),
  Key? inputKey,
  Key? surfaceKey,
}) => showAppInputPanel<T>(
  context: context,
  header: header,
  surfaceKey: surfaceKey,
  builder: (panelContext, height) => AppEditInput(
    height: height,
    header: header,
    inputKey: inputKey,
    initialValue: initialValue,
    keyboardType: keyboardType,
    decoration: decoration,
    cancelLabel: cancelLabel,
    submitLabel: submitLabel,
    onCancel: () => AppMenuHandle.dismissOf(panelContext),
    onSubmitValidated: (text) {
      final validationError = validator?.call(text);
      if (validationError != null) return validationError;
      final result = parse(text);
      if (result != null) {
        AppMenuHandle.dismissOf(panelContext, result);
        return null;
      }
      return invalidMessage;
    },
  ),
);

class AppEditPanel extends StatelessWidget {
  const AppEditPanel({
    super.key,
    this.surfaceKey,
    required this.editingInput,
    this.preferredHeight = 350,
    required this.builder,
  });

  final Key? surfaceKey;
  final bool editingInput;
  final double preferredHeight;
  final Widget Function(
    BuildContext context,
    double editHeight,
    double inputHeight,
  )
  builder;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final keyboardHeight = MediaQuery.viewInsetsOf(context).bottom;
        // Keep the anchor independent of keyboard-driven changes to system bar padding.
        final anchorHeight = (height - MediaQuery.viewPaddingOf(context).bottom)
            .clamp(0.0, height);
        final usableHeight = (height - keyboardHeight).clamp(0.0, anchorHeight);
        final editHeight = anchorHeight.clamp(0.0, preferredHeight);
        final inputHeight = usableHeight.clamp(
          0.0,
          _singleFieldPanelHeightFor(context),
        );
        final editTop = (anchorHeight - editHeight) / 2;
        final top = editingInput
            ? editTop.clamp(0.0, usableHeight - inputHeight)
            : editTop;

        final reducedMotion =
            MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        final effects = AppInteractionEffects.of(context);
        // Follow OS-animated keyboard insets directly without a chasing tween;
        // only animate panel-mode transitions when the keyboard is settled.
        final content = Align(
          alignment: Alignment.topCenter,
          child: AppEditPanelSurface(
            surfaceKey: surfaceKey,
            child: builder(context, editHeight, inputHeight),
          ),
        );
        return AnimatedPadding(
          duration: reducedMotion || keyboardHeight > 0
              ? Duration.zero
              : editingInput
              ? effects.menuSwitchEnterDuration
              : effects.menuSwitchExitDuration,
          curve: kAppSpringCurve,
          padding: EdgeInsets.only(top: top),
          child: content,
        );
      },
    );
  }
}

class AppEditPanelSurface extends StatelessWidget {
  const AppEditPanelSurface({super.key, this.surfaceKey, required this.child});

  final Key? surfaceKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AppModalSurface(surfaceKey: surfaceKey, child: child);
  }
}

ButtonStyle appEditPanelActionStyle({
  Color? foregroundColor,
  TargetPlatform? platform,
}) {
  return appCompactTextButtonStyle(
    minHeight: AppControlMetrics.buttonHeight,
    minWidth: 56,
    padding: AppControlMetrics.textButtonPadding,
    foregroundColor: foregroundColor,
    textStyle: const TextStyle(fontWeight: FontWeight.w600),
    tapTargetSize: platform != null
        ? AppControlMetrics.compactTapTargetSize(platform)
        : null,
  );
}

class AppEditInput extends StatefulWidget {
  const AppEditInput({
    super.key,
    required this.height,
    required this.header,
    this.inputKey,
    required this.initialValue,
    this.keyboardType,
    this.decoration = const InputDecoration(),
    this.validator,
    required this.cancelLabel,
    required this.submitLabel,
    required this.onCancel,
    this.onSubmit,
    this.onSubmitValidated,
  }) : assert(onSubmit != null || onSubmitValidated != null);

  final double? height;
  final AppEditPanelHeader header;
  final Key? inputKey;
  final String initialValue;
  final TextInputType? keyboardType;
  final InputDecoration decoration;
  final String? Function(String)? validator;
  final String cancelLabel;
  final String submitLabel;
  final VoidCallback onCancel;
  final ValueChanged<String>? onSubmit;
  final String? Function(String)? onSubmitValidated;

  @override
  State<AppEditInput> createState() => _AppEditInputState();
}

class _AppEditInputState extends State<AppEditInput> {
  late final _controller = TextEditingController(text: widget.initialValue);
  final _focusNode = FocusNode();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleSubmit(String text) {
    final error = widget.onSubmitValidated != null
        ? widget.onSubmitValidated!(text)
        : widget.validator?.call(text);
    if (error != null && error.isNotEmpty) {
      setState(() => _errorText = error);
      _focusNode.requestFocus();
      return;
    }
    if (_errorText != null) {
      setState(() => _errorText = null);
    }
    if (widget.onSubmitValidated == null) {
      widget.onSubmit?.call(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppEditPanelForm(
      height: widget.height,
      scrollable: false,
      header: widget.header,
      fields: TextField(
        contextMenuBuilder: buildAppEditableTextMenu,
        key: widget.inputKey,
        controller: _controller,
        focusNode: _focusNode,
        autofocus: true,
        keyboardType: widget.keyboardType,
        decoration: widget.decoration.copyWith(
          errorText: _errorText ?? widget.decoration.errorText,
        ),
        textInputAction: TextInputAction.done,
        onChanged: (_) {
          if (_errorText != null) setState(() => _errorText = null);
        },
        onSubmitted: _handleSubmit,
      ),
      cancelLabel: widget.cancelLabel,
      submitLabel: widget.submitLabel,
      onCancel: widget.onCancel,
      onSubmit: () => _handleSubmit(_controller.text),
    );
  }
}

class AppEditPanelForm extends StatefulWidget {
  const AppEditPanelForm({
    super.key,
    this.height,
    this.scrollable = true,
    required this.header,
    required this.fields,
    required this.cancelLabel,
    required this.submitLabel,
    required this.onCancel,
    required this.onSubmit,
  });

  final double? height;
  final bool scrollable;
  final AppEditPanelHeader header;
  final Widget fields;
  final String cancelLabel;
  final String submitLabel;
  final VoidCallback? onCancel;
  final VoidCallback? onSubmit;

  @override
  State<AppEditPanelForm> createState() => _AppEditPanelFormState();
}

class _AppEditPanelFormState extends State<AppEditPanelForm> {
  final GlobalKey _fieldsKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    const padding = EdgeInsets.all(AppControlMetrics.dialogContentInset);
    const sectionGap = AppControlMetrics.dialogSectionGap;
    final actions = AppBottomSheetActions(
      cancelLabel: widget.cancelLabel,
      confirmLabel: widget.submitLabel,
      onCancel: widget.onCancel,
      onConfirm: widget.onSubmit,
    );
    // Keep field state and focus intact when dynamic IME insets cross the
    // compact height threshold.
    final keyedFields = KeyedSubtree(key: _fieldsKey, child: widget.fields);
    return SizedBox(
      width: double.infinity,
      height: widget.height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hasBoundedHeight = constraints.hasBoundedHeight;
          // On very short viewports (such as landscape mobile + IME), scroll
          // header, field, and action buttons together to avoid overflow.
          if (hasBoundedHeight && constraints.maxHeight < 188) {
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: AppControlMetrics.dialogContentInset,
                vertical: AppSpacing.xs,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  widget.header,
                  const SizedBox(height: AppSpacing.xs),
                  keyedFields,
                  const SizedBox(height: AppSpacing.xs),
                  actions,
                ],
              ),
            ).withWindowsSmoothScroll();
          }
          final scrollableFields = SingleChildScrollView(
            child: keyedFields,
          ).withWindowsSmoothScroll();
          final fieldArea = hasBoundedHeight
              ? widget.height != null
                    ? Expanded(child: scrollableFields)
                    : Flexible(child: scrollableFields)
              : keyedFields;
          return Padding(
            padding: padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                widget.header,
                const SizedBox(height: sectionGap),
                fieldArea,
                const SizedBox(height: sectionGap),
                actions,
              ],
            ),
          );
        },
      ),
    );
  }
}
