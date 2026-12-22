import 'asmr_download_format.dart';
import 'asmr_providers.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../library/presentation/work_image_entry_thumbnail.dart';
import '../../settings/presentation/settings_providers.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../domain/asmr_models.dart';
import '../application/asmr_download_models.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/file_tree_expansion_motion.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';

class AsmrDownloadDetailsPage extends ConsumerStatefulWidget {
  const AsmrDownloadDetailsPage({super.key, required this.workId});

  final String workId;

  @override
  ConsumerState<AsmrDownloadDetailsPage> createState() =>
      _AsmrDownloadDetailsPageState();
}

typedef _DownloadDetailsRow = ({
  AsmrTrackFile node,
  int depth,
  bool emptyFolder,
});

class _AsmrDownloadDetailsPageState
    extends ConsumerState<AsmrDownloadDetailsPage>
    with TickerProviderStateMixin {
  final GlobalKey _headerKey = GlobalKey();
  double _headerHeight = 0;
  bool _headerMeasurementScheduled = false;
  Object? _lastHeaderLayoutKey;
  final Set<String> _collapsedPaths = {};
  List<AsmrTrackFile>? _rowsSource;
  List<_DownloadDetailsRow> _rows = const [];
  Map<Key, int> _rowIndices = const {};
  late final FileTreeExpansionMotion<String, _DownloadDetailsRow> _motion;

  @override
  void initState() {
    super.initState();
    _motion = FileTreeExpansionMotion(this, () {
      if (mounted) setState(() {});
    });
  }

  static const double _minMotionRowHeight = 28;

  int _rowDepth(_DownloadDetailsRow row) =>
      row.depth + (row.emptyFolder ? 1 : 0);

  List<_DownloadDetailsRow> _expandedChildren(AsmrTrackFile node, int depth) {
    if (!node.isFolder || _collapsedPaths.contains(node.relativePath)) {
      return const <_DownloadDetailsRow>[];
    }
    if (node.children.isEmpty) {
      return <_DownloadDetailsRow>[
        (node: node, depth: depth, emptyFolder: true),
      ];
    }
    final result = <_DownloadDetailsRow>[];
    void visit(AsmrTrackFile child, int childDepth) {
      result.add((node: child, depth: childDepth, emptyFolder: false));
      if (!child.isFolder || _collapsedPaths.contains(child.relativePath)) {
        return;
      }
      if (child.children.isEmpty) {
        result.add((node: child, depth: childDepth, emptyFolder: true));
      } else {
        for (final grandChild in child.children) {
          visit(grandChild, childDepth + 1);
        }
      }
    }

    for (final child in node.children) {
      visit(child, depth + 1);
    }
    return result;
  }

  void _toggleFolder(String path) {
    setState(() {
      final index = _rowIndices[ValueKey<String>('asmr_download_node_row_$path')];
      final opening = _collapsedPaths.remove(path);
      if (!opening) _collapsedPaths.add(path);
      List<_DownloadDetailsRow>? outgoing;
      if (index != null && index < _rows.length) {
        final row = _rows[index];
        outgoing = replaceFileTreeDescendants<_DownloadDetailsRow, Key>(
          _rows,
          _rowIndices,
          parent: index,
          keyOf: _rowKey,
          depthOf: _rowDepth,
          children: opening
              ? _expandedChildren(row.node, row.depth)
              : const <_DownloadDetailsRow>[],
          outgoingRowLimit: opening
              ? 0
              : FileTreeExpansionMotion.outgoingRowLimit(
                  context,
                  _minMotionRowHeight,
                ),
        );
      } else {
        outgoing = opening ? null : _rows;
        _rowsSource = null;
      }
      if (!MediaQuery.disableAnimationsOf(context)) {
        _motion.start(path, outgoing: outgoing);
      } else {
        _motion.finish();
      }
    });
  }

  Key _rowKey(_DownloadDetailsRow row) => ValueKey<String>(
    'asmr_download_${row.emptyFolder ? "empty" : "node"}_row_${row.node.relativePath}',
  );

  Map<Key, int> _indicesFor(List<_DownloadDetailsRow> rows) => {
    for (var index = 0; index < rows.length; index++)
      _rowKey(rows[index]): index,
  };

  void _ensureRows(List<AsmrTrackFile> roots) {
    if (identical(_rowsSource, roots)) return;
    if (_rowsSource != null) _motion.finish();
    final rows = <_DownloadDetailsRow>[];
    void visit(AsmrTrackFile node, int depth) {
      rows.add((node: node, depth: depth, emptyFolder: false));
      if (!node.isFolder || _collapsedPaths.contains(node.relativePath)) return;
      if (node.children.isEmpty) {
        rows.add((node: node, depth: depth, emptyFolder: true));
      } else {
        for (final child in node.children) {
          visit(child, depth + 1);
        }
      }
    }

    for (final root in japaneseAsmrContentRoots(roots)) {
      visit(root, 0);
    }
    _rowsSource = roots;
    _rows = rows;
    _rowIndices = _indicesFor(rows);
  }

  @override
  void didUpdateWidget(covariant AsmrDownloadDetailsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workId != widget.workId) {
      _motion.finish();
      _collapsedPaths.clear();
      _rowsSource = null;
      _rows = const [];
      _rowIndices = const {};
      _headerHeight = 0;
      _lastHeaderLayoutKey = null;
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  void _scheduleHeaderMeasurement(Object layoutKey) {
    if (_headerHeight > 0 && _lastHeaderLayoutKey == layoutKey) return;
    _lastHeaderLayoutKey = layoutKey;
    if (_headerMeasurementScheduled) return;
    _headerMeasurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _headerMeasurementScheduled = false;
      if (!mounted) return;
      final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) return;
      final h = box.size.height;
      if (h > 0 && (_headerHeight == 0 || (h - _headerHeight).abs() > 0.5)) {
        setState(() => _headerHeight = h);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final display = ref.watch(workNameDisplayProvider);
    final structure = ref.watch(
      asmrDownloadTaskProvider(widget.workId).select(
        (task) => task == null
            ? null
            : (
                title: display.resolve(
                  workTitle: task.work.title,
                  folderName: task.workFolderName,
                ),
                roots: task.selectedRoots,
              ),
      ),
    );
    final downloadManager = ref.read(asmrDownloadManagerProvider);
    final coreReady = ref.watch(coreRuntimeReadyProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );

    ({double left, double right}) horizontalInsetsFor(double availableWidth) {
      final minLeft = 16.0 + mediaPadding.left;
      final minRight = 16.0 + mediaPadding.right;
      final extra = math.max(
        0.0,
        (availableWidth -
                minLeft -
                minRight -
                tokens.readableContentMaxWidth) /
            2,
      );
      return (left: minLeft + extra, right: minRight + extra);
    }

    if (structure == null) {
      _motion.finish();
      _rowsSource = null;
      _rows = const [];
      _rowIndices = const {};
      _collapsedPaths.clear();
      final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);
      final insets = horizontalInsetsFor(mediaSize.width);
      return Scaffold(
        backgroundColor: cs.surface,
        body: PageHeaderInset(
          topInset: contentTopInset,
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    insets.left,
                    contentTopInset,
                    insets.right,
                    bottomInset,
                  ),
                  child: AppPageContentTransition(
                    child: AppEmptyState(
                      icon: Icons.info_outline_rounded,
                      title: i18n.tr('asmr_download_task_not_found'),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: TopPageHeader(
                  icon: Icons.info_outline_rounded,
                  iconColor: cs.primary,
                  leading: const AppHeaderBackButton(),
                  title: i18n.tr('asmr_download_details_title'),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final tracks = structure.roots;
    final compactViewport = mediaSize.height < 520;
    final mediaTopPadding = mediaPadding.top;

    if (!compactViewport) {
      _scheduleHeaderMeasurement((
        structure.title,
        mediaSize.width,
        mediaPadding.left,
        mediaPadding.right,
        mediaTopPadding,
        MediaQuery.textScalerOf(context),
        i18n.language,
      ));
    }

    final defaultHeaderHeight = mediaTopPadding + 140.0;
    final effectiveHeaderHeight = _headerHeight > 0
        ? _headerHeight
        : defaultHeaderHeight;
    final listTopPadding = compactViewport
        ? AppPageHeaderMetrics.contentTopInset(context)
        : effectiveHeaderHeight + AppPageHeaderMetrics.firstContentSpacing;

    final summaryCard = HeaderFloatingSurface(
      key: const ValueKey<String>('asmr_download_work_title'),
      height: null,
      radius: tokens.radiusSection,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            structure.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: cs.onSurface,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          _AsmrDownloadDetailsTotals(workId: widget.workId, i18n: i18n),
        ],
      ),
    );

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: ScrollActivityGate(
        child: PageHeaderInset(
          topInset: listTopPadding,
          child: Stack(
          children: [
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final insets = horizontalInsetsFor(constraints.maxWidth);
                  return AppPageContentTransition.deferred(
                    placeholder: FileTreeSkeleton(
                      padding: EdgeInsets.fromLTRB(
                        insets.left,
                        listTopPadding,
                        insets.right,
                        bottomInset + 16,
                      ),
                    ),
                    builder: (context) {
                      _ensureRows(tracks);
                      final rows = _motion.project(
                        context,
                        _rows,
                        parentIndex: (rows, path) {
                          if (identical(rows, _rows)) {
                            return _rowIndices[ValueKey(
                              'asmr_download_node_row_$path',
                            )];
                          }
                          final index = rows.indexWhere(
                            (row) =>
                                !row.emptyFolder &&
                                row.node.relativePath == path,
                          );
                          return index < 0 ? null : index;
                        },
                        // An empty notice aligns with its header, but moves as a child.
                        depth: (row) => row.depth + (row.emptyFolder ? 1 : 0),
                        minRowHeight: 28,
                      );
                      final indices = identical(rows, _rows)
                          ? _rowIndices
                          : _indicesFor(rows);
                      return CustomScrollView(
                        physics: const ClampingScrollPhysics(),
                        slivers: [
                          if (compactViewport)
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                insets.left,
                                listTopPadding,
                                insets.right,
                                AppPageHeaderMetrics.firstContentSpacing,
                              ),
                              sliver: SliverToBoxAdapter(child: summaryCard),
                            ),
                          if (tracks.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  insets.left,
                                  compactViewport ? 0 : listTopPadding,
                                  insets.right,
                                  bottomInset,
                                ),
                                child: AppEmptyState(
                                  icon: Icons.folder_open_rounded,
                                  title: i18n.tr(
                                    'asmr_download_no_files_selected',
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                insets.left,
                                compactViewport ? 0 : listTopPadding,
                                insets.right,
                                bottomInset + 16,
                              ),
                              sliver: SliverList.builder(
                                itemCount: rows.length,
                                findChildIndexCallback: (key) => indices[key],
                                itemBuilder: (context, index) {
                                  final row = rows[index];
                                  final node = row.node;
                                  final rowAvailableWidth = math.max(
                                    0.0,
                                    constraints.maxWidth -
                                        insets.left -
                                        insets.right,
                                  );
                                  final Widget tile;
                                  if (row.emptyFolder) {
                                    tile = FileTreeRow(
                                      title: i18n.tr(
                                        'asmr_download_empty_folder',
                                      ),
                                      depth: row.depth,
                                      minHeight: 28,
                                      availableWidth: rowAvailableWidth,
                                      leading: const SizedBox(
                                        width: WorkImageEntryThumbnail.size,
                                      ),
                                      titleColor: cs.onSurfaceVariant,
                                    );
                                  } else if (node.isFolder) {
                                    final expanded = !_collapsedPaths.contains(
                                      node.relativePath,
                                    );
                                    final accent = Theme.of(
                                      context,
                                    ).colorScheme.primary;
                                    tile = Semantics(
                                      expanded: expanded,
                                      child: FileTreeRow(
                                        title: node.title,
                                        titleMaxLines: 2,
                                        depth: row.depth,
                                        isFolder: true,
                                        availableWidth: rowAvailableWidth,
                                        onTap: () =>
                                            _toggleFolder(node.relativePath),
                                        leading: asmrDownloadFileLeading(
                                          context,
                                          node,
                                          expanded: expanded,
                                          slotWidth:
                                              WorkImageEntryThumbnail.size,
                                        ),
                                        trailing: FileTreeExpansionArrow(
                                          expanded: expanded,
                                          color: expanded
                                              ? accent
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                    );
                                  } else {
                                    tile = _AsmrDownloadDetailsFileTile(
                                      node: node,
                                      depth: row.depth,
                                      availableWidth: rowAvailableWidth,
                                      workId: widget.workId,
                                      i18n: i18n,
                                      onRetryFile:
                                          downloadManager == null || !coreReady
                                          ? null
                                          : (relativePath) =>
                                                downloadManager.retryFailedFile(
                                                  widget.workId,
                                                  relativePath,
                                                ),
                                    );
                                  }
                                  return _motion.wrap(
                                    index,
                                    tile,
                                    key: _rowKey(row),
                                  );
                                },
                              ),
                            ),
                        ],
                      ).withWindowsSmoothScroll();
                    },
                  );
                },
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                key: _headerKey,
                icon: Icons.info_outline_rounded,
                iconColor: Theme.of(context).colorScheme.primary,
                leading: const AppHeaderBackButton(),
                title: i18n.tr('asmr_download_details_title'),
                trailing: downloadManager == null
                    ? null
                    : _AsmrDownloadDetailsHeaderActions(
                        workId: widget.workId,
                        i18n: i18n,
                        coreReady: coreReady,
                      ),
                additionalChild: compactViewport
                    ? null
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final insets = horizontalInsetsFor(
                            constraints.maxWidth,
                          );
                          return Padding(
                            padding: EdgeInsets.fromLTRB(
                              insets.left,
                              6,
                              insets.right,
                              0,
                            ),
                            child: summaryCard,
                          );
                        },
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

enum AsmrDownloadTaskRemovalAction { removeEntry, deleteDownloaded }

Future<void> promptAndRemoveAsmrDownloadTask({
  required BuildContext context,
  required WidgetRef ref,
  required AppLanguageProvider i18n,
  required String workId,
  bool popOnSchedule = false,
}) async {
  final manager = ref.read(asmrDownloadManagerProvider);
  if (manager == null) return;
  final action = await showAsmrDownloadTaskRemovalMenu(
    context,
    title: i18n.tr('asmr_download_remove_task'),
    removeEntryLabel: i18n.tr('asmr_download_remove_entry'),
    deleteDownloadedLabel: i18n.tr('asmr_download_remove_and_delete'),
  );
  if (!context.mounted || action == null) return;
  final currentTask = manager.getTask(workId);
  if (currentTask == null) return;
  final resumeOnUndo =
      currentTask.isActive ||
      currentTask.status == AsmrDownloadTaskStatus.idle;
  // Pausing drains transfers and persistence. Show undo immediately;
  // both outcomes still wait for that work before changing the task.
  final pausing = manager.pauseTask(workId);
  pausing.ignore();
  final removeEntry = action == AsmrDownloadTaskRemovalAction.removeEntry;
  final navigator = popOnSchedule ? Navigator.of(context) : null;
  final feedback = showUndoableRemovalFeedback(
    context,
    service: ref.read(undoableRemovalServiceProvider),
    action: UndoableRemovalAction(
      key: UndoableRemovalKey('asmr_download', workId),
      commit: () async {
        await pausing;
        if (removeEntry) {
          await manager.cancelTask(workId, deleteDownloaded: false);
        } else {
          await manager.deleteTask(workId);
        }
      },
      undo: () async {
        await pausing;
        if (resumeOnUndo &&
            manager.getTask(workId)?.status == AsmrDownloadTaskStatus.paused) {
          await manager.resumeTask(workId);
        }
      },
    ),
    message: i18n.tr(
      removeEntry
          ? 'asmr_download_task_removed'
          : 'asmr_download_task_removed_and_deleted',
    ),
    batchMessage: (count) => i18n.tr('items_removed_count', {'count': count}),
    undoLabel: i18n.tr('undo'),
    failureMessage: i18n.tr('removal_failed'),
    icon: removeEntry
        ? Icons.remove_circle_outline_rounded
        : Icons.delete_sweep_rounded,
  );
  if (navigator != null) {
    unawaited(feedback);
    if (navigator.canPop()) unawaited(navigator.maybePop());
  } else {
    await feedback;
  }
}

Future<AsmrDownloadTaskRemovalAction?> showAsmrDownloadTaskRemovalMenu(
  BuildContext context, {
  required String title,
  required String removeEntryLabel,
  required String deleteDownloadedLabel,
}) {
  return AppBottomSheet.show<AsmrDownloadTaskRemovalAction>(
    context: context,
    builder: (sheetContext) {
      final cs = Theme.of(sheetContext).colorScheme;
      return Padding(
        padding: AppBottomSheet.bottomPadding,
        child: Theme(
          data: AppEntryInkWell.entryTheme(sheetContext),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: AppBottomSheet.headerPadding,
                child: AppBottomSheetHeader(
                  icon: Icons.delete_outline_rounded,
                  title: title,
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: AppBottomSheet.horizontalPadding,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        key: const ValueKey<String>(
                          'asmr_download_remove_entry_option',
                        ),
                        leading: Icon(
                          Icons.remove_circle_outline_rounded,
                          color: cs.primary,
                        ),
                        title: Text(removeEntryLabel),
                        onTap: () {
                          unawaited(
                            AppInteractionFeedback.trigger(
                              AppInteractionFeedbackType.destructive,
                            ),
                          );
                          Navigator.of(
                            sheetContext,
                          ).pop(AsmrDownloadTaskRemovalAction.removeEntry);
                        },
                      ),
                      ListTile(
                        key: const ValueKey<String>(
                          'asmr_download_delete_downloaded_option',
                        ),
                        leading: Icon(
                          Icons.delete_forever_rounded,
                          color: cs.error,
                        ),
                        title: Text(
                          deleteDownloadedLabel,
                          style: TextStyle(color: cs.error),
                        ),
                        onTap: () {
                          unawaited(
                            AppInteractionFeedback.trigger(
                              AppInteractionFeedbackType.destructive,
                            ),
                          );
                          Navigator.of(
                            sheetContext,
                          ).pop(AsmrDownloadTaskRemovalAction.deleteDownloaded);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _AsmrDownloadDetailsHeaderActions extends ConsumerWidget {
  const _AsmrDownloadDetailsHeaderActions({
    required this.workId,
    required this.i18n,
    required this.coreReady,
  });

  final String workId;
  final AppLanguageProvider i18n;
  final bool coreReady;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.read(asmrDownloadManagerProvider);
    final status = ref.watch(
      asmrDownloadTaskProvider(workId).select((task) => task?.status),
    );
    if (manager == null || status == null) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return HeaderActionPill(
      children: [
        if (status != AsmrDownloadTaskStatus.completed)
          IconButton(
            key: const ValueKey<String>('asmr_download_details_toggle_pause'),
            onPressed: !coreReady
                ? null
                : () {
                    if (status == AsmrDownloadTaskStatus.paused ||
                        status == AsmrDownloadTaskStatus.failed) {
                      unawaited(manager.resumeTask(workId));
                    } else {
                      unawaited(manager.pauseTask(workId));
                    }
                  },
            icon: Icon(
              status == AsmrDownloadTaskStatus.failed
                  ? Icons.refresh_rounded
                  : status == AsmrDownloadTaskStatus.paused
                  ? Icons.play_arrow_rounded
                  : Icons.pause_rounded,
              color: status == AsmrDownloadTaskStatus.failed ? cs.error : null,
            ),
            tooltip: status == AsmrDownloadTaskStatus.failed
                ? i18n.tr('retry')
                : status == AsmrDownloadTaskStatus.paused
                ? i18n.tr('resume')
                : i18n.tr('pause'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
        IconButton(
          key: const ValueKey<String>('asmr_download_details_remove_task'),
          onPressed: !coreReady
              ? null
              : () => promptAndRemoveAsmrDownloadTask(
                  context: context,
                  ref: ref,
                  i18n: i18n,
                  workId: workId,
                  popOnSchedule: true,
                ),
          icon: Icon(Icons.delete_outline_rounded, color: cs.error),
          tooltip: i18n.tr('asmr_download_remove_task'),
          iconSize: 20,
          padding: EdgeInsets.zero,
          constraints: HeaderActionPill.buttonConstraints,
        ),
      ],
    );
  }
}

class _AsmrDownloadDetailsTotals extends ConsumerWidget {
  const _AsmrDownloadDetailsTotals({required this.workId, required this.i18n});

  final String workId;
  final AppLanguageProvider i18n;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final totals = ref.watch(
      asmrDownloadTaskProvider(workId).select(
        (task) => (
          total: task?.totalBytes ?? 0,
          downloaded: task?.downloadedBytes ?? 0,
          unknown: task?.hasUnknownFileSizes ?? false,
          estimate: task?.estimatedTotalBytes,
        ),
      ),
    );
    final downloaded =
        !totals.unknown && totals.total > 0 && totals.downloaded > totals.total
        ? totals.total
        : totals.downloaded;
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(Icons.sd_storage_rounded, size: 16, color: cs.onSurfaceVariant),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '${formatMediaFileSize(downloaded)} / ${formatAsmrDownloadTotalSize(total: totals.total, unknown: totals.unknown, unknownLabel: i18n.tr('asmr_download_size_unknown'), estimate: totals.estimate)}',
            key: const ValueKey<String>('asmr_download_total_bytes'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _AsmrDownloadDetailsFileTile extends ConsumerWidget {
  const _AsmrDownloadDetailsFileTile({
    required this.node,
    required this.depth,
    required this.availableWidth,
    required this.workId,
    required this.i18n,
    required this.onRetryFile,
  });

  static final RegExp _pathSeparatorPattern = RegExp(r'[\\/]');

  final AsmrTrackFile node;
  final int depth;
  final double availableWidth;
  final String workId;
  final AppLanguageProvider i18n;
  final Future<bool> Function(String relativePath)? onRetryFile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(
      asmrDownloadTaskProvider(workId).select((task) {
        final total = task?.fileTotalBytes[node.relativePath] ?? node.size;
        final downloaded = task?.fileDownloadedBytes[node.relativePath] ?? 0;
        final completed =
            task?.status == AsmrDownloadTaskStatus.completed ||
            (task?.completedFilePaths.contains(node.relativePath) ?? false) ||
            (total > 0 && downloaded >= total);
        return (
          outputName:
              task?.actualOutputPaths[node.relativePath]
                  ?.split(_pathSeparatorPattern)
                  .last ??
              node.title,
          total: total,
          estimate: total <= 0
              ? task?.estimateFileTotalBytes(node.relativePath)
              : null,
          downloaded: downloaded,
          completed: completed,
          fraction: completed
              ? 1.0
              : task?.fileProgressFractions[node.relativePath],
          retryAttempt: task?.isActive == true && !completed
              ? task?.fileRetryAttempts[node.relativePath]
              : null,
          retryMaximum: task?.automaticFileRetryCount ?? 0,
          failed: task?.failedFilePaths.contains(node.relativePath) ?? false,
          retrying:
              task?.manuallyRetryingFilePaths.contains(node.relativePath) ??
              false,
          paused: task?.status == AsmrDownloadTaskStatus.paused,
          downloading: task?.status == AsmrDownloadTaskStatus.downloading,
          canRetry:
              task?.status == AsmrDownloadTaskStatus.downloading ||
              task?.status == AsmrDownloadTaskStatus.failed,
        );
      }),
    );
    final total = state.total;
    final downloaded = state.downloaded;
    final retryAttempt = state.retryAttempt;
    final isFileFailed = state.failed;
    final isManualRetrying = state.retrying;
    final canRetryFile = onRetryFile != null && state.canRetry;
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final progressColor = switch (state) {
      _ when state.completed => tokens.success,
      _ when isManualRetrying || retryAttempt != null => tokens.warning,
      _ when isFileFailed => cs.error,
      _ when state.paused => tokens.warning,
      _ => cs.primary,
    };
    final double? progress = state.fraction ??
        (total > 0
            ? (downloaded / total).clamp(0.0, 1.0)
            : (state.downloading &&
                      !state.completed &&
                      !isFileFailed &&
                      downloaded > 0
                  ? null
                  : 0.0));

    final rowHeight = FileTreeRow.layoutHeight(
      context,
      minHeight: 52,
      reserveSubtitleSpace: true,
      verticalPadding: 4,
    );
    final thumbnailInset = math.max(
      6.0,
      (rowHeight - WorkImageEntryThumbnail.size) / 2,
    );
    return FileTreeRow(
      title: state.outputName,
      titleColor: isFileFailed && !isManualRetrying ? cs.error : null,
      minHeight: 52,
      verticalPadding: 4,
      depth: depth,
      availableWidth: availableWidth,
      horizontalPadding: thumbnailInset,
      leading: SizedBox(
        width: WorkImageEntryThumbnail.size,
        child: Center(child: asmrDownloadFileLeading(context, node)),
      ),
      subtitleWidget: Row(
        children: [
          if (progress != null) ...[
            Flexible(
              child: SizedBox(
                width: math.min(availableWidth * 0.2, 104.0),
                child: LinearProgressIndicator(
                  borderRadius: BorderRadius.circular(tokens.radiusCapsule),
                  value: progress,
                  minHeight: 4,
                  color: progressColor,
                  backgroundColor: progressColor.withValues(alpha: 0.2),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            flex: 2,
            child: Text(
              retryAttempt == null
                  ? '${formatMediaFileSize(downloaded)} / ${formatAsmrDownloadTotalSize(total: total, unknown: total <= 0, unknownLabel: i18n.tr('asmr_download_size_unknown'), estimate: state.estimate)}'
                  : i18n.tr('asmr_download_status_retrying', {
                      'attempt': retryAttempt,
                      'max': state.retryMaximum,
                    }),
              key: retryAttempt == null
                  ? null
                  : ValueKey<String>(
                      'asmr_download_retry_${node.relativePath}',
                    ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: progressColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      trailing: progress == null && !isManualRetrying
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: progressColor,
              ),
            )
          : isManualRetrying
          ? SizedBox.square(
              key: ValueKey<String>(
                'asmr_download_manual_retrying_${node.relativePath}',
              ),
              dimension: 44,
              child: Center(
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: progressColor,
                  ),
                ),
              ),
            )
          : isFileFailed
          ? SizedBox.square(
              dimension: 44,
              child: IconButton(
                key: ValueKey<String>(
                  'asmr_download_manual_retry_${node.relativePath}',
                ),
                style: appIconButtonStyle(
                  IconButton.styleFrom(
                    minimumSize: const Size.square(44),
                    maximumSize: const Size.square(44),
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.refresh_rounded),
                iconSize: 22,
                color: state.paused ? cs.onSurfaceVariant : cs.error,
                tooltip: state.paused
                    ? i18n.tr('asmr_download_paused_retry_hint')
                    : i18n.tr('retry'),
                onPressed: canRetryFile
                    ? () => unawaited(onRetryFile!(node.relativePath))
                    : null,
              ),
            )
          : null,
    );
  }
}
