import 'app_buttons.dart';
import 'package:flutter/material.dart';

import '../../app/theme/app_design_tokens.dart';
import 'windows_smooth_scroll_controller.dart';

enum OperationStatusTone { info, success, warning, error }

class OperationStatusBanner extends StatelessWidget {
  const OperationStatusBanner({
    super.key,
    required this.label,
    this.progress,
    this.error,
    this.icon = Icons.hourglass_empty_rounded,
    this.onRetry,
    this.onCancel,
    this.retryTooltip,
    this.cancelTooltip,
    this.semanticLabel,
    this.tone = OperationStatusTone.info,
  });

  final String label;
  final double? progress;
  final Object? error;
  final IconData icon;
  final VoidCallback? onRetry;
  final VoidCallback? onCancel;
  final String? retryTooltip;
  final String? cancelTooltip;
  final String? semanticLabel;
  final OperationStatusTone tone;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final resolvedTone = error != null ? OperationStatusTone.error : tone;
    final color = switch (resolvedTone) {
      OperationStatusTone.info => cs.primary,
      OperationStatusTone.success => tokens.success,
      OperationStatusTone.warning => tokens.warning,
      OperationStatusTone.error => cs.error,
    };
    final statusIcon = switch (resolvedTone) {
      OperationStatusTone.success => Icons.check_circle_outline_rounded,
      OperationStatusTone.warning => Icons.warning_amber_rounded,
      OperationStatusTone.error => Icons.error_outline_rounded,
      OperationStatusTone.info => icon,
    };
    final hasError = resolvedTone == OperationStatusTone.error;
    return Semantics(
      liveRegion: true,
      label: semanticLabel ?? label,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spaceSm,
          vertical: tokens.spaceSm,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(tokens.radiusControl),
          border: Border.all(color: color.withValues(alpha: 0.22)),
        ),
        child: Row(
          children: [
            Icon(statusIcon, color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: hasError ? cs.error : cs.onSurface,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (!hasError && progress != null) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: progress),
                  ],
                ],
              ),
            ),
            if (!hasError && progress == null) ...[
              const SizedBox(width: 12),
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: color),
              ),
            ],
            if (hasError && onRetry != null) ...[
              const SizedBox(width: 8),
              IconButton(
                tooltip:
                    retryTooltip ??
                    MaterialLocalizations.of(
                      context,
                    ).refreshIndicatorSemanticLabel,
                onPressed: onRetry,
                constraints: BoxConstraints.tightFor(
                  width: tokens.minimumTapTarget,
                  height: tokens.minimumTapTarget,
                ),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
            if (!hasError && onCancel != null) ...[
              const SizedBox(width: 8),
              IconButton(
                tooltip:
                    cancelTooltip ??
                    MaterialLocalizations.of(context).cancelButtonLabel,
                onPressed: onCancel,
                constraints: BoxConstraints.tightFor(
                  width: tokens.minimumTapTarget,
                  height: tokens.minimumTapTarget,
                ),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.actionIcon = Icons.add_rounded,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData actionIcon;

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
            padding: EdgeInsets.all(tokens.spaceXl),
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
                  AppLabelledButton(
                    FilledButton.icon,
                    onPressed: onAction,
                    icon: Icon(actionIcon),
                    label: Text(actionLabel!),
                  ),
                ],
              ],
            ),
          ).withWindowsSmoothScroll(),
        ),
      ),
    );
  }
}
