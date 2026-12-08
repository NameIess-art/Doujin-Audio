import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/path_display.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../application/dlsite_metadata_batch_session.dart';
import '../domain/audio_library_category.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/swipe_reveal_card.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../settings/presentation/settings_providers.dart';

import 'dlsite_metadata_batch_review_page.dart';

class DlsiteMetadataBatchResultsPage extends ConsumerStatefulWidget {
  const DlsiteMetadataBatchResultsPage({super.key, required this.session});

  final DlsiteMetadataBatchSession session;

  @override
  ConsumerState<DlsiteMetadataBatchResultsPage> createState() =>
      _DlsiteMetadataBatchResultsPageState();
}

class _DlsiteMetadataBatchResultsPageState
    extends ConsumerState<DlsiteMetadataBatchResultsPage> {
  bool _savingAll = false;
  bool _allowPop = false;
  bool _confirmingLeave = false;
  DlsiteMetadataBatchFilter _filter = DlsiteMetadataBatchFilter.all;
  late final _commitKey = 'dlsite_batch_results_${identityHashCode(this)}';
  bool _isCurrent = true;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_scheduleResultsUpdate);
    widget.session.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (_isCurrent) UiInteractionCoordinator.instance.scheduleCommitFrame();
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_commitKey);
    widget.session.removeListener(_scheduleResultsUpdate);
    widget.session.dispose();
    super.dispose();
  }

  void _scheduleResultsUpdate() {
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _commitKey,
      structural: true,
      canRun: () => mounted && _isCurrent,
      commit: () => setState(() {}),
    );
  }

  Future<void> _requestClose() async {
    if (_savingAll || _confirmingLeave) return;
    if (!widget.session.hasUnappliedWork) {
      setState(() => _allowPop = true);
      if (mounted) Navigator.of(context).pop();
      return;
    }
    _confirmingLeave = true;
    try {
      final i18n = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(appLanguageProviderInstanceProvider);
      final leave = await showConfirmActionDialog(
        context: context,
        title: i18n.tr('batch_results_leave_title'),
        message: i18n.tr('batch_results_leave_message'),
        cancelLabel: i18n.tr('cancel'),
        confirmLabel: i18n.tr('confirm'),
      );
      if (mounted && leave) {
        setState(() => _allowPop = true);
        Navigator.of(context).pop();
      }
    } finally {
      _confirmingLeave = false;
    }
  }

  Future<void> _handleItemTap(int index) async {
    final item = widget.session.itemAt(index);
    if (item.isExcluded ||
        item.status == DlsiteMetadataBatchLookupStatus.applied) {
      return;
    }
    if (item.isReviewable) {
      await Navigator.of(context).push<void>(
        buildAppPageRoute(
          context: context,
          child: DlsiteMetadataBatchReviewPage(
            session: widget.session,
            initialIndex: index,
          ),
        ),
      );
      return;
    }
    if (item.status != DlsiteMetadataBatchLookupStatus.searching) {
      widget.session.retry(index);
    }
  }

  Future<void> _saveAll() async {
    if (_savingAll || widget.session.hasPendingLookups) return;
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    if (widget.session.confirmedCount == 0) {
      showAppSnackBar(context, i18n.tr('batch_results_none_confirmed'));
      return;
    }
    setState(() {
      _savingAll = true;
    });
    final result = await widget.session.applyConfirmed();
    if (!mounted) return;
    setState(() {
      _savingAll = false;
    });
    await showAppDialog<void>(
      context: context,
      builder: (_) => _BatchMetadataCompletionDialog(result: result),
    );
    if (!mounted || result.saveFailedCount > 0) return;
    setState(() => _allowPop = true);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final display = ref.watch(workNameDisplayProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final topInset = AppPageHeaderMetrics.contentTopInset(
      context,
      contentHeight: AppPageHeaderMetrics.expandedContentHeight,
    );

    final session = widget.session;
    final total = session.itemCount;
    final done = session.completedLookupCount;
    final confirmed = session.confirmedCount + session.appliedCount;
    final colorScheme = Theme.of(context).colorScheme;
    final visibleIndices = session.filteredIndices(_filter);
    final canPopNow =
        _allowPop || (!_savingAll && !widget.session.hasUnappliedWork);
    return PopScope<void>(
      canPop: canPopNow,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_requestClose());
      },
      child: Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        body: PageHeaderInset(
          topInset: topInset,
          child: Stack(
            children: [
              Positioned.fill(
                child: AppPageContentTransition(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final maxWidth = AppDesignTokens.of(
                        context,
                      ).readableContentMaxWidth;
                      final horizontalPadding = math.max(
                        16.0,
                        (constraints.maxWidth - maxWidth) / 2,
                      );
                      return ListView.builder(
                        key: const ValueKey<String>(
                          'batch_metadata_results_list',
                        ),
                        padding: EdgeInsets.fromLTRB(
                          horizontalPadding,
                          topInset,
                          horizontalPadding,
                          78 +
                              MediaQuery.paddingOf(context).bottom +
                              MobileOverlayInset.of(context),
                        ),
                        itemCount: visibleIndices?.length ?? total,
                        itemBuilder: (context, listIndex) {
                          final index = visibleIndices?[listIndex] ?? listIndex;
                          final item = session.itemAt(index);
                          final entry = item.entry;
                          final targetKey =
                              AudioLibraryCategorySnapshot.targetKey(
                                entry.target,
                              );
                          final title = display.resolve(
                            workTitle: entry.detail.workTitle.trim().isEmpty
                                ? entry.title
                                : entry.detail.workTitle,
                            folderName: PathDisplay.fileName(
                              entry.target.targetPath,
                              withoutExtension:
                                  !entry.target.isLibraryRootFolder,
                            ),
                          );
                          final isExcluded = item.isExcluded;
                          final isApplied =
                              item.status ==
                              DlsiteMetadataBatchLookupStatus.applied;
                          final cs = Theme.of(context).colorScheme;
                          final isWindows =
                              defaultTargetPlatform == TargetPlatform.windows;
                          void toggleExcluded() {
                            if (!_savingAll && !isApplied) {
                              widget.session.toggleExcluded(index);
                            }
                          }

                          Widget row = Opacity(
                            opacity: isExcluded ? 0.38 : 1.0,
                            child: FileTreeRow(
                              key: ValueKey<String>(
                                'batch_metadata_result_$index',
                              ),
                              minHeight: 48,
                              verticalPadding: 2,
                              titleMaxLines: 2,
                              reserveSubtitleSpace: true,
                              title: title,
                              subtitle: entry.detail.rjCode.isEmpty
                                  ? null
                                  : entry.detail.rjCode,
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _BatchMetadataStatusIcon(
                                    key: ValueKey<String>(
                                      'batch_metadata_status_$index',
                                    ),
                                    status: item.status,
                                    isExcluded: isExcluded,
                                  ),
                                  if (isWindows && !isApplied)
                                    IconButton(
                                      key: ValueKey<String>(
                                        'batch_metadata_exclude_$index',
                                      ),
                                      tooltip: i18n.tr(
                                        isExcluded
                                            ? 'batch_metadata_action_restore'
                                            : 'batch_metadata_action_exclude',
                                      ),
                                      onPressed: _savingAll
                                          ? null
                                          : toggleExcluded,
                                      icon: Icon(
                                        isExcluded
                                            ? Icons.undo_rounded
                                            : Icons.block_rounded,
                                      ),
                                    ),
                                ],
                              ),
                              onTap: isExcluded || isApplied
                                  ? null
                                  : () => _handleItemTap(index),
                            ),
                          );
                          if (isApplied) {
                            return row;
                          }
                          if (isWindows) {
                            return UnifiedContextMenuRegion(
                              key: ValueKey<String>(
                                'batch_metadata_context_$targetKey',
                              ),
                              enabled: !_savingAll,
                              shape: const RoundedRectangleBorder(
                                borderRadius: FileTreeRow.borderRadius,
                              ),
                              buildEntries: () => [
                                if (!isExcluded &&
                                    item.status !=
                                        DlsiteMetadataBatchLookupStatus
                                            .searching)
                                  UnifiedMenuEntry.action(
                                    value: () =>
                                        unawaited(_handleItemTap(index)),
                                    icon: item.isReviewable
                                        ? Icons.rate_review_rounded
                                        : Icons.refresh_rounded,
                                    label: i18n.tr(
                                      item.isReviewable
                                          ? 'dlsite_review_title'
                                          : 'retry',
                                    ),
                                  ),
                                UnifiedMenuEntry.action(
                                  value: toggleExcluded,
                                  icon: isExcluded
                                      ? Icons.undo_rounded
                                      : Icons.block_rounded,
                                  label: i18n.tr(
                                    isExcluded
                                        ? 'batch_metadata_action_restore'
                                        : 'batch_metadata_action_exclude',
                                  ),
                                ),
                              ],
                              child: row,
                            );
                          }
                          final actionLabel = i18n.tr(
                            isExcluded
                                ? 'batch_metadata_action_restore'
                                : 'batch_metadata_action_exclude',
                          );
                          return SwipeRevealCard(
                            key: ValueKey<String>(
                              'batch_metadata_swipe_$targetKey',
                            ),
                            enabled: !_savingAll,
                            shape: const RoundedRectangleBorder(
                              borderRadius: FileTreeRow.borderRadius,
                            ),
                            closedColor: cs.surface,
                            destructive: !isExcluded,
                            primaryActionIcon: isExcluded
                                ? Icons.undo_rounded
                                : Icons.block_rounded,
                            actionLabel: actionLabel,
                            removeTooltip: actionLabel,
                            onRemove: toggleExcluded,
                            child: row,
                          );
                        },
                      ).withWindowsSmoothScroll();
                    },
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: TopPageHeader(
                  key: const ValueKey<String>('batch_metadata_results_header'),
                  topCapsuleChild: Row(
                    spacing: AppSpacing.xs,
                    children: [
                      HeaderFloatingButton(
                        child: AppHeaderBackButton(
                          enabled: !_savingAll,
                          onPressed: _requestClose,
                        ),
                      ),
                      Expanded(
                        child: HeaderTopCapsule(
                          title: i18n.tr('batch_metadata'),
                          leading: Icon(
                            Icons.cloud_download_rounded,
                            color: colorScheme.primary,
                            size: AppPageHeaderMetrics.titleIconSize,
                          ),
                          data: i18n.tr('batch_results_progress', {
                            'done': '$done',
                            'total': '$total',
                            'confirmed': '$confirmed',
                          }),
                          compactData: '$done/$total·$confirmed',
                        ),
                      ),
                    ],
                  ),
                  titleWidget:
                      HeaderSegmentedCategoryBar<DlsiteMetadataBatchFilter>(
                        items: DlsiteMetadataBatchFilter.values,
                        selected: _filter,
                        onSelected: (filter) =>
                            setState(() => _filter = filter),
                        labelBuilder: (filter) =>
                            i18n.tr('batch_filter_${filter.name}'),
                        accentColor: colorScheme.primary,
                      ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: AppSpacing.xs,
                    children: [
                      HeaderFloatingButton(
                        child: IconButton(
                          key: const ValueKey<String>(
                            'batch_metadata_confirm_found',
                          ),
                          icon: const Icon(Icons.done_all_rounded),
                          tooltip: i18n.tr('batch_results_confirm_found'),
                          onPressed:
                              _savingAll || session.exactMatchFoundCount == 0
                              ? null
                              : session.confirmAllMatched,
                        ),
                      ),
                      if (session.failedLookupCount > 0)
                        HeaderFloatingButton(
                          child: IconButton(
                            key: const ValueKey<String>(
                              'batch_metadata_retry_failed',
                            ),
                            icon: const Icon(Icons.refresh_rounded),
                            tooltip: i18n.tr('batch_results_retry_failed'),
                            onPressed: _savingAll
                                ? null
                                : session.retryAllFailed,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Positioned(
                right: 16,
                bottom:
                    16 +
                    MediaQuery.paddingOf(context).bottom +
                    MobileOverlayInset.of(context),
                child: AppPageContentTransition(
                  child: HeaderFloatingActionPill(
                    pillKey: const ValueKey<String>(
                      'batch_metadata_results_done',
                    ),
                    icon: Icons.check_rounded,
                    label: i18n.tr('batch_results_save_count', {
                      'count': widget.session.confirmedCount.toString(),
                    }),
                    loading: _savingAll,
                    onTap: _savingAll || widget.session.hasPendingLookups
                        ? null
                        : _saveAll,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BatchMetadataCompletionDialog extends ConsumerWidget {
  const _BatchMetadataCompletionDialog({required this.result});

  final DlsiteMetadataBatchApplyResult result;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    return AppDialog(
      key: const ValueKey<String>('batch_metadata_completion_dialog'),
      title: i18n.tr('batch_metadata_completion_title'),
      icon: Icons.task_alt_rounded,
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            i18n.tr('batch_metadata_completion_saved', {
              'count': result.savedCount.toString(),
            }),
            key: const ValueKey<String>('batch_metadata_completion_saved'),
          ),
          const SizedBox(height: 8),
          Text(
            i18n.tr('batch_metadata_completion_skipped', {
              'count': result.skippedCount.toString(),
            }),
            key: const ValueKey<String>('batch_metadata_completion_skipped'),
          ),
          const SizedBox(height: 8),
          Text(
            i18n.tr('batch_metadata_completion_failed', {
              'count': result.failedCount.toString(),
            }),
            key: const ValueKey<String>('batch_metadata_completion_failed'),
          ),
        ],
      ),
      actions: AppDialogActions(
        children: [
          AppPrimaryButton(
            key: const ValueKey<String>('batch_metadata_completion_confirm'),
            onPressed: () => Navigator.of(context).pop(),
            label: i18n.tr('confirm'),
          ),
        ],
      ),
    );
  }
}

class _BatchMetadataStatusIcon extends StatelessWidget {
  const _BatchMetadataStatusIcon({
    super.key,
    required this.status,
    this.isExcluded = false,
  });

  final DlsiteMetadataBatchLookupStatus status;
  final bool isExcluded;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    if (isExcluded) {
      final label = i18n.tr('batch_metadata_status_excluded');
      return Tooltip(
        message: label,
        child: Semantics(
          label: label,
          child: Icon(Icons.block_rounded, color: cs.outline, size: 22),
        ),
      );
    }
    if (status == DlsiteMetadataBatchLookupStatus.searching) {
      final label = i18n.tr('batch_metadata_status_searching');
      return Tooltip(
        message: label,
        child: Semantics(
          label: label,
          child: _RotatingBatchMetadataStatusIcon(color: cs.primary),
        ),
      );
    }
    final (IconData icon, Color color, String label) = switch (status) {
      DlsiteMetadataBatchLookupStatus.found => (
        Icons.pending_rounded,
        tokens.warning,
        i18n.tr('batch_metadata_status_found'),
      ),
      DlsiteMetadataBatchLookupStatus.confirmed => (
        Icons.check_circle_rounded,
        tokens.success,
        i18n.tr('batch_metadata_status_confirmed'),
      ),
      DlsiteMetadataBatchLookupStatus.applied => (
        Icons.task_alt_rounded,
        tokens.success,
        i18n.tr('batch_metadata_status_confirmed'),
      ),
      DlsiteMetadataBatchLookupStatus.saveFailed => (
        Icons.error_rounded,
        cs.error,
        i18n.tr('audio_detail_save_failed'),
      ),
      DlsiteMetadataBatchLookupStatus.notFound => (
        Icons.search_off_rounded,
        cs.onSurfaceVariant,
        i18n.tr('batch_metadata_status_not_found'),
      ),
      DlsiteMetadataBatchLookupStatus.failed => (
        Icons.error_outline_rounded,
        cs.error,
        i18n.tr('batch_metadata_status_failed'),
      ),
      DlsiteMetadataBatchLookupStatus.searching => throw StateError(
        'Searching status is handled above.',
      ),
    };
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        child: Icon(icon, color: color, size: 22),
      ),
    );
  }
}

class _RotatingBatchMetadataStatusIcon extends StatefulWidget {
  const _RotatingBatchMetadataStatusIcon({required this.color});

  final Color color;

  @override
  State<_RotatingBatchMetadataStatusIcon> createState() =>
      _RotatingBatchMetadataStatusIconState();
}

class _RotatingBatchMetadataStatusIconState
    extends State<_RotatingBatchMetadataStatusIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: RotationTransition(
      turns: _controller,
      child: Icon(Icons.autorenew_rounded, color: widget.color, size: 22),
    ),
  );
}
