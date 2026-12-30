import '../../library/presentation/library_tab_ui_helpers.dart'
    show LibrarySelectionHeader;
import '../../../app/presentation/work_page_translation_host.dart';
import '../../../app/presentation/item_actions.dart';
import '../../work_collection/presentation/collection_play_actions.dart';
import '../../work_collection/presentation/collection_actions.dart';
import 'asmr_providers.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../work_collection/presentation/collection_providers.dart';
import '../../library/presentation/library_card_artwork.dart'
    show LibraryCardRenderScope;
import '../../library/presentation/library_providers.dart';
import '../../library/presentation/library_cover_ui_controller.dart';
import '../../settings/application/settings_state.dart' show WorkNameDisplay;
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/widgets/app_buttons.dart';

import '../../../core/widgets/app_entry_ink_well.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../domain/asmr_models.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../app/presentation/browse_page_scroll.dart';
import '../application/asmr_download_models.dart';
import '../application/asmr_api_service.dart';
import '../application/asmr_remote_catalog_service.dart';
import '../application/asmr_library_controller.dart';
import '../application/asmr_playback_coordinator.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/media/time_text_formatters.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_edit_panel.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/interaction_effects.dart';
import '../../../core/widgets/app_search_page.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/glass_refresh_indicator.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/duration_overlay.dart';
import '../../../core/widgets/work_listen_status_badge.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/sliver_masonry_grid.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/selection_checkmark.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/playlist_icon.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';

import 'asmr_download_page.dart';
import 'asmr_error_text.dart';
import 'asmr_favorite_action.dart';
import 'asmr_work_detail_sheet.dart';
import '../../../app/presentation/main_tab_state_mixin.dart';
import '../../../core/widgets/unified_popup_menu.dart';

part 'asmr_tab_header.dart';
part 'asmr_tab_category_list.dart';
part 'asmr_tab_panel.dart';
part 'asmr_tab_work_tree.dart';
part 'asmr_tab_cover.dart';
part 'asmr_search_page.dart';

bool _canSortAsmrCategory(AsmrCategoryType category) =>
    category != AsmrCategoryType.recommendation &&
    category != AsmrCategoryType.history &&
    category != AsmrCategoryType.favorites;

class AsmrTab extends ConsumerStatefulWidget {
  const AsmrTab({
    super.key,
    this.tabIndex = 0,
    this.activeTabIndexListenable,
    this.activeSectionListenable,
    this.sectionIndex = 0,
    this.isLandscapeLayout,
  });

  final int tabIndex;
  final ValueListenable<int>? activeTabIndexListenable;
  final ValueListenable<int>? activeSectionListenable;
  final int sectionIndex;
  final bool? isLandscapeLayout;

  @override
  ConsumerState<AsmrTab> createState() => _AsmrTabState();
}

List<AsmrWork> _selectedAsmrWorks(
  WidgetRef ref, {
  required AsmrCategoryType category,
  required String searchQuery,
  bool searchSession = false,
  required Set<String> selectedWorkIds,
}) {
  if (selectedWorkIds.isEmpty) return const <AsmrWork>[];
  final controller = ref.read(asmrLibraryControllerProvider);
  return controller?.selectedWorks(
        category,
        searchQuery: searchQuery,
        searchSession: searchSession,
        workIds: selectedWorkIds,
      ) ??
      const <AsmrWork>[];
}

const _asmrBatchAddScope = UiOperationScope('asmr:batch-add');

Future<void> _addAsmrWorksToPlaylist({
  required BuildContext context,
  required WidgetRef ref,
  required List<AsmrWork> works,
  void Function(Set<String> failedIds)? onFinished,
}) async {
  if (!ref.read(coreRuntimeReadyProvider) || works.isEmpty) return;
  final operations = ref.read(uiOperationServiceProvider);
  if (operations.isBusy(_asmrBatchAddScope)) return;
  final playback = ref.read(asmrPlaybackCoordinatorProvider);
  if (playback == null) return;
  final failedIds = <String>{};
  await operations.run<void>(
    scope: _asmrBatchAddScope,
    labelKey: 'loading_dot',
    cancelPrevious: false,
    task: (_) async {
      for (final work in works) {
        try {
          await playback.playWork(work, autoPlay: false);
        } catch (_) {
          failedIds.add(work.workKey);
        }
      }
    },
  );
  if (!context.mounted) return;
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  onFinished?.call(failedIds);
  showAppSnackBar(
    context,
    failedIds.isEmpty
        ? i18n.tr('batch_added_to_playlist', {'count': works.length.toString()})
        : onFinished == null
        ? i18n.tr('operation_failed_retry')
        : i18n.tr('batch_added_to_playlist_result', {
            'success': works.length - failedIds.length,
            'failed': failedIds.length,
          }),
    tone: failedIds.isEmpty ? AppFeedbackTone.success : AppFeedbackTone.warning,
    icon: failedIds.isEmpty
        ? Icons.playlist_add_check_rounded
        : Icons.error_outline_rounded,
  );
}

