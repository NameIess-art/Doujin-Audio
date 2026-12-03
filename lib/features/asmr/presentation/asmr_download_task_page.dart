import 'asmr_providers.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../application/asmr_download_models.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../settings/presentation/settings_providers.dart';
import 'asmr_download_details_page.dart';

import 'asmr_download_task_card.dart';

class AsmrDownloadTaskPage extends ConsumerStatefulWidget {
  const AsmrDownloadTaskPage({super.key});

  @override
  ConsumerState<AsmrDownloadTaskPage> createState() =>
      _AsmrDownloadTaskPageState();
}

class _AsmrDownloadTaskPageState extends ConsumerState<AsmrDownloadTaskPage> {
  Future<void>? _initialization;
  bool _exitScheduled = false;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  void _initialize() {
    _initialization = ref.read(asmrDownloadManagerProvider)?.initialize();
    // The deferred builder may subscribe after recovery fails; its FutureBuilder
    // still receives that failure and presents retry without an unhandled error.
    _initialization?.ignore();
  }

  void _exitWhenEmpty() {
    if (_exitScheduled || !Navigator.of(context).canPop()) return;
    _exitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _exitScheduled = false;
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      final manager = ref.read(asmrDownloadManagerProvider);
      if (manager != null && !manager.persistedUriReferencesReady) return;
      final taskIds =
          ref.read(asmrDownloadTaskIdsProvider).value ??
          manager?.taskIds ??
          const <String>[];
      if (taskIds.isNotEmpty) return;
      unawaited(Navigator.of(context).maybePop());
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);
    final listPadding = EdgeInsets.fromLTRB(
      16,
      contentTopInset,
      16,
      MediaQuery.paddingOf(context).bottom +
          MobileOverlayInset.of(context) +
          16,
    );
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: PageHeaderInset(
        topInset: contentTopInset,
        child: Stack(
          children: [
            FutureBuilder<void>(
              future: _initialization,
              builder: (context, snapshot) {
                final manager = ref.read(asmrDownloadManagerProvider);
                final recovering =
                    manager != null && !manager.persistedUriReferencesReady;
                final failed =
                    snapshot.connectionState == ConnectionState.done &&
                    snapshot.hasError;
                if (recovering && failed) {
                  return AppPageContentTransition(
                    child: Padding(
                      padding: listPadding,
                      child: OperationStatusBanner(
                        label: i18n.tr('asmr_detail_load_failed'),
                        error: snapshot.error,
                        retryTooltip: i18n.tr('retry'),
                        onRetry: () => setState(_initialize),
                      ),
                    ),
                  );
                }
                return AppPageContentTransition(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final state = ref
                          .watch(asmrDownloadTaskIdsProvider)
                          .value;
                      final taskIds =
                          state ??
                          ref.read(asmrDownloadManagerProvider)?.taskIds ??
                          const <String>[];
                      if (taskIds.isEmpty &&
                          !recovering &&
                          !failed &&
                          isCurrent) {
                        _exitWhenEmpty();
                      }
                      return taskIds.isEmpty
                          ? Center(
                              child: AppEmptyState(
                                icon: Icons.download_done_rounded,
                                title: i18n.tr('asmr_download_no_tasks'),
                                message: i18n.tr('asmr_download_task_title'),
                              ),
                            )
                          : ListView.builder(
                              padding: listPadding,
                              physics: const ClampingScrollPhysics(),
                              itemCount: taskIds.length,
                              itemBuilder: (context, index) {
                                final maxWidth = AppDesignTokens.of(
                                  context,
                                ).readableContentMaxWidth;
                                return Center(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: maxWidth,
                                    ),
                                    child: _DownloadTaskItem(
                                      key: ValueKey(taskIds[index]),
                                      workId: taskIds[index],
                                    ),
                                  ),
                                );
                              },
                            ).withWindowsSmoothScroll();
                    },
                  ),
                );
              },
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                icon: Icons.downloading_rounded,
                iconColor: Theme.of(context).colorScheme.primary,
                leading: const AppHeaderBackButton(),
                title: i18n.tr('asmr_download_task_title'),
                trailing: _AsmrDownloadQueueActions(i18n: i18n),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AsmrDownloadQueueActions extends ConsumerWidget {
  const _AsmrDownloadQueueActions({required this.i18n});

  final AppLanguageProvider i18n;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manager = ref.read(asmrDownloadManagerProvider);
    final ready = ref.watch(coreRuntimeReadyProvider);
    if (manager == null) return const SizedBox.shrink();
    final taskIds =
        ref.watch(asmrDownloadTaskIdsProvider).value ??
        manager.taskIds;
    if (taskIds.isEmpty) return const SizedBox.shrink();

    var hasActive = false;
    var hasResumable = false;
    var hasCompleted = false;
    for (final workId in taskIds) {
      final status = ref.watch(
        asmrDownloadTaskProvider(workId).select((task) => task?.status),
      );
      if (status == null) continue;
      if (status == AsmrDownloadTaskStatus.preparing ||
          status == AsmrDownloadTaskStatus.downloading ||
          status == AsmrDownloadTaskStatus.idle) {
        hasActive = true;
      } else if (status == AsmrDownloadTaskStatus.paused ||
          status == AsmrDownloadTaskStatus.failed) {
        hasResumable = true;
      } else if (status == AsmrDownloadTaskStatus.completed) {
        hasCompleted = true;
      }
    }
    if (!hasActive && !hasResumable && !hasCompleted) {
      return const SizedBox.shrink();
    }

    return HeaderActionPill(
      children: [
        if (hasActive)
          IconButton(
            key: const ValueKey<String>('asmr_download_pause_all'),
            onPressed: ready ? () => unawaited(manager.pauseAllTasks()) : null,
            icon: const Icon(Icons.pause_rounded),
            tooltip: i18n.tr('asmr_download_pause_all'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
        if (hasResumable)
          IconButton(
            key: const ValueKey<String>('asmr_download_resume_all'),
            onPressed: ready
                ? () {
                    for (final workId in List<String>.of(manager.taskIds)) {
                      final status = manager.getTask(workId)?.status;
                      if (status == AsmrDownloadTaskStatus.paused ||
                          status == AsmrDownloadTaskStatus.failed) {
                        unawaited(manager.resumeTask(workId));
                      }
                    }
                  }
                : null,
            icon: const Icon(Icons.play_arrow_rounded),
            tooltip: i18n.tr('asmr_download_resume_all'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
        if (hasCompleted)
          IconButton(
            key: const ValueKey<String>('asmr_download_clear_completed'),
            onPressed: ready
                ? () {
                    for (final workId in List<String>.of(manager.taskIds)) {
                      if (manager.getTask(workId)?.status ==
                          AsmrDownloadTaskStatus.completed) {
                        unawaited(
                          manager.cancelTask(workId, deleteDownloaded: false),
                        );
                      }
                    }
                  }
                : null,
            icon: const Icon(Icons.clear_all_rounded),
            tooltip: i18n.tr('asmr_download_clear_completed'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
      ],
    );
  }
}

class _DownloadTaskItem extends ConsumerWidget {
  const _DownloadTaskItem({super.key, required this.workId});
  final String workId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chrome = ref.watch(
      asmrDownloadTaskProvider(workId).select(
        (task) => task == null
            ? null
            : (
                workKey: task.work.workKey,
                title: task.work.title,
                folderName: task.workFolderName,
                status: task.status,
              ),
      ),
    );
    final manager = ref.read(asmrDownloadManagerProvider);
    final task = ref.read(asmrDownloadTaskProvider(workId));
    if (chrome == null || task == null || manager == null) {
      return const SizedBox.shrink();
    }
    final ready = ref.watch(coreRuntimeReadyProvider);
    ref.watch(appLanguageStateProvider);
    final language = ref.read(appLanguageProviderInstanceProvider);
    final removalKey = UndoableRemovalKey('asmr_download', workId);
    final hidden = ref.watch(isUndoableRemovalHiddenProvider(removalKey));
    return UndoableRemovalTransition(
      hidden: hidden,
      child: AsmrDownloadTaskCard(
        task: task,
        i18n: language,
        workNameDisplay: ref.watch(workNameDisplayProvider),
        progressSection: _DownloadTaskProgressView(workId: workId),
        onOpen: () => Navigator.of(context).push(
          buildAppPageRoute<void>(
            context: context,
            child: AsmrDownloadDetailsPage(workId: workId),
          ),
        ),
        onTogglePause: !ready
            ? null
            : () {
                if (chrome.status == AsmrDownloadTaskStatus.paused ||
                    chrome.status == AsmrDownloadTaskStatus.failed) {
                  manager.resumeTask(workId);
                } else {
                  manager.pauseTask(workId);
                }
              },
        onRemove: !ready
            ? null
            : () async {
                final action = await showAsmrDownloadTaskRemovalMenu(
                  context,
                  title: language.tr('asmr_download_remove_task'),
                  removeEntryLabel: language.tr('asmr_download_remove_entry'),
                  deleteDownloadedLabel: language.tr(
                    'asmr_download_remove_and_delete',
                  ),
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
                await showUndoableRemovalFeedback(
                  context,
                  service: ref.read(undoableRemovalServiceProvider),
                  action: UndoableRemovalAction(
                    key: removalKey,
                    commit: () async {
                      await pausing;
                      if (action == AsmrDownloadTaskRemovalAction.removeEntry) {
                        await manager.cancelTask(
                          workId,
                          deleteDownloaded: false,
                        );
                      } else {
                        await manager.deleteTask(workId);
                      }
                    },
                    undo: () async {
                      await pausing;
                      if (resumeOnUndo &&
                          manager.getTask(workId)?.status ==
                              AsmrDownloadTaskStatus.paused) {
                        await manager.resumeTask(workId);
                      }
                    },
                  ),
                  message: language.tr(
                    action == AsmrDownloadTaskRemovalAction.removeEntry
                        ? 'asmr_download_task_removed'
                        : 'asmr_download_task_removed_and_deleted',
                  ),
                  batchMessage: (count) =>
                      language.tr('items_removed_count', {'count': count}),
                  undoLabel: language.tr('undo'),
                  failureMessage: language.tr('removal_failed'),
                  icon: action == AsmrDownloadTaskRemovalAction.removeEntry
                      ? Icons.remove_circle_outline_rounded
                      : Icons.delete_sweep_rounded,
                );
              },
      ),
    );
  }
}

class _DownloadTaskProgressView extends ConsumerWidget {
  const _DownloadTaskProgressView({required this.workId});

  final String workId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final state = ref.watch(
      asmrDownloadTaskProvider(workId).select(
        (task) => task == null
            ? null
            : (
                status: task.status,
                progress: task.progress,
                downloadedBytes: task.downloadedBytes,
                totalBytes: task.totalBytes,
                hasUnknownFileSizes: task.hasUnknownFileSizes,
                estimatedTotalBytes: task.estimatedTotalBytes,
                retryAttempt: AsmrDownloadTaskCard.highestRetryAttempt(task),
                automaticFileRetryCount: task.automaticFileRetryCount,
                failedFiles: task.failedFiles,
                error: task.error,
              ),
      ),
    );
    if (state == null) return const SizedBox.shrink();
    return AsmrDownloadTaskProgressSection(
      status: state.status,
      progress: state.progress,
      downloadedBytes: state.downloadedBytes,
      totalBytes: state.totalBytes,
      hasUnknownFileSizes: state.hasUnknownFileSizes,
      estimatedTotalBytes: state.estimatedTotalBytes,
      retryAttempt: state.retryAttempt,
      automaticFileRetryCount: state.automaticFileRetryCount,
      failedFiles: state.failedFiles,
      errorMessage: state.error,
      i18n: i18n,
    );
  }
}
