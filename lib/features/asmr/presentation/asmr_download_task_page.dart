import 'asmr_local_index_provider.dart';
import 'asmr_providers.dart';
import '../../../core/media/audio_detail.dart';
import '../../library/presentation/work_detail_actions.dart' show openLocalContainingFolder;
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../application/asmr_download_models.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../settings/presentation/settings_providers.dart';
import 'asmr_download_details_page.dart';
import 'asmr_error_text.dart';

import 'asmr_download_task_card.dart';

class AsmrDownloadTaskPage extends ConsumerStatefulWidget {
  const AsmrDownloadTaskPage({super.key});

  @override
  ConsumerState<AsmrDownloadTaskPage> createState() =>
      _AsmrDownloadTaskPageState();
}

class _AsmrDownloadTaskPageState extends ConsumerState<AsmrDownloadTaskPage> {
  final ScrollController _scrollController = WindowsSmoothScrollController();
  Future<void>? _initialization;
  bool _exitScheduled = false;
  bool? _lastWide;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _syncScrollForColumnChange(bool wide) {
    final previous = _lastWide;
    _lastWide = wide;
    if (previous == null || previous == wide || !_scrollController.hasClients) {
      return;
    }
    final previousOffset = _scrollController.offset;
    if (previousOffset <= 0) return;
    final scaledOffset = previousOffset * (wide ? 0.5 : 2.0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      final target = scaledOffset.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((position.pixels - target).abs() > 0.5) {
        _scrollController.jumpTo(target);
      }
    });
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
    final mediaPadding = MediaQuery.paddingOf(context);
    final listPadding = EdgeInsets.fromLTRB(
      16 + mediaPadding.left,
      contentTopInset,
      16 + mediaPadding.right,
      math.max(mediaPadding.bottom, MobileOverlayInset.of(context)) + 16,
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
                      child: Center(
                        child: AppEmptyState(
                          key: const ValueKey<String>(
                            'asmr_download_task_recovery_error',
                          ),
                          icon: Icons.error_outline_rounded,
                          title: localizedAsmrCatalogErrorText(
                            i18n,
                            snapshot.error,
                          ),
                          actionLabel: i18n.tr('retry'),
                          actionIcon: Icons.refresh_rounded,
                          onAction: () => setState(_initialize),
                        ),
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
                      final visibleTaskIds = <String>[
                        for (final workId in taskIds)
                          if (!ref.watch(
                            isUndoableRemovalHiddenProvider(
                              UndoableRemovalKey('asmr_download', workId),
                            ),
                          ))
                            workId,
                      ];
                      if (taskIds.isEmpty &&
                          !recovering &&
                          !failed &&
                          isCurrent) {
                        _exitWhenEmpty();
                      }
                      return visibleTaskIds.isEmpty
                          ? Padding(
                              padding: listPadding,
                              child: Center(
                                child: AppEmptyState(
                                  icon: Icons.download_done_rounded,
                                  title: i18n.tr('asmr_download_no_tasks'),
                                ),
                              ),
                            )
                          : ScrollActivityGate(
                              deferVisualUpdates: true,
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final wide = constraints.maxWidth >= 900;
                                  _syncScrollForColumnChange(wide);
                                  return _buildTaskList(
                                    context,
                                    wide ? visibleTaskIds : taskIds,
                                    listPadding,
                                    wide: wide,
                                  );
                                },
                              ),
                            );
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

