import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_entry_ink_well.dart';

class AppSettingsActionTile extends StatelessWidget {
  const AppSettingsActionTile({
    super.key,
    required this.title,
    required this.icon,
    required this.onTap,
    this.subtitle,
    this.busy = false,
    this.trailing,
    this.borderRadius,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final VoidCallback? onTap;
  final bool busy;
  final Widget? trailing;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final resolvedBorderRadius =
        borderRadius ??
        BorderRadius.circular(AppDesignTokens.of(context).radiusCard);
    final enabled = onTap != null;
    final disabledColor = cs.onSurface.withValues(alpha: 0.38);
    return AppEntryInkWell(
      borderRadius: resolvedBorderRadius,
      onTap: onTap,
      child: ListTile(
        enabled: enabled,
        shape: RoundedRectangleBorder(borderRadius: resolvedBorderRadius),
        leading: SizedBox(
          width: 40,
          child: Icon(
            icon,
            color: enabled ? cs.primary : disabledColor,
            size: AppDesignTokens.opticalIconSize(icon, 30),
          ),
        ),
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: subtitle == null
            ? null
            : Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing:
            trailing ??
            (busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : Icon(
                    Icons.chevron_right_rounded,
                    size: AppControlMetrics.standardIconSize,
                    color: enabled ? cs.onSurfaceVariant : disabledColor,
                  )),
      ),
    );
  }
}