Future<void> _downloadAsmrWorks(
  BuildContext context,
  List<AsmrWork> works,
) async {
  // Leaving selection mode unmounts the action bar before the next work.
  final navigator = Navigator.of(context);
  final source = ModalRoute.of(context);
  if (works.length > 1) {
    final container = ProviderScope.containerOf(context, listen: false);
    final i18n = container.read(appLanguageProviderInstanceProvider);
    final quick = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: i18n.tr('asmr_download_title'),
        icon: Icons.download_rounded,
        content: Theme(
          data: AppEntryInkWell.entryTheme(dialogContext),
          child: ListTileTheme.merge(
            minTileHeight: AppControlMetrics.modalTileMinHeight(
              Theme.of(dialogContext).platform,
            ),
            minVerticalPadding: AppControlMetrics.modalTileMinVerticalPadding,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCard,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in [true, false])
                  ListTile(
                    contentPadding: AppControlMetrics.modalTilePadding,
                    leading: Icon(
                      mode
                          ? Icons.playlist_add_rounded
                          : Icons.checklist_rounded,
                    ),
                    title: Text(
                      i18n.tr(
                        mode ? 'asmr_batch_defaults' : 'asmr_batch_choose',
                      ),
                    ),
                    onTap: () => Navigator.of(dialogContext).pop(mode),
                  ),
              ],
            ),
          ),
        ),
        actions: AppDialogActions(
          children: [
            AppSecondaryButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              label: i18n.tr('cancel'),
            ),
          ],
        ),
      ),
    );
    if (quick == null || !navigator.mounted || source?.isCurrent == false) {
      return;
    }
    if (quick) {
      final settings = container.read(settingsRepositoryProvider);
      final manager = container.read(asmrDownloadManagerProvider);
      final library = container.read(asmrLibraryControllerProvider);
      final removals = container.read(undoableRemovalServiceProvider);
      if (manager == null || library == null) return;
      try {
        await container.read(audioRuntimeCoordinatorProvider).start();
        var destination = settings.asmrDownloadDestinationRoot;
        if (destination == null ||
            destination.isEmpty ||
            !await manager.destinationExists(destination)) {
          destination = await manager.pickDestinationFolder(
            dialogTitle: i18n.tr('asmr_download_choose_path'),
          );
          if (destination == null || destination.trim().isEmpty) return;
          await settings.setAsmrDownloadDestinationRoot(destination);
        }
        final added = await manager.enqueueDefaults(
          works,
          settings: settings.slice.state,
          destination: destination,
          loadTree: library.ensureTrackTree,
          pendingRemoval: (id) =>
              removals.state.isHidden(UndoableRemovalKey('asmr_download', id)),
        );
        if (navigator.mounted) {
          showAppSnackBar(
            navigator.context,
            i18n.tr('asmr_batch_result', {
              'added': added,
              'total': works.length,
            }),
            tone: added == works.length
                ? AppFeedbackTone.success
                : AppFeedbackTone.warning,
          );
        }
      } catch (error, stack) {
        AppLogService.warning(
          'asmr_batch_start_failed',
          error: error,
          stackTrace: stack,
        );
        if (navigator.mounted) {
          showAppSnackBar(navigator.context, i18n.tr('operation_failed_retry'));
        }
      }
      return;
    }
  }
  for (var i = 0; i < works.length; i++) {
    final work = works[i];
    if (!navigator.mounted || source?.isCurrent == false) return;
    final result = await navigator.push<AsmrDownloadPageResult>(
      buildAppPageRoute<AsmrDownloadPageResult>(
        context: navigator.context,
        child: AsmrDownloadPage(
          work: work,
          batchIndex: works.length > 1 ? i + 1 : null,
          batchTotal: works.length > 1 ? works.length : null,
        ),
      ),
    );
    if (result != AsmrDownloadPageResult.added &&
        result != AsmrDownloadPageResult.skipped) {
      return;
    }
  }
}

Future<void> _playSelectedAsmrWork(
  BuildContext context,
  WidgetRef ref,
  AsmrWork work,
) async {
  final playback = ref.read(asmrPlaybackCoordinatorProvider);
  if (playback == null) return;
  final request = playback.directPlayEpoch + 1;
  try {
    final result = await playback.playDirectWorkWithStatus(work);
    if (result == AsmrDirectPlayResult.empty) {
      throw StateError('The work could not be played.');
    }
  } catch (error) {
    if (!context.mounted || playback.directPlayEpoch > request) return;
    final language = ref.read(appLanguageProviderInstanceProvider);
    if (shouldShowAsmrUnavailableFeedback(error)) {
      showAsmrUnavailableFeedback(
        context: context,
        i18n: language,
        error: error,
        onRetry: () {
          if (context.mounted) {
            unawaited(_playSelectedAsmrWork(context, ref, work));
          }
        },
      );
    } else {
      showAppSnackBar(
        context,
        localizedAsmrCatalogErrorText(language, error),
        tone: AppFeedbackTone.destructive,
      );
    }
  }
}

List<ItemCommand> asmrWorkActions(
  BuildContext context,
  WidgetRef ref,
  AsmrWork work, {
  VoidCallback? select,
  LibraryLikeCardActions? cardActions,
}) => _asmrActions(
  context,
  ref,
  [work],
  select: select,
  play: cardActions?.onPlay,
  add: cardActions == null
      ? () => _addAsmrWorksToPlaylist(context: context, ref: ref, works: [work])
      : cardActions.onAdd,
  collect: () => chooseWorkGroups(context, ref, [CollectionWork.online(work)]),
  download: () => _downloadAsmrWorks(context, [work]),
);

enum _AsmrContextMenuGroup { primary, personal, manage }

List<UnifiedMenuEntry<VoidCallback>> asmrWorkContextMenuEntries(
  BuildContext context,
  WidgetRef ref,
  AsmrWork work, {
  VoidCallback? select,
  LibraryLikeCardActions? cardActions,
  bool playbackBusy = false,
}) {
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  final playback = ref.read(asmrPlaybackCoordinatorProvider);
  final ready = ref.read(coreRuntimeReadyProvider);
  final addCallback = cardActions == null
      ? () => _addAsmrWorksToPlaylist(context: context, ref: ref, works: [work])
      : cardActions.onAdd;
  final playCallback =
      cardActions?.onPlay ?? () => _playSelectedAsmrWork(context, ref, work);
  final playbackEnabled =
      !playbackBusy && playback != null && ready && addCallback != null;
  final collected = isWorkCollected(
    ref,
    CollectionWork.online(work),
    watch: false,
  );
  final collectAction = collected ? ItemAction.collected : ItemAction.collect;
  final downloadManager = ref.read(asmrDownloadManagerProvider);
  return <UnifiedMenuEntry<VoidCallback>>[
    UnifiedMenuEntry.action(
      value: playbackEnabled ? playCallback : null,
      enabled: playbackEnabled,
      group: _AsmrContextMenuGroup.primary,
      icon: ItemAction.play.icon,
      label: i18n.tr(ItemAction.play.label),
    ),
    UnifiedMenuEntry.action(
      value: playbackEnabled ? addCallback : null,
      enabled: playbackEnabled,
      group: _AsmrContextMenuGroup.primary,
      icon: ItemAction.playlist.icon,
      iconWidget: const PlaylistIcon.add(),
      label: i18n.tr(ItemAction.playlist.label),
    ),
    UnifiedMenuEntry.action(
      value: playbackEnabled
          ? () => addWorksToQueue(context, ref, [CollectionWork.online(work)])
          : null,
      enabled: playbackEnabled,
      group: _AsmrContextMenuGroup.primary,
      icon: ItemAction.queue.icon,
      label: i18n.tr(ItemAction.queue.label),
    ),
    if (canCollectWorks(ref, watch: false))
      UnifiedMenuEntry.action(
        value: () =>
            chooseWorkGroups(context, ref, [CollectionWork.online(work)]),
        group: _AsmrContextMenuGroup.personal,
        icon: collectAction.icon,
        label: i18n.tr(collectAction.label),
      ),
    UnifiedMenuEntry.action(
      value: () => openAsmrWorkReviewEditor(context, ref, work),
      group: _AsmrContextMenuGroup.personal,
      icon: ItemAction.review.icon,
      label: i18n.tr(ItemAction.review.label),
    ),
    if (downloadManager != null)
      UnifiedMenuEntry.action(
        value: () => _downloadAsmrWorks(context, [work]),
        group: _AsmrContextMenuGroup.manage,
        icon: ItemAction.download.icon,
        label: i18n.tr(ItemAction.download.label),
      ),
    if (select != null)
      UnifiedMenuEntry.action(
        value: select,
        group: _AsmrContextMenuGroup.manage,
        icon: ItemAction.select.icon,
        label: i18n.tr(ItemAction.select.label),
      ),
  ];
}

