import '../../../app/presentation/item_actions.dart';
import 'package:flutter/material.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../application/asmr_download_models.dart';
import '../../library/domain/library_node.dart';

import 'asmr_download_format.dart';

enum _AsmrDownloadTaskMenuGroup { primary, removal }

class AsmrDownloadTaskCard extends StatelessWidget {
  const AsmrDownloadTaskCard({
    super.key,
    required this.task,
    required this.i18n,
    required this.onOpen,
    required this.onTogglePause,
    required this.onRemove,
    this.workNameDisplay = WorkNameDisplay.workTitle,
    this.progressSection,
    this.onOpenLocal,
  });

  final AsmrDownloadTaskSnapshot task;
  final AppLanguageProvider i18n;
  final VoidCallback onOpen;
  final VoidCallback? onTogglePause;
  final VoidCallback? onRemove;
  final WorkNameDisplay workNameDisplay;
  final Widget? progressSection;
  final VoidCallback? onOpenLocal;

  static int? highestRetryAttempt(AsmrDownloadTaskSnapshot task) {
    if (!task.isActive) return null;
    return task.fileRetryAttempts.values.fold<int?>(
      null,
      (highest, attempt) =>
          highest == null || attempt > highest ? attempt : highest,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final title = workNameDisplay.resolve(
      workTitle: task.work.title,
      folderName: task.workFolderName,
    );

    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tokens.radiusCard),
      side: BorderSide(
        color: cs.outlineVariant.withValues(alpha: tokens.standardBorderAlpha),
      ),
    );
    final platform = Theme.of(context).platform;
    final isWindows = platform == TargetPlatform.windows;
    final actionSize = isWindows
        ? AppControlMetrics.compactIconButtonSize
        : tokens.minimumTapTarget;
    ButtonStyle actionStyle(Color foregroundColor) => appCompactIconButtonStyle(
      size: actionSize,
      foregroundColor: foregroundColor,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final card = Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      color: cs.surfaceContainerLow,
      shape: shape,
      child: AppEntryInkWell(
        customBorder: shape,
        onTap: onOpen,
        child: Padding(
          padding: AppControlMetrics.cardContentPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (task.status == AsmrDownloadTaskStatus.completed &&
                      onOpenLocal != null) ...[
                    IconButton(
                      style: actionStyle(cs.primary),
                      icon: const Icon(Icons.folder_open_rounded),
                      tooltip: i18n.tr('asmr_open_local'),
                      onPressed: onOpenLocal,
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (task.status != AsmrDownloadTaskStatus.completed) ...[
                    IconButton(
                      style: actionStyle(
                        task.status == AsmrDownloadTaskStatus.failed
                            ? cs.error
                            : cs.onSurfaceVariant,
                      ),
                      icon: AppPlaybackIconTransition(
                        child: Icon(
                          task.status == AsmrDownloadTaskStatus.failed
                              ? Icons.refresh_rounded
                              : task.status == AsmrDownloadTaskStatus.paused
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          key: ValueKey<AsmrDownloadTaskStatus>(task.status),
                        ),
                      ),
                      tooltip: task.status == AsmrDownloadTaskStatus.failed
                          ? i18n.tr('retry')
                          : task.status == AsmrDownloadTaskStatus.paused
                          ? i18n.tr('resume')
                          : i18n.tr('pause'),
                      onPressed: onTogglePause,
                    ),
                    const SizedBox(width: 4),
                  ],
                  IconButton(
                    key: ValueKey<String>(
                      'asmr_download_remove_task_${task.work.workKey}',
                    ),
                    style: actionStyle(cs.error),
                    icon: const Icon(Icons.delete_outline_rounded),
                    tooltip: i18n.tr('asmr_download_remove_task'),
                    onPressed: onRemove,
                  ),
                ],
              ),
              SizedBox(height: isWindows ? AppSpacing.sm : AppSpacing.xs),
              progressSection ??
                  AsmrDownloadTaskProgressSection(
                    status: task.status,
                    progress: task.progress,
                    bytesPerSecond: task.bytesPerSecond,
                    estimatedRemaining: task.estimatedRemaining,
                    downloadedBytes: task.downloadedBytes,
                    totalBytes: task.totalBytes,
                    hasUnknownFileSizes: task.hasUnknownFileSizes,
                    estimatedTotalBytes: task.estimatedTotalBytes,
                    retryAttempt: highestRetryAttempt(task),
                    automaticFileRetryCount: task.automaticFileRetryCount,
                    processedFiles: task.completedFiles + task.skippedFiles,
                    totalFiles: task.totalFiles,
                    failedFiles: task.failedFiles,
                    errorMessage: task.error,
                    i18n: i18n,
                  ),
            ],
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: isWindows
          ? UnifiedContextMenuRegion(
              buildEntries: _buildContextMenuEntries,
              shape: shape,
              skipTraversal: true,
              child: card,
            )
          : card,
    );
  }

