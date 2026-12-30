import 'package:flutter/material.dart';

import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';

BoxDecoration settingsSectionDecoration(
  ColorScheme colors,
  AppDesignTokens tokens,
) => BoxDecoration(
  color: colors.surfaceContainerLow,
  borderRadius: BorderRadius.circular(tokens.radiusCard),
  border: Border.all(color: appOverlayBorderColor(colors, tokens)),
);

class SettingsPreviewPanel extends StatelessWidget {
  const SettingsPreviewPanel({
    super.key,
    required this.previewBuilder,
    required this.controls,
  });

  final Widget Function(double height, bool compact) previewBuilder;
  final Widget controls;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const inset = AppControlMetrics.dialogContentInset;
      const gap = AppControlMetrics.dialogSectionGap;
      final available = constraints.maxHeight;
      if (available < 220) {
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(inset, 0, inset, inset),
          child: Column(
            children: [
              SizedBox(height: 96, child: previewBuilder(96, true)),
              const SizedBox(height: gap),
              controls,
            ],
          ),
        );
      }

      // Keep slider positions stable as the preview changes during a drag.
      final compact = available < 360;
      final height = compact
          ? (available * 0.28).clamp(88.0, 116.0)
          : (available * 0.30).clamp(152.0, 224.0);
      const previewInset = inset + AppSpacing.xs;
      // Keep the preview inside the viewport's paint bounds. Only the
      // initial content offset scrolls away, not the preview itself.
      return Stack(
        children: [
          SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              inset,
              AppSpacing.xs + height + gap,
              inset,
              inset,
            ),
            child: controls,
          ),
          Positioned(
            top: AppSpacing.xs,
            left: previewInset,
            right: previewInset,
            height: height,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: previewBuilder(height, compact),
            ),
          ),
        ],
      );
    },
  );
}