Future<void> _showAsmrAccountPanel(
  BuildContext context,
  WidgetRef ref, {
  bool preferRelogin = false,
}) {
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  return showAppOverlayPanel<void>(
    context: context,
    barrierLabel: i18n.tr('close'),
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (MediaQuery.sizeOf(context).height - 96).clamp(280.0, 560.0),
      ),
      child: AppEditPanelSurface(
        surfaceKey: const ValueKey('asmr_panel_surface'),
        child: _AsmrAccountPanel(preferRelogin: preferRelogin),
      ),
    ),
  );
}

List<ItemCommand> _asmrActions(
  BuildContext context,
  WidgetRef ref,
  List<AsmrWork> works, {
  VoidCallback? exit,
  VoidCallback? select,
  VoidCallback? play,
  required VoidCallback? add,
  required VoidCallback? collect,
  required VoidCallback? download,
}) {
  if (works.isEmpty) return const [];
  final selecting = exit != null;
  final first = works.first;
  final collected =
      works.length == 1 &&
      isWorkCollected(ref, CollectionWork.online(first), watch: selecting);
  final playback = ref.read(asmrPlaybackCoordinatorProvider);
  return resolveItemActions(
    ref.read(appLanguageProviderInstanceProvider),
    {
      if (add != null &&
          playback != null &&
          ref.read(coreRuntimeReadyProvider)) ...{
        ItemAction.play: works.length == 1
            ? play ?? () => _playSelectedAsmrWork(context, ref, first)
            : () => playCollection(
                context,
                ref,
                works.map(CollectionWork.online).toList(),
                name: first.title,
              ),
        ItemAction.playlist: add,
        ItemAction.queue: () => addWorksToQueue(
          context,
          ref,
          works.map(CollectionWork.online).toList(),
          onAdded: exit,
        ),
      },
      if (canCollectWorks(ref, watch: selecting))
        (collected ? ItemAction.collected : ItemAction.collect): collect,
      ItemAction.review: () => openAsmrWorkReviewEditor(context, ref, first),
      if (ref.read(asmrDownloadManagerProvider) != null)
        ItemAction.download: download,
      ItemAction.select: select,
    },
    count: works.length,
    selecting: selecting,
  );
}

List<ItemCommand> asmrSelectionActions(
  BuildContext context,
  WidgetRef ref,
  List<AsmrWork> works, {
  required VoidCallback exit,
  required ValueChanged<Set<String>> onPlaylistFinished,
}) {
  final adding = ref
      .watch(uiOperationForScopeProvider(_asmrBatchAddScope))
      .isBusy;
  final ready = ref.watch(coreRuntimeReadyProvider);
  return _asmrActions(
    context,
    ref,
    works,
    exit: exit,
    add: !ready || adding
        ? null
        : () {
            unawaited(
              AppInteractionFeedback.trigger(
                AppInteractionFeedbackType.selection,
              ),
            );
            _addAsmrWorksToPlaylist(
              context: context,
              ref: ref,
              works: works,
              onFinished: onPlaylistFinished,
            );
          },
    collect: () async {
      final saved = await chooseWorkGroups(
        context,
        ref,
        works.map(CollectionWork.online).toList(),
      );
      if (context.mounted && saved) exit();
    },
    download: () {
      exit();
      _downloadAsmrWorks(context, works);
    },
  );
}

class _AsmrBatchSelectionHeader extends ConsumerWidget {
  const _AsmrBatchSelectionHeader({
    required this.keyPrefix,
    required this.i18n,
    required this.selectedWorks,
    required this.onSelectAll,
    required this.allSelected,
    required this.onPlaylistFinished,
    required this.onExit,
  });

  final String keyPrefix;
  final AppLanguageProvider i18n;
  final List<AsmrWork> selectedWorks;
  final VoidCallback onSelectAll;
  final bool allSelected;
  final ValueChanged<Set<String>> onPlaylistFinished;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LibrarySelectionHeader(
      keyPrefix: keyPrefix,
      i18n: i18n,
      icon: Icons.cloud_rounded,
      selectedCount: selectedWorks.length,
      onSelectAll: onSelectAll,
      allSelected: allSelected,
      selectAllLabel: 'select_loaded_works',
      onExit: onExit,
      leading: ItemActionBar(
        selectedCount: selectedWorks.length,
        prefix: '${keyPrefix}_',
        actions: asmrSelectionActions(
          context,
          ref,
          selectedWorks,
          exit: onExit,
          onPlaylistFinished: onPlaylistFinished,
        ),
      ),
    );
  }
}