  List<UnifiedMenuEntry<VoidCallback>> _buildContextMenuEntries() {
    final toggle = switch (task.status) {
      AsmrDownloadTaskStatus.failed => ItemAction.retry,
      AsmrDownloadTaskStatus.paused => ItemAction.resume,
      _ => ItemAction.pause,
    };
    return [
      UnifiedMenuEntry.action(
        value: onOpen,
        group: _AsmrDownloadTaskMenuGroup.primary,
        icon: ItemAction.details.icon,
        label: i18n.tr(ItemAction.details.label),
      ),
      if (task.status != AsmrDownloadTaskStatus.completed)
        UnifiedMenuEntry.action(
          value: onTogglePause,
          enabled: onTogglePause != null,
          group: _AsmrDownloadTaskMenuGroup.primary,
          icon: toggle.icon,
          label: i18n.tr(toggle.label),
        ),
      UnifiedMenuEntry.action(
        value: onRemove,
        enabled: onRemove != null,
        group: _AsmrDownloadTaskMenuGroup.removal,
        icon: ItemAction.removeDownload.icon,
        label: i18n.tr(ItemAction.removeDownload.label),
        destructive: true,
      ),
    ];
  }
}

class AsmrDownloadTaskProgressSection extends StatelessWidget {
  const AsmrDownloadTaskProgressSection({
    super.key,
    required this.status,
    required this.progress,
    this.bytesPerSecond = 0,
    this.estimatedRemaining,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.hasUnknownFileSizes,
    required this.estimatedTotalBytes,
    required this.retryAttempt,
    required this.automaticFileRetryCount,
    required this.processedFiles,
    required this.totalFiles,
    this.failedFiles = 0,
    this.errorMessage,
    required this.i18n,
  });

