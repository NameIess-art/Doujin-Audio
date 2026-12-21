import 'asmr_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/app_buttons.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../domain/asmr_models.dart';
import '../application/asmr_download_models.dart';
import '../application/asmr_download_selection.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/top_page_header.dart';
import 'asmr_download_summary_card.dart';
import 'asmr_download_selection_tree.dart';
import 'asmr_download_task_page.dart';
export 'asmr_download_task_page.dart';

enum AsmrDownloadPageResult { added, skipped, canceled }

class AsmrDownloadPage extends ConsumerStatefulWidget {
  const AsmrDownloadPage({
    super.key,
    this.work,
    this.initialRjCode,
    this.batchIndex,
    this.batchTotal,
    this.customDestinationRoot,
    this.customWorkFolderName,
    this.customTreeLoader,
  }) : assert(
         work != null || initialRjCode != null,
         'Either work or initialRjCode must be provided',
       );

  final AsmrWork? work;
  final String? initialRjCode;
  final int? batchIndex;
  final int? batchTotal;
  final String? customDestinationRoot;
  final String? customWorkFolderName;
  final Future<List<AsmrTrackFile>> Function()? customTreeLoader;

  @override
  ConsumerState<AsmrDownloadPage> createState() => _AsmrDownloadPageState();
}

