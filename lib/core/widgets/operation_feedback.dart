import 'app_buttons.dart';
import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import 'windows_smooth_scroll_controller.dart';

export 'app_feedback.dart' show AppOperationFeedback, AppFeedbackTone;

class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.actionIcon = Icons.add_rounded,
    this.footer,
    this.padding,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData actionIcon;
  final Widget? footer;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    return Semantics(
      container: true,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: tokens.compactContentMaxWidth),
          child: SingleChildScrollView(
            padding: padding ?? EdgeInsets.all(tokens.spaceXl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48, color: cs.onSurfaceVariant),
                SizedBox(height: tokens.spaceMd),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
                if (message != null && message!.isNotEmpty) ...[
                  SizedBox(height: tokens.spaceXs),
                  Text(
                    message!,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                if (actionLabel != null && onAction != null) ...[
                  SizedBox(height: tokens.spaceLg),
                  AppPrimaryButton(
                    expanded: false,
                    onPressed: onAction,
                    icon: actionIcon,
                    label: actionLabel!,
                  ),
                ],
                if (footer != null) ...[
                  SizedBox(
                    height: actionLabel != null && onAction != null
                        ? tokens.spaceSm
                        : tokens.spaceLg,
                  ),
                  footer!,
                ],
              ],
            ),
          ).withWindowsSmoothScroll(),
        ),
      ),
    );
  }
}
