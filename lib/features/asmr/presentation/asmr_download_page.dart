import 'asmr_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../domain/asmr_models.dart';
import '../application/asmr_api_service.dart';
import '../application/asmr_download_models.dart';
import '../application/asmr_download_selection.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import 'asmr_download_format.dart';
import 'asmr_download_summary_card.dart';
import 'asmr_download_selection_tree.dart';
import 'asmr_download_task_page.dart';
import 'asmr_error_text.dart';
export 'asmr_download_task_page.dart';

class _AsmrDownloadBootstrapMessageException implements Exception {
  const _AsmrDownloadBootstrapMessageException(this.message);
  final String message;
}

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
      if (!mounted) return;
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
                  throw _AsmrDownloadBootstrapMessageException(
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
    final pendingRemoval = ref
        .read(undoableRemovalServiceProvider)
        .state
        .isHidden(UndoableRemovalKey('asmr_download', work.workKey));
    if (pendingRemoval) return;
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
    final mediaPadding = MediaQuery.paddingOf(context);
    final isBatch = (widget.batchTotal ?? 0) > 1;
    final destinationLabel = i18n.tr(
      hasDestination
          ? 'asmr_download_change_path'
          : 'asmr_download_choose_path',
    );
    final destinationIcon = hasDestination
        ? Icons.folder_rounded
        : Icons.folder_open_rounded;
    final headerActions = [
      if (widget.customWorkFolderName == null)
        IconButton(
          key: const ValueKey('asmr_download_destination'),
          tooltip: destinationLabel,
          color: primaryColor,
          iconSize: 20,
          padding: EdgeInsets.zero,
          constraints: HeaderActionPill.buttonConstraints,
          onPressed: _starting || _loading || _choosingDestination
              ? null
              : _chooseDestination,
          icon: Icon(destinationIcon),
        ),
      if (isBatch)
        IconButton(
          key: const ValueKey('asmr_download_skip_work'),
          tooltip: i18n.tr('batch_download_skip'),
          color: primaryColor,
          iconSize: 20,
          padding: EdgeInsets.zero,
          constraints: HeaderActionPill.buttonConstraints,
          onPressed: _starting || _choosingDestination
              ? null
              : () => Navigator.of(context).pop(AsmrDownloadPageResult.skipped),
          icon: const Icon(Icons.skip_next_rounded),
        ),
    ];
    final bottomInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final listBottomPadding = selection == null ? 16 + bottomInset : 16.0;

    final activeTaskStatus = _work == null
        ? null
        : ref.watch(
            asmrDownloadTaskProvider(_work!.workKey).select((t) => t?.status),
          );
    final pendingRemoval = _work != null &&
        ref.watch(
          isUndoableRemovalHiddenProvider(
            UndoableRemovalKey('asmr_download', _work!.workKey),
          ),
        );
    final hasActiveTask =
        activeTaskStatus != null &&
        activeTaskStatus != AsmrDownloadTaskStatus.completed &&
        activeTaskStatus != AsmrDownloadTaskStatus.failed;

    final listTopPadding = AppPageHeaderMetrics.contentTopInset(context);

    String bootstrapErrorMessage() {
      final error = _bootstrapError;
      if (error is _AsmrDownloadBootstrapMessageException) {
        return error.message;
      }
      return localizedAsmrCatalogErrorText(i18n, error);
    }

    IconData bootstrapErrorIcon() {
      final error = _bootstrapError;
      if (error is _AsmrDownloadBootstrapMessageException) {
        return Icons.search_off_rounded;
      }
      if (error != null && AsmrApiException.isAuthenticationError(error)) {
        return Icons.account_circle_outlined;
      }
      return Icons.cloud_off_rounded;
    }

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
        fileGroupStats: {
          if (selection != null)
            for (final group in AsmrDownloadFileGroup.values)
              group: selection.groupStats(group),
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
      return AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : kAppFadeDuration,
        switchInCurve: kAppFadeCurve,
        switchOutCurve: kAppFadeCurve,
        child: card,
      );
    }

    Widget buildStickyBottomBar() {
      if (selection == null) return const SizedBox.shrink();
      final summary = selection.selectedSummary();
      final allState = selection.allSelectionState;
      final hasLeaves = selection.totalLeafCount > 0;
      final canModifySelection =
          !_loading && !_starting && !_choosingDestination && hasLeaves;
      final sizeLabel = formatAsmrSelectionSize(
        i18n,
        totalSizeBytes: summary.totalSizeBytes,
        hasUnknownSize: summary.hasUnknownSize,
      );
      final isAndroid = theme.platform == TargetPlatform.android;
      final barBackground = HeaderFloatingSurface.backgroundColorFor(cs);
      return DecoratedBox(
        key: const ValueKey<String>('asmr_download_bottom_bar'),
        decoration: BoxDecoration(
          color: barBackground,
          border: Border(
            top: BorderSide(color: appOverlayBorderColor(cs, tokens)),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16 + mediaPadding.left,
            10,
            16 + mediaPadding.right,
            10 + bottomInset,
          ),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: tokens.readableContentMaxWidth,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final selectAllLabel = i18n.tr(
                    allState == true ? 'deselect_all' : 'select_all',
                  );
                  final selectedSummaryLabel = i18n.tr(
                    'asmr_download_summary_selected',
                    {'count': summary.leafCount, 'size': sizeLabel},
                  );
                  final actionLabel = i18n.tr(
                    hasActiveTask
                        ? 'asmr_download_view_task'
                        : 'asmr_download_action',
                  );
                  final selectAllStyle = theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  );
                  final selectedSummaryStyle = theme.textTheme.bodySmall
                      ?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      );
                  final actionTextStyle = theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  );
                  final textDirection = Directionality.of(context);
                  final textScaler = MediaQuery.textScalerOf(context);
                  final locale = Localizations.maybeLocaleOf(context);
                  double measureText(String text, TextStyle? style) =>
                      TextPainter.computeWidth(
                        text: TextSpan(text: text, style: style),
                        textDirection: textDirection,
                        textScaler: textScaler,
                        locale: locale,
                        maxLines: 1,
                      );
                  final controlsTextWidth = math.max(
                    measureText(selectAllLabel, selectAllStyle),
                    measureText(selectedSummaryLabel, selectedSummaryStyle),
                  );
                  final checkboxWidth = isAndroid ? 48.0 : 36.0;
                  // Checkbox + gap + inkwell horizontal padding + measured label.
                  final requiredControlsWidth =
                      checkboxWidth + 4.0 + 8.0 + controlsTextWidth;
                  // Button horizontal padding (32) + icon (18) + gap (8) + text.
                  final requiredActionWidth = math.max(
                    88.0,
                    measureText(actionLabel, actionTextStyle) + 58.0,
                  );
                  final stacked =
                      requiredControlsWidth + 12.0 + requiredActionWidth >
                      constraints.maxWidth;
                  final controls = Row(
                    children: [
                      SizedBox.square(
                        dimension: checkboxWidth,
                        child: Checkbox(
                          key: const ValueKey<String>(
                            'asmr_download_select_all_checkbox',
                          ),
                          tristate: true,
                          value: hasLeaves ? allState : false,
                          activeColor: primaryColor,
                          materialTapTargetSize: isAndroid
                              ? MaterialTapTargetSize.padded
                              : MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          onChanged: canModifySelection
                              ? (_) {
                                  selection.toggleAll(allState != true);
                                  _refreshSelection();
                                }
                              : null,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: AppEntryInkWell(
                          borderRadius: BorderRadius.circular(
                            tokens.radiusSmall,
                          ),
                          onTap: canModifySelection
                              ? () {
                                  selection.toggleAll(allState != true);
                                  _refreshSelection();
                                }
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  selectAllLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: selectAllStyle,
                                ),
                                Text(
                                  selectedSummaryLabel,
                                  key: const ValueKey<String>(
                                    'asmr_download_bottom_summary',
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: selectedSummaryStyle,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                  final action = AppPrimaryButton(
                    key: const ValueKey<String>('asmr_download_start_button'),
                    expanded: stacked,
                    icon: hasActiveTask
                        ? Icons.downloading_rounded
                        : Icons.download_rounded,
                    label: actionLabel,
                    isLoading: !hasActiveTask && _starting,
                    onPressed: hasActiveTask
                        ? _openDownloadTasks
                        : (pendingRemoval ||
                              _starting ||
                              _choosingDestination ||
                              summary.leafCount == 0)
                        ? null
                        : _startDownload,
                  );
                  if (stacked) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: AppSpacing.sm,
                      children: [controls, action],
                    );
                  }
                  return Row(
                    spacing: 12,
                    children: [Expanded(child: controls), action],
                  );
                },
              ),
            ),
          ),
        ),
      );
    }

    final page = Scaffold(
      backgroundColor: cs.surface,
      body: PageHeaderInset(
        topInset: listTopPadding,
        child: Stack(
          children: [
            AppPageContentTransition(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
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
                                      if (_work != null) ...[
                                        buildSummaryHeader(),
                                        const SizedBox(height: 12),
                                      ],
                                      AppEmptyState(
                                        key: const ValueKey<String>(
                                          'asmr_download_bootstrap_error',
                                        ),
                                        icon: bootstrapErrorIcon(),
                                        title: bootstrapErrorMessage(),
                                        actionLabel: i18n.tr('retry'),
                                        actionIcon: Icons.refresh_rounded,
                                        onAction: () {
                                          setState(() {
                                            _loading = true;
                                            _bootstrapError = null;
                                          });
                                          unawaited(_bootstrap());
                                        },
                                      ),
                                    ],
                                  ),
                                ).withWindowsSmoothScroll()
                              : ListenableBuilder(
                                  listenable: _selectionRevision,
                                  builder: (context, _) =>
                                      AsmrDownloadSelectionList(
                                        enabled: !_starting,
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
                  AppDeferredFade(
                    visible: !_loading && _selection != null && _work != null,
                    child: ListenableBuilder(
                      listenable: _selectionRevision,
                      builder: (context, _) => buildStickyBottomBar(),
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
                titleSuffix: isBatch && widget.batchIndex != null
                    ? Text(
                        '${widget.batchIndex}/${widget.batchTotal}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: tokens.highContrast
                              ? cs.onSurface
                              : cs.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      )
                    : null,
                trailing: headerActions.isEmpty
                    ? null
                    : HeaderActionPill(children: headerActions),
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
