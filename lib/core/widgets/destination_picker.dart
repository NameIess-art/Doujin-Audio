import 'package:flutter/material.dart';

import '../ui/app_styles.dart';
import 'app_bottom_sheet.dart';
import 'app_dialog.dart';

Future<T?> showDestinationPicker<T>(
  BuildContext context,
  WidgetBuilder builder,
) async {
  if (Theme.of(context).platform == TargetPlatform.windows) {
    return showAppDialog<T>(context: context, builder: builder);
  }
  final dismissal = appMenuDismissal(context);
  if (dismissal != null) {
    await dismissal;
    if (!context.mounted) return null;
  }
  ModalRoute<dynamic>? picker;
  Widget buildPicker(BuildContext context) {
    picker = ModalRoute.of(context);
    return builder(context);
  }

  final result = await AppBottomSheet.show<T>(
    context: context,
    builder: buildPicker,
  );
  final route = picker;
  if (result != null && route != null && !route.isActive) {
    await route.completed;
  }
  return result;
}

class DestinationPicker extends StatelessWidget {
  const DestinationPicker({
    super.key,
    required this.title,
    required this.icon,
    required this.createButton,
    required this.list,
    required this.actions,
    this.emptyLabel,
    this.centered = false,
  });

  final String title;
  final IconData icon;
  final TextButton createButton;
  final Widget list;
  final AppBottomSheetActions actions;
  final String? emptyLabel;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final inDialog =
        centered || Theme.of(context).platform == TargetPlatform.windows;
    final content = LayoutBuilder(
      builder: (context, constraints) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!inDialog)
            Padding(
              padding: AppBottomSheet.headerPadding,
              child: AppBottomSheetHeader(icon: icon, title: title),
            ),
          if (emptyLabel case final label?)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.xs,
              ),
              child: Text(label),
            ),
          Padding(
            padding: AppBottomSheet.horizontalPadding,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: createButton,
            ),
          ),
          if (constraints.hasBoundedHeight)
            Flexible(child: list)
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: list,
            ),
          if (!inDialog)
            Padding(
              padding: AppBottomSheet.horizontalPadding.copyWith(
                top: AppSpacing.sm,
              ),
              child: actions,
            ),
        ],
      ),
    );
    if (inDialog) {
      return AppDialog(
        title: title,
        icon: icon,
        contentPadding: EdgeInsets.zero,
        content: content,
        actions: actions,
      );
    }
    return Padding(padding: AppBottomSheet.bottomPadding, child: content);
  }
}
