import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/theme_provider.dart' show appReadableOnColor;
import '../../../core/media/path_display.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/shimmer_loading.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../library/domain/library_node.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/asmr_download_selection.dart';
import '../domain/asmr_download.dart';
import '../domain/asmr_models.dart';

import 'asmr_download_format.dart';

class AsmrDownloadSummaryCard extends ConsumerWidget {
  const AsmrDownloadSummaryCard({
    super.key,
    this.work,
    this.initialRjCode,
    required this.selectedLeafCount,
    required this.selectedTotalSizeBytes,
    this.selectedHasUnknownSize = false,
    this.customWorkFolderName,
    this.destinationRoot,
    this.fileGroups = const {},
    this.fileGroupStats = const {},
    this.onToggleFileGroup,
    this.hasActiveTask = false,
    this.onViewTasks,
  });

  final AsmrWork? work;
  final String? initialRjCode;
  final int selectedLeafCount;
  final int selectedTotalSizeBytes;
  final bool selectedHasUnknownSize;
  final String? customWorkFolderName;
  final String? destinationRoot;
  final Map<AsmrDownloadFileGroup, bool?> fileGroups;
  final Map<AsmrDownloadFileGroup, AsmrDownloadFileGroupStats?> fileGroupStats;
  final ValueChanged<AsmrDownloadFileGroup>? onToggleFileGroup;
  final bool hasActiveTask;
  final VoidCallback? onViewTasks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final toggleFileGroup = onToggleFileGroup;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);

    final currentWork = work;
    if (currentWork == null) {
      return HeaderFloatingSurface(
        key: const ValueKey<String>('asmr_download_summary_skeleton'),
        height: null,
        radius: tokens.radiusSection,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (initialRjCode != null && initialRjCode!.trim().isNotEmpty)
              Text(
                initialRjCode!.trim(),
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              )
            else
              const ShimmerLoader(
                child: ShimmerContainer(width: 200, height: 18),
              ),
            const SizedBox(height: AppSpacing.xs),
            ShimmerLoader(
              child: Row(
                children: [
                  ShimmerContainer(
                    width: 16,
                    height: 16,
                    borderRadius: AppDesignTokens.of(context).radiusSmall,
                  ),
                  const SizedBox(width: AppSpacing.tight),
                  const ShimmerContainer(width: 140, height: 12),
                ],
              ),
            ),
            if (customWorkFolderName != null &&
                customWorkFolderName!.trim().isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Row(
                children: [
                  Icon(
                    Icons.folder_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.tight),
                  Expanded(
                    child: Text(
                      customWorkFolderName!.trim(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    final display = ref.watch(workNameDisplayProvider);
    final customFolder = customWorkFolderName?.trim() ?? '';
    final folder = customFolder.isNotEmpty
        ? customFolder
        : display == WorkNameDisplay.folderName
        ? buildAsmrDownloadWorkFolderName(
            currentWork,
            ref.watch(
              settingsStateProvider.select(
                (state) =>
                    state.value?.asmrDownloadFolderNameFields ??
                    kDefaultAsmrDownloadFolderNameFields,
              ),
            ),
          )
        : null;
    final displayPath =
        customWorkFolderName != null && customWorkFolderName!.trim().isNotEmpty
        ? customWorkFolderName!.trim()
        : destinationRoot != null && destinationRoot!.trim().isNotEmpty
        ? PathDisplay.displayPathFor(destinationRoot!.trim())
        : null;
    final noticeBackground = Color.alphaBlend(
      cs.primaryContainer.withValues(alpha: 0.65),
      HeaderFloatingSurface.backgroundColorFor(cs),
    );
    final noticeForeground = appReadableOnColor(noticeBackground);

    final hasFileGroups =
        fileGroups.values.any((value) => value != null) ||
        fileGroupStats.values.any((value) => value != null);

    return HeaderFloatingSurface(
      key: const ValueKey<String>('asmr_download_summary'),
      height: null,
      radius: tokens.radiusSection,
      padding: AppControlMetrics.cardContentPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasActiveTask) ...[
            Container(
              key: const ValueKey<String>('asmr_download_active_notice_banner'),
              margin: const EdgeInsets.only(bottom: AppSpacing.xs),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.tight,
              ),
              decoration: BoxDecoration(
                color: noticeBackground,
                borderRadius: BorderRadius.circular(tokens.radiusControl),
                border: tokens.highContrast
                    ? Border.all(
                        color: noticeForeground.withValues(
                          alpha: tokens.standardBorderAlpha,
                        ),
                      )
                    : null,
              ),
              width: double.infinity,
              child: Row(
                children: [
                  Icon(
                    Icons.downloading_rounded,
                    size: 16,
                    color: noticeForeground,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          i18n.tr('asmr_download_active_notice'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: noticeForeground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (onViewTasks != null)
                          TextButton(
                            key: const ValueKey<String>(
                              'asmr_download_active_notice_view_tasks',
                            ),
                            onPressed: onViewTasks,
                            style: appCompactTextButtonStyle(
                              foregroundColor: noticeForeground,
                            ),
                            child: Text(i18n.tr('asmr_download_view_tasks')),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          Text(
            display.resolve(workTitle: currentWork.title, folderName: folder),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                size: 16,
                color: cs.primary,
              ),
              const SizedBox(width: AppSpacing.tight),
              Expanded(
                child: Text(
                  i18n.tr('asmr_download_summary_selected', {
                    'count': selectedLeafCount,
                    'size': formatAsmrSelectionSize(
                      i18n,
                      totalSizeBytes: selectedTotalSizeBytes,
                      hasUnknownSize: selectedHasUnknownSize,
                    ),
                  }),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          if (hasFileGroups) ...[
            const SizedBox(height: AppSpacing.xs),
            appNoPointerInkTheme(
              context: context,
              androidPressHighlight: true,
              child: Wrap(
                spacing: AppSpacing.tight,
                runSpacing: AppSpacing.tight,
                children: [
                  for (final group in AsmrDownloadFileGroup.values)
                    if (fileGroupStats[group] != null ||
                        fileGroups[group] != null)
                      Builder(
                        builder: (context) {
                          final stats = fileGroupStats[group];
                          final isSelected =
                              fileGroups[group] ??
                              (stats != null &&
                                  stats.totalCount > 0 &&
                                  stats.selectedCount == stats.totalCount);
                          final isPartial =
                              !isSelected &&
                              stats != null &&
                              stats.selectedCount > 0 &&
                              stats.selectedCount < stats.totalCount;
                          final baseLabel = switch (group) {
                            AsmrDownloadFileGroup.image => i18n.tr(
                              'asmr_download_file_group_image',
                            ),
                            AsmrDownloadFileGroup.subtitle => i18n.tr(
                              'subtitles',
                            ),
                            _ => group.name.toUpperCase(),
                          };
                          final label =
                              stats != null &&
                                  stats.totalCount > 0 &&
                                  stats.selectedCount > 0
                              ? '$baseLabel ${stats.selectedCount}/${stats.totalCount}'
                              : baseLabel;
                          return FilterChip(
                            key: ValueKey(
                              'asmr_download_file_group_${group.name}',
                            ),
                            label: Text(label),
                            labelStyle: theme.chipTheme.labelStyle?.copyWith(
                              fontSize: theme.textTheme.labelSmall?.fontSize,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              color: isPartial ? cs.primary : null,
                            ),
                            backgroundColor: isPartial
                                ? cs.primaryContainer.withValues(alpha: 0.35)
                                : null,
                            side: isPartial
                                ? BorderSide(
                                    color: cs.primary.withValues(alpha: 0.6),
                                  )
                                : null,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            showCheckmark: false,
                            selected: isSelected,
                            onSelected: toggleFileGroup == null
                                ? null
                                : (_) => toggleFileGroup(group),
                          );
                        },
                      ),
                ],
              ),
            ),
          ],
          if (displayPath != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Row(
              key: const ValueKey<String>('asmr_download_destination_path'),
              children: [
                Icon(
                  Icons.folder_rounded,
                  size: 16,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.tight),
                Expanded(
                  child: Text(
                    displayPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