mixin _AsmrWorkSelectionMixin<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  bool _isSelectionMode = false;
  final Set<String> _selectedWorkIds = <String>{};
  final ValueNotifier<({bool active, Set<String> ids})> _selectionListenable =
      ValueNotifier((active: false, ids: const <String>{}));

  bool get _rebuildOnSelectionChange => false;

  void _syncSelectionListenable() {
    _selectionListenable.value = (
      active: _isSelectionMode,
      ids: Set<String>.unmodifiable(_selectedWorkIds),
    );
  }

  void _clearSelection() {
    _isSelectionMode = false;
    _selectedWorkIds.clear();
    _syncSelectionListenable();
  }

  void _selectLoadedWorks(Iterable<AsmrWork> works) {
    _selectedWorkIds
      ..clear()
      ..addAll(works.map((work) => work.workKey));
    if (_selectedWorkIds.isEmpty) return _exitSelectionMode();
    _syncSelectionListenable();
  }

  void _exitSelectionMode() {
    final wasActive = _isSelectionMode;
    _clearSelection();
    if (_rebuildOnSelectionChange && wasActive) setState(() {});
  }

  bool _handleSelectionEscapeKey(KeyEvent event, {required bool active}) {
    if (!mounted ||
        !_isSelectionMode ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !shouldHandleSelectionEscape(context, active: active)) {
      return false;
    }
    _exitSelectionMode();
    return true;
  }

  void _toggleWorkSelection(AsmrWork work) {
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    final wasActive = _isSelectionMode;
    if (!_selectedWorkIds.add(work.workKey)) {
      _selectedWorkIds.remove(work.workKey);
    }
    _isSelectionMode = _selectedWorkIds.isNotEmpty;
    _syncSelectionListenable();
    if (_rebuildOnSelectionChange && wasActive != _isSelectionMode) {
      setState(() {});
    }
  }

  void _onPlaylistFinished(Set<String> failedIds) {
    final wasActive = _isSelectionMode;
    _selectedWorkIds
      ..clear()
      ..addAll(failedIds);
    _isSelectionMode = failedIds.isNotEmpty;
    _syncSelectionListenable();
    if (_rebuildOnSelectionChange && wasActive != _isSelectionMode) {
      setState(() {});
    }
  }
}