class _AsmrDownloadPageState extends ConsumerState<AsmrDownloadPage> {
  final ValueNotifier<int> _selectionRevision = ValueNotifier<int>(0);
  AsmrDownloadSelectionModel? _selection;
  String? _destinationRoot;
  AsmrWork? _work;
  bool _loading = true;
  bool _starting = false;
  bool _choosingDestination = false;
  Object? _bootstrapError;
  VoidCallback? _pendingBootstrapCommit;
  ModalRoute<dynamic>? _route;
  ValueListenable<TickerModeData>? _tickerMode;
  late final String _bootstrapCommitKey =
      'asmr_download_bootstrap_${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    _work = widget.work;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_bootstrap());
    });
  }

  void _scheduleBootstrapCommit() {
    if (_pendingBootstrapCommit == null ||
        _tickerMode?.value.enabled != true ||
        _route?.isCurrent == false) {
      return;
    }
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _bootstrapCommitKey,
            structural: true,
      allowDuringScroll: true,
      commit: () {
        if (!mounted ||
            _tickerMode?.value.enabled != true ||
            _route?.isCurrent == false) {
          return;
        }
        final commit = _pendingBootstrapCommit;
        _pendingBootstrapCommit = null;
        commit?.call();
      },
    );
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_bootstrapCommitKey);
    _pendingBootstrapCommit = null;
    _selectionRevision.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    var destinationMissing = false;
    try {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final libraryController = ref.read(asmrLibraryControllerProvider);
      final downloadManager = ref.read(asmrDownloadManagerProvider);
      final settings = ref.read(settingsRepositoryProvider);
      final result = await ref
          .read(uiOperationServiceProvider)
          .run<
            ({
              AsmrDownloadSelectionModel selection,
              String? destinationRoot,
              AsmrWork work,
            })
          >(
            scope: UiOperationScope.asmrDownloadInit,
            labelKey: 'asmr_download_title',
            task: (_) async {
              if (downloadManager == null ||
                  (widget.customTreeLoader == null &&
                      libraryController == null)) {
                throw StateError('ASMR services are not configured.');
              }
              var work = _work;
              if (work == null) {
                final rjCode = widget.initialRjCode?.trim();
                if (rjCode == null || rjCode.isEmpty) {
                  throw StateError('No RJ code provided');
                }
                work = await libraryController!.findWorkByRjCode(rjCode);
                if (work == null) {
                  throw StateError(
                    i18n.tr('audio_detail_asmr_work_not_found', {'rj': rjCode}),
                  );
                }
                if (mounted) {
                  setState(() => _work = work);
                }
              }

              final tree = widget.customTreeLoader != null
                  ? await widget.customTreeLoader!()
                  : await libraryController!.ensureTrackTree(work);
              await downloadManager.initialize();
              final customRoot = widget.customDestinationRoot?.trim();
              final isCustom = customRoot != null && customRoot.isNotEmpty;

              final String? targetRoot;
              if (isCustom) {
                targetRoot = customRoot;
              } else {
                targetRoot = settings.asmrDownloadDestinationRoot;
              }

              destinationMissing =
                  !isCustom &&
                  targetRoot != null &&
                  targetRoot.trim().isNotEmpty &&
                  !await downloadManager.destinationExists(targetRoot);
              return (
                selection: await AsmrDownloadSelectionModel.prepareForWork(
                  work,
                  tree,
                ),
                destinationRoot: destinationMissing ? null : targetRoot,
                work: work,
              );
            },
          );
      if (!mounted) return;
      _pendingBootstrapCommit = () {
        setState(() {
          _work = result.work;
          _selection = result.selection;
          _destinationRoot = result.destinationRoot;
          _loading = false;
          _bootstrapError = null;
        });
        if (destinationMissing) {
          final i18n = ref.read(appLanguageProviderInstanceProvider);
          showAppSnackBar(
            context,
            i18n.tr('asmr_download_path_missing'),
            tone: AppFeedbackTone.warning,
            icon: Icons.folder_off_rounded,
          );
        }
      };
      _scheduleBootstrapCommit();
    } catch (error) {
      if (!mounted) return;
      _pendingBootstrapCommit = () {
        setState(() {
          _bootstrapError = error;
          _loading = false;
        });
      };
      _scheduleBootstrapCommit();
    }
  }

  Future<void> _chooseDestination() async {
    if (_choosingDestination) return;
    final route = _route;
    final downloadManager = ref.read(asmrDownloadManagerProvider);
    if (downloadManager == null) return;
    final settings = ref.read(settingsRepositoryProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    setState(() => _choosingDestination = true);
    try {
      final folder = await downloadManager.pickDestinationFolder(
        dialogTitle: i18n.tr('asmr_download_choose_path'),
      );
      if (!mounted ||
          route?.isCurrent != true ||
          folder == null ||
          folder.trim().isEmpty) {
        return;
      }
      if (widget.customDestinationRoot == null) {
        await settings.setAsmrDownloadDestinationRoot(folder);
      }
      if (!mounted || route?.isCurrent != true) return;
      setState(() => _destinationRoot = folder.trim());
    } catch (_) {
      if (!mounted || route?.isCurrent != true) return;
      showAppSnackBar(
        context,
        i18n.tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _choosingDestination = false);
    }
  }

  void _refreshSelection() {
    if (!mounted) return;
    _selectionRevision.value++;
  }

  void _openDownloadTasks() {
    if (!mounted) return;
    Navigator.of(context).push(
      buildAppPageRoute<void>(
        context: context,
        child: const AsmrDownloadTaskPage(),
      ),
    );
  }

  Future<void> _startDownload() async {
    final work = _work;
    final selection = _selection;
    if (work == null || selection == null) return;
    if (_starting || _choosingDestination) return;
    final route = _route;

    final primaryColor = Theme.of(context).colorScheme.primary;
    final downloadManager = ref.read(asmrDownloadManagerProvider);
    if (downloadManager == null) return;
    final settings = ref.read(settingsRepositoryProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final task = downloadManager.getTask(work.workKey);
    if (task != null &&
        task.status != AsmrDownloadTaskStatus.completed &&
        task.status != AsmrDownloadTaskStatus.failed) {
      showAppSnackBar(
        context,
        i18n.tr('asmr_download_task_running'),
        icon: Icons.downloading_rounded,
        iconColor: primaryColor,
        actionLabel: i18n.tr('asmr_download_view_tasks'),
        onAction: _openDownloadTasks,
      );
      return;
    }

    final selectedRoots = selection.selectedDownloadRoots();
    if (selectedRoots.isEmpty) {
      showAppSnackBar(
        context,
        i18n.tr('asmr_download_select_required'),
        tone: AppFeedbackTone.warning,
        icon: Icons.check_box_outline_blank_rounded,
      );
      return;
    }

    setState(() {
      _starting = true;
    });
    try {
      var destination = _destinationRoot?.trim();
      if (destination == null || destination.isEmpty) {
        await _chooseDestination();
        destination = _destinationRoot?.trim();
        if (!mounted ||
            route?.isCurrent != true ||
            destination == null ||
            destination.isEmpty) {
          return;
        }
      }
      final destinationExists = await downloadManager.destinationExists(
        destination,
      );
      if (!mounted || route?.isCurrent != true) return;
      if (!destinationExists) {
        setState(() {
          _destinationRoot = null;
        });
        showAppSnackBar(
          context,
          i18n.tr('asmr_download_path_missing'),
          tone: AppFeedbackTone.warning,
          icon: Icons.folder_off_rounded,
        );
        await _chooseDestination();
        destination = _destinationRoot?.trim();
        if (!mounted ||
            route?.isCurrent != true ||
            destination == null ||
            destination.isEmpty) {
          return;
        }
      }

      await ref
          .read(uiOperationServiceProvider)
          .run<void>(
            scope: UiOperationScope.asmrDownloadStart,
            labelKey: 'asmr_download_starting',
            task: (_) async {
              await ref.read(audioRuntimeCoordinatorProvider).start();
              await downloadManager.startDownload(
                work: work,
                selectedRoots: selectedRoots,
                destinationRoot: destination!,
                conflictPolicy: settings.asmrDownloadConflictPolicy,
                saveMetadata: settings.asmrDownloadSaveMetadata,
                saveCover: settings.asmrDownloadSaveCover,
                automaticFileRetryCount: settings.asmrDownloadRetryCount,
                folderNameFields: settings.asmrDownloadFolderNameFields,
                customWorkFolderName: widget.customWorkFolderName,
              );
            },
          );
      if (!mounted || route?.isCurrent != true) return;
      showAppSnackBar(
        context,
        i18n.tr('asmr_download_added_to_list'),
        tone: AppFeedbackTone.success,
        icon: Icons.checklist_rounded,
      );
      unawaited(Navigator.of(context).maybePop(AsmrDownloadPageResult.added));
    } catch (_) {
      if (!mounted || route?.isCurrent != true) return;
      showAppSnackBar(
        context,
        i18n.tr('asmr_download_failed_next_step'),
        tone: AppFeedbackTone.destructive,
        title: i18n.tr('asmr_download_failed_title'),
        icon: Icons.error_outline_rounded,
        actionLabel: i18n.tr('retry'),
        onAction: () {
          if (!mounted) return;
          unawaited(_startDownload());
        },
        duration: const Duration(seconds: 6),
      );
    } finally {
      if (mounted) {
        setState(() {
          _starting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selection = _selection;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final primaryColor = cs.primary;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final hasDestination = (_destinationRoot?.trim().isNotEmpty ?? false);
    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final labelSize = theme.textTheme.labelMedium!.fontSize!;
    final labelScale =
        MediaQuery.textScalerOf(context).scale(labelSize) / labelSize;
    final compactHeader =
        mediaSize.width - mediaPadding.horizontal <
        400 * math.max(1, labelScale);
    final isWindows = theme.platform == TargetPlatform.windows;
    final destinationLabel = i18n.tr(
      hasDestination
          ? 'asmr_download_change_path'
          : 'asmr_download_choose_path',
    );
    final destinationIcon = hasDestination
        ? Icons.folder_rounded
        : Icons.folder_open_rounded;
    final chooseDestination = (_starting || _loading || _choosingDestination)
        ? null
        : _chooseDestination;
    final bottomInset = mediaPadding.bottom + MobileOverlayInset.of(context);
    final listBottomPadding = 76 + bottomInset;

    final activeTaskStatus = _work == null
        ? null
        : ref.watch(
            asmrDownloadTaskProvider(_work!.workKey).select((t) => t?.status),
          );
    final hasActiveTask =
        activeTaskStatus != null &&
        activeTaskStatus != AsmrDownloadTaskStatus.completed &&
        activeTaskStatus != AsmrDownloadTaskStatus.failed;

    final listTopPadding = AppPageHeaderMetrics.contentTopInset(context);
    final fabRightInset = isWindows
        ? math.max(20.0, 16.0 + mediaPadding.right)
        : 16.0 + mediaPadding.right;

    Widget buildSummaryHeader() {
      final summary = selection?.selectedSummary();
      final card = AsmrDownloadSummaryCard(
        key: ValueKey(_work == null),
        work: _work,
        initialRjCode: widget.initialRjCode,
        selectedLeafCount: summary?.leafCount ?? 0,
        selectedTotalSizeBytes: summary?.totalSizeBytes ?? 0,
        selectedHasUnknownSize: summary?.hasUnknownSize ?? false,
        customWorkFolderName: widget.customWorkFolderName,
        destinationRoot: _destinationRoot,
        fileGroups: {
          if (selection != null)
            for (final group in AsmrDownloadFileGroup.values)
              group: selection.groupSelection(group),
        },
        onToggleFileGroup:
            selection == null || _loading || _starting || _choosingDestination
            ? null
            : (group) {
                selection.toggleGroup(group);
                _refreshSelection();
              },
        hasActiveTask: hasActiveTask,
        onViewTasks: _openDownloadTasks,
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if ((widget.batchTotal ?? 0) > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: AppLabelledButton(
                  TextButton.icon,
                  key: const ValueKey('asmr_download_skip_work'),
                  onPressed: _starting || _choosingDestination
                      ? null
                      : () => Navigator.of(
                          context,
                        ).pop(AsmrDownloadPageResult.skipped),
                  icon: const Icon(Icons.skip_next_rounded),
                  label: Text(i18n.tr('batch_download_skip')),
                ),
              ),
            ),
          AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : kAppFadeDuration,
            switchInCurve: kAppFadeCurve,
            switchOutCurve: kAppFadeCurve,
            child: card,
          ),
        ],
      );
    }

    final page = Scaffold(
      backgroundColor: cs.surface,
      body: PageHeaderInset(
        topInset: listTopPadding,
        child: Stack(
          children: [
            AppPageContentTransition(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final minLeft = 16.0 + mediaPadding.left;
                        final minRight = 16.0 + mediaPadding.right;
                        final extraHorizontal = math.max(
                          0.0,
                          (constraints.maxWidth -
                                  minLeft -
                                  minRight -
                                  tokens.readableContentMaxWidth) /
                              2,
                        );
                        final listPadding = EdgeInsets.fromLTRB(
                          minLeft + extraHorizontal,
                          listTopPadding,
                          minRight + extraHorizontal,
                          listBottomPadding,
                        );
                        return PlaceholderContentTransition(
                          showPlaceholder: _loading,
                          placeholder: SingleChildScrollView(
                            primary: false,
                            physics: const NeverScrollableScrollPhysics(),
                            padding: listPadding,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                buildSummaryHeader(),
                                const SizedBox(height: 12),
                                FileTreeSkeleton(
                                  viewportHeight: math.max(
                                    0.0,
                                    constraints.maxHeight -
                                        listTopPadding -
                                        listBottomPadding,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          content: _bootstrapError != null || selection == null
                              ? SingleChildScrollView(
                                  padding: listPadding,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      buildSummaryHeader(),
                                      const SizedBox(height: 12),
                                      Align(
                                        alignment: Alignment.topCenter,
                                        child: AppOperationFeedback(
                                          message: i18n.tr(
                                            'asmr_detail_load_failed',
                                          ),
                                          onAction: () {
                                            setState(() {
                                              _loading = true;
                                              _bootstrapError = null;
                                            });
                                            unawaited(_bootstrap());
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : ListenableBuilder(
                                  listenable: _selectionRevision,
                                  builder: (context, _) =>
                                      AsmrDownloadSelectionList(
                                        key: const ValueKey<String>(
                                          'asmr_download_file_list',
                                        ),
                                        padding: listPadding,
                                        availableWidth:
                                            constraints.maxWidth -
                                            listPadding.horizontal,
                                        header: buildSummaryHeader(),
                                        selection: selection,
                                        onSelectionChanged: _refreshSelection,
                                      ),
                                ),
                        );
                      },
                    ),
                  ),
                  Positioned(
                    bottom: 16 + bottomInset,
                    right: fabRightInset,
                    child: AppDeferredFade(
                      visible: !_loading && _selection != null && _work != null,
                      child: HeaderFloatingActionPill(
                        pillKey: const ValueKey<String>(
                          'asmr_download_start_button',
                        ),
                        icon: Icons.download_rounded,
                        label: i18n.tr('asmr_download_action'),
                        loading: _starting,
                        onTap: _starting || _choosingDestination
                            ? null
                            : _startDownload,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                icon: Icons.download_rounded,
                iconColor: primaryColor,
                leading: AppHeaderBackButton(
                  onPressed: () => Navigator.of(
                    context,
                  ).maybePop(AsmrDownloadPageResult.canceled),
                ),
                title: i18n.tr('asmr_download_title'),
                titleSuffix:
                    (widget.batchIndex != null &&
                        widget.batchTotal != null &&
                        widget.batchTotal! > 1)
                    ? Text(
                        '${widget.batchIndex}/${widget.batchTotal}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: tokens.highContrast
                              ? cs.onSurface
                              : cs.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    : null,
                trailing: widget.customWorkFolderName != null
                    ? null
                    : compactHeader
                    ? HeaderFloatingButton(
                        child: IconButton(
                          tooltip: destinationLabel,
                          color: primaryColor,
                          disabledColor: theme.disabledColor,
                          onPressed: chooseDestination,
                          icon: Icon(destinationIcon, size: 18),
                        ),
                      )
                    : AppSurfaceButtonShell(
                        enabled: chooseDestination != null,
                        builder: (context, feedback) {
                          final cs = Theme.of(context).colorScheme;
                          final surfaceColor = appSurfaceHighlight(
                            cs,
                            appFloatingSurfaceColor(cs),
                            pressed: feedback.pressed,
                            hovered: feedback.hovered,
                          );
                          final contentColor = chooseDestination == null
                              ? theme.disabledColor
                              : feedback.pressed || feedback.hovered
                              ? appLabelledButtonHighlight(
                                  cs,
                                  foreground: primaryColor,
                                  background: surfaceColor,
                                )
                              : primaryColor;
                          return HeaderFloatingSurface(
                            hovered: feedback.hovered,
                            pressed: feedback.pressed,
                            padding: EdgeInsets.zero,
                            child: InkWell(
                              mouseCursor: WidgetStateMouseCursor.clickable,
                              borderRadius: BorderRadius.circular(
                                tokens.radiusCapsule,
                              ),
                              hoverColor: Colors.transparent,
                              highlightColor: Colors.transparent,
                              splashFactory: NoSplash.splashFactory,
                              onTap: chooseDestination,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Center(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        destinationIcon,
                                        size: 18,
                                        color: contentColor,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        destinationLabel,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelMedium
                                            ?.copyWith(
                                              color: contentColor,
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
    // Route activity only retries pending commits; it does not change the list.
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        _tickerMode = TickerMode.getValuesNotifier(context);
        TickerMode.valuesOf(context);
        _scheduleBootstrapCommit();
        return page;
      },
    );
  }
}