  final AsmrDownloadTaskStatus status;
  final double? progress;
  final int bytesPerSecond;
  final Duration? estimatedRemaining;
  final int downloadedBytes;
  final int totalBytes;
  final bool hasUnknownFileSizes;
  final int? estimatedTotalBytes;
  final int? retryAttempt;
  final int automaticFileRetryCount;
  final int processedFiles;
  final int totalFiles;
  final int failedFiles;
  final String? errorMessage;
  final AppLanguageProvider i18n;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isFailed = status == AsmrDownloadTaskStatus.failed;
    final tokens = AppDesignTokens.of(context);
    final indicatorColor = switch (status) {
      AsmrDownloadTaskStatus.failed => cs.error,
      AsmrDownloadTaskStatus.completed => tokens.success,
      AsmrDownloadTaskStatus.paused => tokens.warning,
      _ when retryAttempt != null => tokens.warning,
      _ => cs.primary,
    };
    final progressStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: indicatorColor,
      fontWeight: FontWeight.w600,
    );
    final trimmedError = errorMessage?.trim();
    final failedSummary = isFailed
        ? <String>[
            if (failedFiles > 0)
              i18n.tr('asmr_download_failed_files_count', {
                'count': failedFiles,
              }),
            if (trimmedError != null && trimmedError.isNotEmpty) trimmedError,
          ].join(' · ')
        : '';
    final scrolling = progress == null
        ? ScrollActivityGate.scrollingListenableOf(context)
        : null;
    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final Widget indicator = progress == null
        ? SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: indicatorColor,
            ),
          )
        : TweenAnimationBuilder<double>(
            tween: Tween<double>(end: progress!.clamp(0.0, 1.0)),
            duration: reducedMotion
                ? Duration.zero
                : const Duration(milliseconds: 110),
            curve: Curves.easeOutCubic,
            builder: (context, animatedProgress, _) => LinearProgressIndicator(
              value: animatedProgress,
              minHeight: 6,
              borderRadius: BorderRadius.circular(tokens.radiusCapsule),
              color: indicatorColor,
              backgroundColor: indicatorColor.withValues(alpha: 0.2),
            ),
          );
    final Widget progressBar = scrolling == null
        ? indicator
        : ValueListenableBuilder<bool>(
            valueListenable: scrolling,
            child: indicator,
            builder: (context, isScrolling, child) => TickerMode(
              enabled: !isScrolling && TickerMode.valuesOf(context).enabled,
              child: child!,
            ),
          );
    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (progress != null) ...[
            progressBar,
            const SizedBox(height: AppSpacing.xs),
          ],
          if (status == AsmrDownloadTaskStatus.downloading && bytesPerSecond > 0)
            Text(
              formatDownloadRate(i18n, bytesPerSecond, estimatedRemaining),
              style: progressStyle?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xxs,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 7, color: indicatorColor),
                    const SizedBox(width: AppSpacing.tight),
                    Flexible(
                      child: Text(
                        retryAttempt == null
                            ? _statusText(i18n, status)
                            : i18n.tr('asmr_download_status_retrying', {
                                'attempt': retryAttempt,
                                'max': automaticFileRetryCount,
                              }),
                        style: progressStyle,
                      ),
                    ),
                    if (progress == null &&
                        (status == AsmrDownloadTaskStatus.preparing ||
                            status == AsmrDownloadTaskStatus.downloading)) ...[
                      const SizedBox(width: AppSpacing.tight),
                      progressBar,
                    ],
                  ],
                ),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.micro,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (progress case final fraction?)
                      Text(
                        '${(fraction.clamp(0.0, 1.0) * 100).toStringAsFixed(1)}%',
                        style: progressStyle?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    if (totalFiles > 1)
                      Text(
                        '$processedFiles / $totalFiles',
                        style: progressStyle?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    Text(
                      '${formatMediaFileSize(downloadedBytes)} / ${formatAsmrDownloadTotalSize(total: totalBytes, unknown: hasUnknownFileSizes, unknownLabel: i18n.tr('asmr_download_size_unknown'), estimate: estimatedTotalBytes)}',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          AnimatedSectionReveal(
            visible: failedSummary.isNotEmpty,
            builder: (context) => Padding(
              padding: const EdgeInsets.only(top: AppSpacing.tight),
              child: Text(
                failedSummary,
                key: const ValueKey<String>('asmr_download_task_error_summary'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.error),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _statusText(AppLanguageProvider i18n, AsmrDownloadTaskStatus status) {
  switch (status) {
    case AsmrDownloadTaskStatus.preparing:
      return i18n.tr('asmr_download_status_preparing');
    case AsmrDownloadTaskStatus.downloading:
      return i18n.tr('asmr_download_status_downloading');
    case AsmrDownloadTaskStatus.paused:
      return i18n.tr('asmr_download_status_paused');
    case AsmrDownloadTaskStatus.completed:
      return i18n.tr('asmr_download_status_completed');
    case AsmrDownloadTaskStatus.failed:
      return i18n.tr('asmr_download_status_failed');
    case AsmrDownloadTaskStatus.idle:
      return i18n.tr('asmr_download_status_idle');
  }
}