class _AsmrTabState extends ConsumerState<AsmrTab>
    with MainTabStateMixin<AsmrTab>, _AsmrWorkSelectionMixin<AsmrTab> {
  static const _headerCategories = <AsmrCategoryType>[
    AsmrCategoryType.collected,
    AsmrCategoryType.recommendation,
    AsmrCategoryType.history,
  ];

  late final ValueNotifier<int> _activeCategoryIndex;
  late final Map<AsmrCategoryType, ScrollController> _scrollControllers;
  AppLanguage? _lastHeaderMeasureLanguage;
  AppLanguage? _pendingPageLanguageSync;
  Future<void>? _activationTask;
  Object? _activationError;
  bool _activationCompleted = false;
  bool _activationScheduled = false;
  bool _accountHydrationScheduled = false;
  bool _accountHydrationRunning = false;
  bool _accountHydrationCompleted = false;
  late final String _categoryLoadCommitKey =
      'asmr_category_load_${identityHashCode(this)}';
  late final String _activationCommitKey =
      'asmr_activation_${identityHashCode(this)}';
  late final String _languageCommitKey =
      'asmr_page_language_${identityHashCode(this)}';
  late final AppLanguageProvider _languageProvider;

  AsmrCategoryType get _selectedCategory =>
      _headerCategories[_activeCategoryIndex.value];

  ScrollController get _scrollController =>
      _scrollControllers[_selectedCategory]!;

  bool? _wasActive;
  ModalRoute<dynamic>? _route;
  bool _covered = false;

  bool get _isSelected =>
      (widget.activeTabIndexListenable == null ||
          widget.activeTabIndexListenable!.value == tabIndex) &&
      (widget.activeSectionListenable == null ||
          widget.activeSectionListenable!.value == widget.sectionIndex);

  bool get _isActive => !_covered && (_route?.isCurrent ?? true) && _isSelected;

  @override
  bool get handlesScrollToTop => _isActive;

  @override
  int get tabIndex => widget.tabIndex;

  @override
  ScrollController get mainScrollController => _scrollController;

  UiOperationService get _operations => ref.read(uiOperationServiceProvider);

  @override
  bool get canMeasureHeader => _isActive;

  Future<T> _runAsmrOperation<T>({
    required UiOperationScope scope,
    required String labelKey,
    required Future<T> Function() task,
  }) {
    return _operations.run<T>(
      scope: scope,
      labelKey: labelKey,
      task: (_) => task(),
    );
  }

  @override
  void initState() {
    super.initState();
    _scrollControllers = {
      for (final category in _headerCategories)
        category: WindowsSmoothScrollController(),
    };
    _activeCategoryIndex = ValueNotifier<int>(0);
    _languageProvider = ref.read(appLanguageProviderInstanceProvider);
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller?.initialized == true &&
        controller!.pageLanguage == _languageProvider.language) {
      _activeCategoryIndex.value = _restoredCategoryIndex(controller);
      _activationCompleted = controller.hasLoadedCategory(_selectedCategory);
    }
    _languageProvider.addListener(_handleAppLanguageChanged);
    widget.activeTabIndexListenable?.addListener(_handleActivityChanged);
    widget.activeSectionListenable?.addListener(_handleActivityChanged);
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    final mainController = ref.read(mainScreenControllerProvider);
    initTabState(mainController.scrollToTopTab, mainController.stopScrollTab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isActive) return;
      scheduleHeaderMeasurement(force: true);
      if (_activationCompleted) _scheduleCategoryLoad();
    });
  }

  void _handleActivityChanged() {
    if (!mounted) return;
    final active = _isActive;
    if (active == _wasActive) return;
    _wasActive = active;
    if (!active) {
      UiInteractionCoordinator.instance.cancelCommit(_categoryLoadCommitKey);
      UiInteractionCoordinator.instance.cancelCommit(_activationCommitKey);
      UiInteractionCoordinator.instance.cancelCommit(_languageCommitKey);
      _pendingPageLanguageSync = null;
      _activationScheduled = false;
      _accountHydrationScheduled = false;
      return;
    }
    scheduleHeaderMeasurement();
    _ensureActivated();
  }

  void _ensureActivated() {
    if (!_isActive || _activationError != null) return;
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null) return;
    final coordinator = UiInteractionCoordinator.instance;
    if (_activationCompleted) {
      _scheduleCategoryLoad();
      _scheduleAccountHydration(controller, coordinator.generation);
      return;
    }
    if (_activationTask != null || _activationScheduled) {
      return;
    }
    final defaultLanguage = AsmrContentLanguage.fromAppLanguageName(
      ref.read(appLanguageProviderInstanceProvider).language.name,
    );
    _activationScheduled = true;
    // Gate the start on interaction without holding or waiting for a slot
    // shared with startup work such as download and history restoration.
    coordinator.scheduleCommit(
      key: _activationCommitKey,
      priority: 0,
      commit: () {
        _activationScheduled = false;
        if (!mounted ||
            !_isActive ||
            !identical(controller, ref.read(asmrLibraryControllerProvider))) {
          return;
        }
        final generation = coordinator.generation;
        final task = _runActivation(
          controller: controller,
          defaultLanguage: defaultLanguage,
          generation: generation,
        );
        _activationTask = task;
        unawaited(
          task.whenComplete(() {
            if (identical(_activationTask, task)) _activationTask = null;
            if (mounted && _isActive && generation != coordinator.generation) {
              _ensureActivated();
            }
          }),
        );
      },
    );
  }

  Future<void> _runActivation({
    required AsmrLibraryController controller,
    required AsmrContentLanguage defaultLanguage,
    required int generation,
  }) async {
    try {
      await controller.initializeForVisiblePage(
        defaultLanguage: defaultLanguage,
      );
      final scope = controller.browseCacheScope;
      final coordinator = UiInteractionCoordinator.instance;
      if (!mounted ||
          !_isActive ||
          generation != coordinator.generation ||
          !identical(controller, ref.read(asmrLibraryControllerProvider))) {
        return;
      }
      _activationScheduled = true;
      coordinator.scheduleCommit(
        key: _activationCommitKey,
        priority: 0,
        structural: true,
        commit: () {
          _activationScheduled = false;
          if (!mounted ||
              !_isActive ||
              !identical(controller, ref.read(asmrLibraryControllerProvider))) {
            return;
          }
          if (generation != coordinator.generation ||
              scope != controller.browseCacheScope) {
            _ensureActivated();
            return;
          }
          setState(() {
            _activeCategoryIndex.value = _restoredCategoryIndex(controller);
            _activationCompleted = true;
          });
          unawaited(_ensureCategoryLoaded(_selectedCategory));
          _scheduleAccountHydration(controller, coordinator.generation);
        },
      );
    } catch (error, stackTrace) {
      AppLogService.warning(
        'asmr_visible_activation_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted &&
          _isActive &&
          generation == UiInteractionCoordinator.instance.generation &&
          identical(controller, ref.read(asmrLibraryControllerProvider))) {
        setState(() => _activationError = error);
      }
    }
  }

  int _restoredCategoryIndex(AsmrLibraryController controller) {
    final savedCategory = ref
        .read(browsePageStateStoreProvider)
        .stateFor('asmr_root:${controller.browseCacheScope}')['category'];
    final index = _headerCategories.indexWhere(
      (category) => category.name == savedCategory,
    );
    return index < 0 ? 0 : index;
  }

  void _retryActivation() {
    if (_activationTask != null || _activationScheduled) return;
    setState(() => _activationError = null);
    _ensureActivated();
  }

  void _scheduleAccountHydration(
    AsmrLibraryController controller,
    int generation,
  ) {
    if (_accountHydrationCompleted ||
        _accountHydrationScheduled ||
        _accountHydrationRunning ||
        !mounted ||
        !_isActive) {
      return;
    }
    final coordinator = UiInteractionCoordinator.instance;
    _accountHydrationScheduled = true;
    final accepted = coordinator.scheduleAfterIdle(
      key: 'asmr_account_hydration_${identityHashCode(this)}',
      generation: generation,
      priority: 90,
      task: () async {
        _accountHydrationScheduled = false;
        if (!mounted || !_isActive || generation != coordinator.generation) {
          return;
        }
        // Only gate the start on idle. Network pagination must not hold the
        // shared scheduler slot needed by other pages' local queries.
        unawaited(_hydrateAccount(controller));
      },
    );
    if (!accepted) _accountHydrationScheduled = false;
  }

  Future<void> _hydrateAccount(AsmrLibraryController controller) async {
    _accountHydrationRunning = true;
    try {
      await controller.restoreAsmrAccountSession();
      if (controller.isAsmrAccountLoggedIn) {
        await controller.syncAsmrAccount();
      }
      if (mounted) _accountHydrationCompleted = true;
    } catch (error, stackTrace) {
      AppLogService.warning(
        'asmr_account_hydration_failed',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _accountHydrationRunning = false;
    }
  }

  @override
  void didUpdateWidget(covariant AsmrTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTabIndexListenable != widget.activeTabIndexListenable) {
      oldWidget.activeTabIndexListenable?.removeListener(
        _handleActivityChanged,
      );
      widget.activeTabIndexListenable?.addListener(_handleActivityChanged);
    }
    if (oldWidget.activeSectionListenable != widget.activeSectionListenable) {
      oldWidget.activeSectionListenable?.removeListener(_handleActivityChanged);
      widget.activeSectionListenable?.addListener(_handleActivityChanged);
    }
    _handleActivityChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    updateResponsiveHeader();
    // A covered route can finish initialization before this page is current.
    // Resume its activation on return without restarting an in-flight task.
    if (!_activationCompleted) _ensureActivated();
  }

  Future<void> _ensureCategoryLoaded(AsmrCategoryType category) async {
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null) return;
    await controller.ensureCategoryLoaded(category);
  }

  void _scheduleCategoryLoad() {
    if (!_activationCompleted) return;
    final category = _selectedCategory;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _categoryLoadCommitKey,
      commit: () {
        if (!mounted || !_isActive || category != _selectedCategory) return;
        unawaited(_ensureCategoryLoaded(category));
      },
    );
  }

  Future<void> _runCategoryRefresh(AsmrCategoryType category) {
    return _runAsmrOperation<void>(
      scope: UiOperationScope.asmrCategory(
        AsmrOperationKind.refresh,
        category.name,
      ),
      labelKey: 'loading_dot',
      task: () =>
          ref.read(asmrLibraryControllerProvider)?.refreshCategory(category) ??
          Future<void>.value(),
    );
  }

  void _selectCategory(AsmrCategoryType category) {
    if (_selectedCategory == category) {
      final controller = ref.read(asmrLibraryControllerProvider);
      if (controller == null || !_canSortAsmrCategory(category)) return;
      final scroll = _scrollControllers[category]!;
      if (scroll.hasClients) scroll.jumpTo(0);
      unawaited(controller.toggleSortDirection(category));
      setState(() {});
      return;
    }
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    stopScroll();
    if (_isSelectionMode) _clearSelection();
    final targetIndex = _headerCategories.indexOf(category);
    if (targetIndex >= 0) {
      _activeCategoryIndex.value = targetIndex;
    }
    final scope =
        ref.read(asmrLibraryControllerProvider)?.browseCacheScope ?? '';
    ref.read(browsePageStateStoreProvider).update('asmr_root:$scope', {
      'category': category.name,
    });
    _scheduleCategoryLoad();
  }

  List<AsmrWork> _selectedWorks() {
    return _selectedAsmrWorks(
      ref,
      category: _selectedCategory,
      searchQuery: '',
      selectedWorkIds: _selectedWorkIds,
    );
  }

  Widget _buildCategorySwitcher(AppLanguageProvider i18n) {
    final controller = ref.read(asmrLibraryControllerProvider);
    return HeaderSegmentedCategoryBar<AsmrCategoryType>(
      items: _headerCategories,
      selected: _selectedCategory,
      onSelected: _selectCategory,
      labelBuilder: (category) => _asmrCategoryLabel(
        i18n,
        category,
        ascending: controller?.isAscending(category),
      ),
      accentColor: Theme.of(context).colorScheme.primary,
    );
  }

  Future<void> _refreshCategoryWithFeedback({bool showSnackbar = false}) async {
    final primaryColor = Theme.of(context).colorScheme.primary;
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null) return;
    clearAsmrUnavailableNotice(controller);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final category = _selectedCategory;
    final beforeIds = controller
        .filteredWorksFor(category)
        .map((work) => work.workKey)
        .toList(growable: false);

    if (showSnackbar) {
      showAppSnackBar(
        context,
        i18n.tr('loading_dot'),
        icon: Icons.sync_rounded,
        iconColor: primaryColor,
      );
    }

    await _runCategoryRefresh(category);

    if (!mounted || _selectedCategory != category) {
      return;
    }

    final refreshError = controller
        .categoryViewState(category)
        .operationError;
    if (refreshError != null) {
      if (shouldShowAsmrUnavailableFeedback(refreshError)) {
        consumeAsmrUnavailableNotice(controller, refreshError);
        showAsmrUnavailableFeedback(
          context: context,
          i18n: i18n,
          error: refreshError,
          onRetry: () {
            if (mounted && _selectedCategory == category) {
              unawaited(_refreshCategoryWithFeedback(showSnackbar: showSnackbar));
            }
          },
        );
        return;
      }
      showAppSnackBar(
        context,
        localizedAsmrCatalogErrorText(i18n, refreshError),
        tone: AppFeedbackTone.warning,
        icon: Icons.sync_problem_rounded,
      );
      return;
    }

    final afterIds = controller
        .filteredWorksFor(category)
        .map((work) => work.workKey)
        .toList(growable: false);
    final hasUpdates = !listEquals(beforeIds, afterIds);
    showAppSnackBar(
      context,
      i18n.tr(
        hasUpdates ? 'asmr_refresh_done_updated' : 'asmr_refresh_no_updates',
      ),
      tone: hasUpdates ? AppFeedbackTone.success : AppFeedbackTone.info,
      icon: hasUpdates
          ? Icons.sync_rounded
          : Icons.check_circle_outline_rounded,
    );
  }

  void _openSearchPage() {
    Navigator.of(context).push(
      buildAppSearchPageRoute(
        context: context,
        child: AsmrSearchPage(initialCategory: _selectedCategory),
      ),
    );
  }

  Future<void> _showAccountDialog({bool preferRelogin = false}) =>
      _showAsmrAccountPanel(context, ref, preferRelogin: preferRelogin);

  bool _handleHardwareKey(KeyEvent event) =>
      _handleSelectionEscapeKey(event, active: _isActive);

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    UiInteractionCoordinator.instance.cancelCommit(_categoryLoadCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_activationCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_languageCommitKey);
    _activeCategoryIndex.dispose();
    _selectionListenable.dispose();
    _languageProvider.removeListener(_handleAppLanguageChanged);
    widget.activeTabIndexListenable?.removeListener(_handleActivityChanged);
    widget.activeSectionListenable?.removeListener(_handleActivityChanged);
    disposeTabState();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.read(asmrLibraryControllerProvider);
    final globalInitialized = ref.watch(
      asmrLibraryGlobalStateProvider.select(
        (state) => state.value?.initialized ?? controller?.initialized ?? false,
      ),
    );
    final hasDownloadManager = ref.watch(asmrDownloadManagerProvider) != null;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    if (_lastHeaderMeasureLanguage != i18n.language) {
      _lastHeaderMeasureLanguage = i18n.language;
      scheduleHeaderMeasurement(force: true);
    }
    _schedulePageLanguageSync(i18n.language);
    final isLandscape =
        widget.isLandscapeLayout ??
        (MediaQuery.orientationOf(context) == Orientation.landscape);
    final bottomInset = MobileOverlayInset.of(context);
    final headerContentHeight = expandedHeaderInset;

    final page = ScrollActivityGate(
      onMetricsChanged: ref
          .read(libraryCoverUiControllerProvider)
          .viewportChanged,
      child: PageHeaderInset(
        topInset: headerContentHeight,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            buildScrollToTopTransition(
              ListenableBuilder(
                listenable: _activeCategoryIndex,
                builder: (context, child) => Consumer(
                  builder: (context, ref, _) {
                    final category = _selectedCategory;
                    final activationReady =
                        globalInitialized && _activationCompleted;
                    final prepared =
                        activationReady &&
                        (ref
                                .read(asmrLibraryControllerProvider)
                                ?.hasLoadedCategory(category) ??
                            false);
                    final categoryReady =
                        activationReady &&
                        ref.watch(
                          asmrCategoryStateProvider((
                            category: category,
                            searchQuery: '',
                            searchSession: false,
                          )).select((result) {
                            final state = result.value;
                            return state != null &&
                                state.hasAttemptedLoad &&
                                !state.isLoading;
                          }),
                        );
                    // Keep the opening skeleton while the category would draw
                    // another one. Crossfading the two reveals the background.
                    return AppPageContentTransition.deferred(
                      prepared: prepared,
                      isReady:
                          _activationError != null || prepared || categoryReady,
                      animatePlaceholder: true,
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      placeholder: LibrarySkeletonListView(
                        topInset: headerContentHeight,
                        bottomInset: bottomInset + 16,
                        displayMode: ref.watch(workLibraryDisplayModeProvider),
                      ),
                      builder: (_) => child!,
                    );
                  },
                ),
                child: RepaintBoundary(
                  child: PlaceholderContentTransition(
                    showPlaceholder:
                        !globalInitialized ||
                        !_activationCompleted ||
                        _activationError != null,
                    placeholder: _activationError == null
                        ? LibrarySkeletonListView(
                            key: const ValueKey('asmr_initial_placeholder'),
                            topInset: headerContentHeight,
                            bottomInset: bottomInset + 16,
                            displayMode: ref.watch(
                              workLibraryDisplayModeProvider,
                            ),
                          )
                        : Padding(
                            padding: EdgeInsets.only(
                              top: headerContentHeight,
                              bottom: bottomInset + 16,
                            ),
                            child: AppEmptyState(
                              key: const ValueKey<String>(
                                'asmr_activation_error',
                              ),
                              icon:
                                  _activationError != null &&
                                      AsmrApiException.isAuthenticationError(
                                        _activationError!,
                                      )
                                  ? Icons.account_circle_outlined
                                  : Icons.cloud_off_rounded,
                              title: localizedAsmrCatalogErrorText(
                                i18n,
                                _activationError,
                              ),
                              actionLabel: i18n.tr('retry'),
                              actionIcon: Icons.refresh_rounded,
                              onAction: _retryActivation,
                            ),
                          ),
                    content: AppFadeThroughIndexedStack.lazy(
                      key: const ValueKey<String>('asmr_category_stack'),
                      indexListenable: _activeCategoryIndex,
                      itemCount: _headerCategories.length,
                      // Retained categories need new widgets only when their
                      // constructor inputs change, not for unrelated tab rebuilds.
                      contentRevision: (
                        !_activationCompleted,
                        headerContentHeight,
                        bottomInset,
                      ),
                      itemBuilder: (context, index) {
                        final category = _headerCategories[index];
                        return _AsmrCategoryList(
                          key: ValueKey(category),
                          isActive: () => category == _selectedCategory,
                          isPageActive: () => _isActive,
                          category: category,
                          isLoadPending: !_activationCompleted,
                          scrollController: _scrollControllers[category]!,
                          searchQuery: '',
                          topInset: headerContentHeight,
                          bottomInset: bottomInset,
                          onRefresh: _refreshCategoryWithFeedback,
                          onOpenAccount: () => unawaited(
                            _showAccountDialog(preferRelogin: true),
                          ),
                          selectionListenable: _selectionListenable,
                          onToggleSelection: _toggleWorkSelection,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ValueListenableBuilder<int>(
                valueListenable: _activeCategoryIndex,
                builder: (context, _, _) => Consumer(
                  builder: (context, ref, _) {
                    final stats = _activationCompleted
                        ? ref.watch(
                            asmrCategoryStateProvider((
                              category: _selectedCategory,
                              searchQuery: '',
                              searchSession: false,
                            )).select((async) {
                              final state = async.value;
                              if (state == null) return null;
                              return (
                                totalCount: state.totalCount,
                                worksLength: state.works.length,
                                hasCombinedTotalCount:
                                    state.hasCombinedTotalCount,
                                isPartialError:
                                    state.lastError
                                        is AsmrPartialCatalogException,
                                isBusy: state.isLoading || state.isRefreshing,
                                hasAttemptedLoad: state.hasAttemptedLoad,
                              );
                            }),
                          )
                        : null;
                    final totalWorks = (stats?.totalCount ?? 0) > 0
                        ? stats!.totalCount
                        : (stats?.worksLength ?? 0);
                    var statsKey = 'asmr_header_stats';
                    if (stats?.hasCombinedTotalCount == true) {
                      statsKey = 'asmr_header_stats_combined';
                    } else if (stats?.isPartialError == true) {
                      statsKey = 'asmr_header_stats_loaded';
                    }
                    final showStats =
                        _activationCompleted &&
                        stats != null &&
                        (totalWorks > 0 ||
                            (stats.hasAttemptedLoad && !stats.isBusy));
                    final asmrStatsText = showStats
                        ? i18n.tr(statsKey, {'count': totalWorks.toString()})
                        : null;
                    return ValueListenableBuilder<
                      ({bool active, Set<String> ids})
                    >(
                      valueListenable: _selectionListenable,
                      builder: (context, selection, _) {
                        final selectedWorks = selection.active
                            ? _selectedWorks()
                            : const <AsmrWork>[];
                        return AppHeaderTransition(
                          child: selection.active
                              ? _AsmrBatchSelectionHeader(
                                  keyPrefix: 'asmr',
                                  i18n: i18n,
                                  selectedWorks: selectedWorks,
                                  allSelected:
                                      selectedWorks.isNotEmpty &&
                                      selectedWorks.length ==
                                          stats?.worksLength,
                                  onSelectAll: () => _selectLoadedWorks(
                                    ref
                                            .read(asmrLibraryControllerProvider)
                                            ?.filteredWorksFor(
                                              _selectedCategory,
                                            ) ??
                                        const [],
                                  ),
                                  onPlaylistFinished: _onPlaylistFinished,
                                  onExit: _exitSelectionMode,
                                )
                              : () {
                                  final isClassic = AppDesignTokens.of(
                                    context,
                                  ).isClassicHeaderBarStyle;
                                  final isWindows =
                                      Theme.of(context).platform ==
                                      TargetPlatform.windows;
                                  final refreshBusy = stats?.isBusy == true;
                                  final refreshButton = IconButton(
                                    key: const ValueKey('asmr_refresh_button'),
                                    onPressed: globalInitialized && !refreshBusy
                                        ? () => unawaited(
                                            _refreshCategoryWithFeedback(
                                              showSnackbar: true,
                                            ),
                                          )
                                        : null,
                                    icon: refreshBusy
                                        ? const SizedBox.square(
                                            dimension: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2.2,
                                            ),
                                          )
                                        : const Icon(Icons.refresh_rounded),
                                    tooltip: i18n.tr('refresh'),
                                  );
                                  final searchButton = IconButton(
                                    key: const ValueKey<String>(
                                      'asmr_search_button',
                                    ),
                                    onPressed: _openSearchPage,
                                    icon: const Icon(Icons.search_rounded),
                                    tooltip: i18n.tr('search'),
                                  );
                                  final accountButton = _AsmrAccountButton(
                                    onPressed: _showAccountDialog,
                                  );
                                  final Widget headerTrailing;
                                  final Widget? classicBottomTrailing;
                                  if (isClassic) {
                                    headerTrailing = Row(
                                      mainAxisSize: MainAxisSize.min,
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      spacing: AppPageHeaderMetrics
                                          .classicButtonSpacing,
                                      children: [
                                        HeaderFloatingButton(
                                          child: accountButton,
                                        ),
                                        if (hasDownloadManager)
                                          const _AsmrDownloadProgressInlineButton(),
                                      ],
                                    );
                                    classicBottomTrailing = isWindows
                                        ? HeaderActionPill(
                                            shrinkSpacingToFit: true,
                                            forceStandardButtons: true,
                                            dividerBefore: const {1},
                                            children: [
                                              refreshButton,
                                              searchButton,
                                              const WorkPageTranslationButton(
                                                buttonKey: 'asmr_translation',
                                                compact: true,
                                                grouped: true,
                                              ),
                                            ],
                                          )
                                        : Row(
                                            mainAxisSize: MainAxisSize.min,
                                            spacing: AppPageHeaderMetrics
                                                .classicButtonSpacing,
                                            children: [
                                              if (isLandscape)
                                                HeaderFloatingButton(
                                                  child: refreshButton,
                                                ),
                                              HeaderFloatingButton(
                                                child: searchButton,
                                              ),
                                              const WorkPageTranslationButton(
                                                buttonKey: 'asmr_translation',
                                                compact: true,
                                              ),
                                            ],
                                          );
                                  } else {
                                    classicBottomTrailing = null;
                                    headerTrailing = isWindows
                                        ? SizedBox(
                                            height: 38,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                HeaderActionPill(
                                                  shrinkSpacingToFit: true,
                                                  forceStandardButtons: true,
                                                  dividerBefore: const {1, 3},
                                                  children: [
                                                    refreshButton,
                                                    searchButton,
                                                    const WorkPageTranslationButton(
                                                      buttonKey:
                                                          'asmr_translation',
                                                      compact: true,
                                                      grouped: true,
                                                    ),
                                                    accountButton,
                                                  ],
                                                ),
                                                if (hasDownloadManager)
                                                  const _AsmrDownloadProgressInlineButton(),
                                              ],
                                            ),
                                          )
                                        : SizedBox(
                                            height: 38,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                if (isLandscape) ...[
                                                  HeaderFloatingButton(
                                                    child: refreshButton,
                                                  ),
                                                  TopPageHeader.buttonGap,
                                                ],
                                                HeaderFloatingButton(
                                                  child: searchButton,
                                                ),
                                                TopPageHeader.buttonGap,
                                                const WorkPageTranslationButton(
                                                  buttonKey: 'asmr_translation',
                                                  compact: true,
                                                ),
                                                TopPageHeader.buttonGap,
                                                HeaderFloatingButton(
                                                  child: accountButton,
                                                ),
                                                if (hasDownloadManager)
                                                  const _AsmrDownloadProgressInlineButton(),
                                              ],
                                            ),
                                          );
                                  }
                                  return TopPageHeader(
                                    key: headerKey,
                                    icon: Icons.cloud_rounded,
                                    iconColor: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    collapseController: _scrollController,
                                    topCapsuleTitle: i18n.tr(
                                      'online_audio_library',
                                    ),
                                    topCapsuleData: asmrStatsText,
                                    title: i18n.tr('online_audio_library'),
                                    titleWidget: _buildCategorySwitcher(i18n),
                                    trailing: headerTrailing,
                                    classicBottomTrailing:
                                        classicBottomTrailing,
                                  );
                                }(),
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final content = WorkPageTranslationHost(child: page);
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        _covered = MainTabVisibility.isCovered(context);
        _handleActivityChanged();
        return ValueListenableBuilder<({bool active, Set<String> ids})>(
          valueListenable: _selectionListenable,
          child: content,
          builder: (context, selection, child) {
            final interceptBack = selection.active && _isActive;
            return PopScope<void>(
              canPop: !interceptBack,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _isSelectionMode) {
                  _exitSelectionMode();
                }
              },
              child: child!,
            );
          },
        );
      },
    );
  }

  void _schedulePageLanguageSync(AppLanguage language) {
    if (!_isActive) return;
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null || !controller.initialized) return;
    if (controller.pageLanguage == language) {
      _pendingPageLanguageSync = null;
      UiInteractionCoordinator.instance.cancelCommit(_languageCommitKey);
      return;
    }
    if (_pendingPageLanguageSync == language) {
      return;
    }
    _pendingPageLanguageSync = language;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _languageCommitKey,
      priority: 0,
      commit: () {
        if (!mounted || _pendingPageLanguageSync != language) return;
        _pendingPageLanguageSync = null;
        if (!_isActive || _languageProvider.language != language) return;
        if (controller.setPageLanguage(language)) _scheduleCategoryLoad();
      },
    );
  }

  void _handleAppLanguageChanged() {
    if (!mounted) return;
    _schedulePageLanguageSync(_languageProvider.language);
  }
}
