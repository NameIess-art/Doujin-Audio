import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app/theme/app_styles.dart';
import 'app_bottom_sheet.dart';
import 'app_dialog.dart';

Future<T?> showDestinationPicker<T>(
  BuildContext context,
  WidgetBuilder builder,
) => defaultTargetPlatform == TargetPlatform.windows
    ? showAppDialog<T>(context: context, builder: builder)
    : AppBottomSheet.show<T>(context: context, builder: builder);

class DestinationPicker extends StatelessWidget {
  const DestinationPicker({
    super.key,
    required this.title,
    required this.icon,
    required this.createButton,
    required this.list,
    required this.actions,
    this.emptyLabel,
  });

  final String title;
  final IconData icon;
  final TextButton createButton;
  final Widget list;
  final AppBottomSheetActions actions;
  final String? emptyLabel;

  @override
  Widget build(BuildContext context) {
    final desktop = defaultTargetPlatform == TargetPlatform.windows;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!desktop) AppBottomSheetHeader(icon: icon, title: title),
        if (emptyLabel case final label?)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Text(label),
          ),
        Align(alignment: AlignmentDirectional.centerStart, child: createButton),
        Flexible(child: list),
        actions,
      ],
    );
    if (desktop) {
      return AppDialog(title: title, icon: icon, content: content);
    }
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .78,
        ),
        child: Padding(padding: AppBottomSheet.contentPadding, child: content),
      ),
    );
  }
}