  Widget _buildTaskList(
    BuildContext context,
    List<String> taskIds,
    EdgeInsets padding, {
    required bool wide,
  }) {
    final tokens = AppDesignTokens.of(context);
    final maxWidth = wide
        ? tokens.readableContentMaxWidth
        : tokens.compactContentMaxWidth;
    Widget item(int index) => _DownloadTaskItem(
      key: ValueKey(taskIds[index]),
      workId: taskIds[index],
    );

    return ListView.builder(
      controller: _scrollController,
      padding: padding,
      addAutomaticKeepAlives: false,
      physics: const ClampingScrollPhysics(),
      itemCount: wide ? (taskIds.length + 1) ~/ 2 : taskIds.length,
      itemBuilder: (context, index) {
        final first = wide ? index * 2 : index;
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: AppSpacing.sm,
                    children: [
                      Expanded(child: item(first)),
                      if (first + 1 < taskIds.length)
                        Expanded(child: item(first + 1))
                      else
                        const Spacer(),
                    ],
                  )
                : item(first),
          ),
        );
      },
    ).withWindowsSmoothScroll();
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
    final visibleTaskIds = <String>[
      for (final workId in taskIds)
        if (!ref.watch(
          isUndoableRemovalHiddenProvider(
            UndoableRemovalKey('asmr_download', workId),
          ),
        ))
          workId,
    ];
    if (visibleTaskIds.isEmpty) return const SizedBox.shrink();

    var hasActive = false;
    var hasResumable = false;
    var hasCompleted = false;
    for (final workId in visibleTaskIds) {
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
                    for (final workId in List<String>.of(visibleTaskIds)) {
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
                ? () async {
                    try {
                      await manager.clearCompleted(visibleTaskIds);
                      if (!context.mounted) return;
                      showAppSnackBar(
                        context,
                        i18n.tr('asmr_download_completed_cleared'),
                        tone: AppFeedbackTone.success,
                        icon: Icons.clear_all_rounded,
                      );
                    } catch (_) {
                      if (context.mounted) {
                        showAppSnackBar(
                          context,
                          i18n.tr('operation_failed_retry'),
                          tone: AppFeedbackTone.destructive,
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
        onOpenLocal: () {
          final local = ref.read(asmrLocalIndexProvider)[task.work.workCode];
          if (local == null &&
              Theme.of(context).platform == TargetPlatform.windows) {
            unawaited(openLocalContainingFolder(context, ref, task.workRootPath));
            return;
          }
          final openLocal = ref.read(openLocalAudioDetailActionProvider);
          if (openLocal == null) return;
          unawaited(
            openLocal(
              context,
              local?.target ??
                  AudioDetailTarget.libraryRootFolder(task.workRootPath),
              initialCoverPath: local?.cover,
            ),
          );
        },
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
            : () => promptAndRemoveAsmrDownloadTask(
                context: context,
                ref: ref,
                i18n: language,
                workId: workId,
              ),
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
                bytesPerSecond: task.bytesPerSecond,
                estimatedRemaining: task.estimatedRemaining,
                downloadedBytes: task.downloadedBytes,
                totalBytes: task.totalBytes,
                hasUnknownFileSizes: task.hasUnknownFileSizes,
                estimatedTotalBytes: task.estimatedTotalBytes,
                retryAttempt: AsmrDownloadTaskCard.highestRetryAttempt(task),
                automaticFileRetryCount: task.automaticFileRetryCount,
                processedFiles: task.completedFiles + task.skippedFiles,
                totalFiles: task.totalFiles,
                failedFiles: task.failedFiles,
                error: task.error,
              ),
      ),
    );
    if (state == null) return const SizedBox.shrink();
    return AsmrDownloadTaskProgressSection(
      status: state.status,
      progress: state.progress,
      bytesPerSecond: state.bytesPerSecond,
      estimatedRemaining: state.estimatedRemaining,
      downloadedBytes: state.downloadedBytes,
      totalBytes: state.totalBytes,
      hasUnknownFileSizes: state.hasUnknownFileSizes,
      estimatedTotalBytes: state.estimatedTotalBytes,
      retryAttempt: state.retryAttempt,
      automaticFileRetryCount: state.automaticFileRetryCount,
      processedFiles: state.processedFiles,
      totalFiles: state.totalFiles,
      failedFiles: state.failedFiles,
      errorMessage: state.error,
      i18n: i18n,
    );
  }
}
