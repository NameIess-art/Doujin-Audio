import '../../../app/presentation/item_actions.dart';
import 'dlsite_metadata_batch_page.dart';
import '../../work_collection/presentation/collection_play_actions.dart';
import '../../work_collection/presentation/collection_actions.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, ValueListenable, compute, listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/browse_page_scroll.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/duration_overlay.dart';
import '../../../core/widgets/glass_refresh_indicator.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/swipe_reveal_card.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../core/widgets/work_listen_status_badge.dart';
import '../../asmr/presentation/asmr_download_page.dart';
import '../../asmr/presentation/asmr_providers.dart'
    show asmrDownloadManagerProvider;
import '../../settings/application/settings_state.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/lan_discovery_service.dart';
import '../application/lan_pairing.dart';
import '../application/library_sorting.dart';
import '../application/remote_library_controller.dart'
    show RemoteWorkPlayOutcome;
import '../domain/remote_media_source.dart';
import 'library_card_artwork.dart' show LibraryCardRenderScope;
import 'library_cover_ui_controller.dart';
import 'library_providers.dart';
import 'library_tab_empty_scan.dart';
import 'library_tab_tree_widgets.dart'
    show LibraryPinnedIndicator, LibrarySelectionIndicator;
import 'remote_library_work_detail.dart';

Future<void> showAddOrEditRemoteSourceDialog(
  BuildContext context, {
  RemoteMediaSource? existing,
  Future<List<LanDiscoveredServer>> Function() discoverLan =
      LanDiscoveryClient.discover,
}) {
  return showAppDialog<void>(
    context: context,
    maxWidth: AppModalWidth.standard,
    builder: (_) =>
        _RemoteSourceEditDialog(existing: existing, discoverLan: discoverLan),
  );
}

Future<void> showManageRemoteSourcesDialog(BuildContext context) {
  return showAppDialog<void>(
    context: context,
    maxWidth: AppModalWidth.standard,
    builder: (_) => _ManageRemoteSourcesDialog(feedbackContext: context),
  );
}

sealed class _SourceMenuAction {
  const _SourceMenuAction();
}

final class _SelectLocalAction extends _SourceMenuAction {
  const _SelectLocalAction();
}

final class _SelectRemoteAction extends _SourceMenuAction {
  const _SelectRemoteAction(this.sourceId);
  final String sourceId;
}

final class _AddRemoteSourceAction extends _SourceMenuAction {
  const _AddRemoteSourceAction();
}

final class _ManageRemoteSourcesAction extends _SourceMenuAction {
  const _ManageRemoteSourcesAction();
}

class _SourceMenuViewState {
  const _SourceMenuViewState({
    required this.sources,
    required this.selected,
    required this.offlineIds,
  });

  final List<RemoteMediaSource> sources;
  final RemoteMediaSource? selected;
  final Set<String> offlineIds;

  @override
  bool operator ==(Object other) =>
      other is _SourceMenuViewState &&
      selected == other.selected &&
      listEquals(sources, other.sources) &&
      setEquals(offlineIds, other.offlineIds);

  @override
  int get hashCode => Object.hash(
    selected,
    Object.hashAll(sources),
    Object.hashAllUnordered(offlineIds),
  );
}

class LibrarySourceMenuButton extends ConsumerWidget {
  const LibrarySourceMenuButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final controller = ref.read(remoteLibraryControllerProvider);
    final menuState = ref.watch(
      remoteLibraryControllerProvider.select(
        (c) => _SourceMenuViewState(
          sources: List<RemoteMediaSource>.of(c.sources),
          selected: c.selectedSource,
          offlineIds: {
            for (final source in c.sources)
              if (c.isSourceOffline(source.id)) source.id,
          },
        ),
      ),
    );
    final sources = menuState.sources;
    final selected = menuState.selected;
    final offlineIds = menuState.offlineIds;
    final cs = Theme.of(context).colorScheme;

    final IconData buttonIcon = selected == null
        ? Icons.dns_rounded
        : (selected.isLan
              ? Icons.desktop_windows_rounded
              : Icons.cloud_done_rounded);

    Widget activeCheck() =>
        Icon(Icons.check_rounded, size: 18, color: cs.primary);

    Widget? trailingForSource(RemoteMediaSource source) {
      if (offlineIds.contains(source.id)) {
        return Icon(
          Icons.cloud_off_rounded,
          size: 16,
          color: cs.onSurface.withValues(alpha: 0.38),
        );
      }
      return selected?.id == source.id ? activeCheck() : null;
    }

    return UnifiedPopupMenuButton<_SourceMenuAction>(
      key: const ValueKey<String>('library_source_menu_button'),
      onOpened: () => unawaited(controller.probeAllSourcesConnection()),
      icon: buttonIcon,
      iconColor: selected == null ? null : cs.primary,
      tooltip: i18n.tr('remote_source_manage'),
      iconSize: 20,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 38, height: 38),
      entries: <UnifiedMenuEntry<_SourceMenuAction>>[
        UnifiedMenuEntry<_SourceMenuAction>.action(
          value: const _SelectLocalAction(),
          icon: Icons.library_music_rounded,
          label: i18n.tr('music_library'),
          trailing: selected == null ? activeCheck() : null,
        ),
        for (final source in sources)
          UnifiedMenuEntry<_SourceMenuAction>.action(
            value: _SelectRemoteAction(source.id),
            icon: source.isLan
                ? Icons.desktop_windows_rounded
                : Icons.cloud_rounded,
            label: source.name,
            enabled: !controller.isSourceOffline(source.id),
            trailing: trailingForSource(source),
          ),
        const UnifiedMenuEntry<_SourceMenuAction>.divider(),
        UnifiedMenuEntry<_SourceMenuAction>.action(
          value: const _AddRemoteSourceAction(),
          icon: Icons.add_rounded,
          label: i18n.tr('remote_source_add'),
        ),
        if (sources.isNotEmpty)
          UnifiedMenuEntry<_SourceMenuAction>.action(
            value: const _ManageRemoteSourcesAction(),
            icon: Icons.tune_rounded,
            label: i18n.tr('remote_source_manage'),
          ),
      ],
      onSelected: (action) {
        switch (action) {
          case _SelectLocalAction():
            controller.selectSource(null);
          case _SelectRemoteAction(:final sourceId):
            controller.selectSource(sourceId);
          case _AddRemoteSourceAction():
            unawaited(showAddOrEditRemoteSourceDialog(context));
          case _ManageRemoteSourcesAction():
            unawaited(showManageRemoteSourcesDialog(context));
        }
      },
    );
  }
}

UndoableRemovalKey remoteWorkRemovalKey(RemoteLibraryWork work) =>
    UndoableRemovalKey('remote_library', work.uniqueKey);

Future<bool> stageRemoteWorkRemoval(
  BuildContext context,
  WidgetRef ref,
  RemoteLibraryWork work,
) async {
  final remoteController = ref.read(remoteLibraryControllerProvider);
  final i18n = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appLanguageProviderInstanceProvider);
  final source = remoteController.sourceById(work.sourceId);
  if (source != null && source.isLan && !source.allowEdit) {
    showAppSnackBar(
      context,
      i18n.tr('remote_source_edit_disabled'),
      tone: AppFeedbackTone.warning,
    );
    return false;
  }
  return showUndoableRemovalFeedback(
    context,
    service: ref.read(undoableRemovalServiceProvider),
    action: UndoableRemovalAction(
      key: remoteWorkRemovalKey(work),
      commit: () => remoteController.commitRemoveWorks(work.sourceId, <String>[
        work.workId,
      ]),
      undo: () {},
    ),
    message: i18n.tr('folder_removed'),
    batchMessage: (count) => i18n.tr('items_removed_count', {'count': count}),
    undoLabel: i18n.tr('undo'),
    failureMessage: i18n.tr('removal_failed'),
  );
}

Future<void> stageRemoteBatchWorksRemoval({
  required BuildContext context,
  required WidgetRef ref,
  required List<RemoteLibraryWork> works,
  required VoidCallback exitSelectionMode,
}) async {
  if (works.isEmpty) return;
  final remoteController = ref.read(remoteLibraryControllerProvider);
  final source = remoteController.sourceById(works.first.sourceId);
  if (source != null && source.isLan && !source.allowEdit) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr('remote_source_edit_disabled'),
      tone: AppFeedbackTone.warning,
    );
    return;
  }
  unawaited(
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.destructive),
  );
  exitSelectionMode();
  for (final work in works) {
    if (!context.mounted) break;
    await stageRemoteWorkRemoval(context, ref, work);
  }
}

Future<void> addRemoteBatchWorksToPlaylist({
  required BuildContext context,
  required WidgetRef ref,
  required List<RemoteLibraryWork> works,
  required VoidCallback exitSelectionMode,
}) async {
  if (works.isEmpty) return;
  unawaited(
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
  );
  final addedCount = await ref
      .read(remoteLibraryControllerProvider)
      .launchBatchWorksQueue(works);
  if (!context.mounted) return;
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  exitSelectionMode();
  showAppSnackBar(
    context,
    addedCount > 0
        ? i18n.tr('batch_added_to_playlist', {'count': addedCount.toString()})
        : i18n.tr('operation_failed_retry'),
    tone: addedCount > 0
        ? AppFeedbackTone.success
        : AppFeedbackTone.destructive,
    icon: addedCount > 0
        ? Icons.playlist_add_check_rounded
        : Icons.error_outline_rounded,
  );
}

Future<void> toggleRemoteBatchWorksPinned({
  required BuildContext context,
  required WidgetRef ref,
  required String sourceId,
  required List<String> workIds,
  required VoidCallback exitSelectionMode,
}) async {
  if (workIds.isEmpty) return;
  final remoteController = ref.read(remoteLibraryControllerProvider);
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  unawaited(
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
  );
  exitSelectionMode();
  try {
    await remoteController.toggleWorksPinned(sourceId, workIds);
  } on HttpException catch (error) {
    if (!context.mounted) return;
    final key = error.message.contains('remote_source_edit_disabled')
        ? 'remote_source_edit_disabled'
        : 'operation_failed_retry';
    showAppSnackBar(context, i18n.tr(key), tone: AppFeedbackTone.warning);
  } on Object {
    if (!context.mounted) return;
    showAppSnackBar(
      context,
      i18n.tr('operation_failed_retry'),
      tone: AppFeedbackTone.destructive,
    );
  }
}

typedef RemoteLibraryProjection = ({
  List<RemoteLibraryWork> works,
  Map<String, int> indexById,
});

const emptyRemoteLibraryProjection = (
  works: <RemoteLibraryWork>[],
  indexById: <String, int>{},
);

final remoteLibraryBrowseProjectionProvider = FutureProvider.autoDispose
    .family<RemoteLibraryProjection, String>(_loadRemoteProjection);

final remoteLibrarySearchProjectionProvider = FutureProvider.autoDispose
    .family<
      RemoteLibraryProjection,
      ({String sourceId, String query, SearchFilters filters})
    >(
      (ref, request) => _loadRemoteProjection(
        ref,
        request.sourceId,
        query: request.query,
        filters: request.filters,
      ),
    );

typedef _RemoteProjectionInput = ({
  List<RemoteLibraryWork> works,
  Set<UndoableRemovalKey> hidden,
  LibrarySortCriterion criterion,
  bool ascending,
  WorkNameDisplay workNameDisplay,
  Map<String, int> localPlaybackTimes,
  String? query,
  SearchFilters filters,
});

// Keep the last query for each live catalog, including while the search editor
// is visible. A catalog refresh releases its old cache with its work list.
final _recentRemoteSearch =
    Expando<
      ({_RemoteProjectionInput input, FutureOr<RemoteLibraryProjection> result})
    >();

final _remoteLibraryPlaybackTimesProvider = FutureProvider.autoDispose
    .family<Map<String, int>, String>((ref, sourceId) {
      final controller = ref.watch(remoteLibraryControllerProvider.notifier);
      final works = ref.watch(
        remoteLibraryControllerProvider.select((c) => c.worksFor(sourceId)),
      );
      final subscription = controller.playbackTimesChanged.listen((_) {
        ref.invalidateSelf();
      });
      ref.onDispose(() => unawaited(subscription.cancel()));
      return controller.loadLatestPlaybackTimes(works);
    });

Future<RemoteLibraryProjection> _loadRemoteProjection(
  Ref ref,
  String sourceId, {
  String? query,
  SearchFilters filters = emptySearchFilters,
}) async {
  final works = ref.watch(
    remoteLibraryControllerProvider.select((c) => c.worksFor(sourceId)),
  );
  final hidden = ref.watch(
    undoableRemovalStateProvider.select((state) => state.hiddenKeys),
  );
  final (criterion, ascending) = ref.watch(
    settingsStateProvider.select(
      (state) => (
        state.value?.librarySortCriterion ?? LibrarySortCriterion.name,
        state.value?.librarySortAscending ?? true,
      ),
    ),
  );
  if (works.isEmpty) return emptyRemoteLibraryProjection;
  final workNameDisplay = ref.watch(workNameDisplayProvider);
  final localPlaybackTimes = criterion == LibrarySortCriterion.playbackTime
      ? await ref.watch(_remoteLibraryPlaybackTimesProvider(sourceId).future)
      : const <String, int>{};
  final input = (
    works: works,
    hidden: hidden,
    criterion: criterion,
    ascending: ascending,
    workNameDisplay: workNameDisplay,
    localPlaybackTimes: localPlaybackTimes,
    query: query,
    filters: filters,
  );
  final cached = query == null ? null : _recentRemoteSearch[works];
  if (cached != null && cached.input == input) return cached.result;
  final projected = works.length < 128
      ? Future(() => _buildRemoteProjection(input))
      : compute(
          _buildRemoteProjection,
          input,
          debugLabel: 'remote_library_projection',
        );
  if (query == null) return projected;

  final request = (input: input, result: projected);
  _recentRemoteSearch[works] = request;
  return projected.then(
    (result) {
      if (_recentRemoteSearch[works] == request) {
        _recentRemoteSearch[works] = (input: input, result: result);
      }
      return result;
    },
    onError: (Object error, StackTrace stackTrace) {
      if (_recentRemoteSearch[works] == request) {
        _recentRemoteSearch[works] = null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    },
  );
}

RemoteLibraryProjection _buildRemoteProjection(_RemoteProjectionInput input) {
  final visible = input.hidden.isEmpty
      ? input.works
      : input.works.where(
          (work) => !input.hidden.contains(remoteWorkRemovalKey(work)),
        );
  final sorted = sortRemoteLibraryWorks(
    input.query == null
        ? visible
        : filterRemoteLibraryWorks(
            visible,
            elements: parseSearchElements(input.query!) ?? emptySearchElements,
            filters: input.filters,
          ),
    criterion: input.criterion,
    ascending: input.ascending,
    workNameDisplay: input.workNameDisplay,
    localPlaybackTimes: input.localPlaybackTimes,
  );
  return (
    works: sorted,
    indexById: {for (final (index, work) in sorted.indexed) work.workId: index},
  );
}

List<RemoteLibraryWork> filterRemoteLibraryWorks(
  Iterable<RemoteLibraryWork> works, {
  required SearchElements elements,
  required SearchFilters filters,
}) {
  final allLower = <String>[for (final t in elements.all) t.toLowerCase()];
  final anyLower = <String>[for (final t in elements.any) t.toLowerCase()];
  final hasTerms = allLower.isNotEmpty || anyLower.isNotEmpty;

  return works
      .where((w) {
        if (filters.hasSubtitle != null &&
            w.hasSubtitle != filters.hasSubtitle) {
          return false;
        }
        if (!matchesSearchMetadata(
          filters,
          rating: w.rating,
          userRating: w.userRating,
          listenStatus: WorkListenStatus.tryFromWireValue(w.listenStatus),
          duration: w.durationMs > 0
              ? Duration(milliseconds: w.durationMs)
              : null,
          releaseDate: w.releaseDateMs == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(w.releaseDateMs!),
        )) {
          return false;
        }
        if (!hasTerms) return true;
        final haystack =
            '${w.title}\n${w.folderName}\n${w.rjCode}\n${w.circleName}\n'
                    '${w.voiceActors.join('\n')}\n${w.tags.join('\n')}'
                .toLowerCase();
        for (final term in allLower) {
          if (!haystack.contains(term)) return false;
        }
        if (anyLower.isNotEmpty) {
          var matchedAny = false;
          for (final term in anyLower) {
            if (haystack.contains(term)) {
              matchedAny = true;
              break;
            }
          }
          if (!matchedAny) return false;
        }
        return true;
      })
      .toList(growable: false);
}

Future<void> refreshRemoteSourceWithFeedback(
  BuildContext context,
  WidgetRef ref,
  String sourceId, {
  required bool syncProgress,
  bool showSuccessFeedback = true,
  bool showLoadingSnackbar = false,
}) async {
  final i18n = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appLanguageProviderInstanceProvider);
  final primaryColor = Theme.of(context).colorScheme.primary;
  final controller = ref.read(remoteLibraryControllerProvider);
  final beforeWorks = List<RemoteLibraryWork>.of(controller.worksFor(sourceId));
  if (showLoadingSnackbar && context.mounted) {
    showAppSnackBar(
      context,
      i18n.tr('loading_dot'),
      icon: Icons.sync_rounded,
      iconColor: primaryColor,
    );
  }
  var syncChanged = false;
  var syncFailed = false;
  var partialSync = false;
  try {
    final List<RemoteLibraryWork> afterWorks;
    if (syncProgress) {
      afterWorks = await controller.pullRefreshAndSync(
        sourceId,
        onSyncFailed: () => syncFailed = true,
        onSyncSummary: (summary) {
          partialSync = summary.failures > 0;
          if (summary.hasChanges) syncChanged = true;
        },
      );
    } else {
      afterWorks = await controller.refreshSource(sourceId);
    }
    if (!showSuccessFeedback || !context.mounted) return;
    if (syncFailed || partialSync) {
      showAppSnackBar(
        context,
        i18n.tr(syncFailed ? 'remote_sync_failed' : 'remote_sync_partial'),
        tone: AppFeedbackTone.warning,
      );
      return;
    }
    final beforeById = <String, RemoteLibraryWork>{
      for (final work in beforeWorks) work.workId: work,
    };
    final afterIds = <String>{for (final work in afterWorks) work.workId};
    var addedCount = 0;
    var modified = false;
    for (final work in afterWorks) {
      final previous = beforeById[work.workId];
      if (previous == null) {
        addedCount++;
      } else if (!work.hasSameContent(previous)) {
        modified = true;
      }
    }
    final removedCount = beforeById.keys
        .where((id) => !afterIds.contains(id))
        .length;
    if (addedCount > 0) {
      showAppSnackBar(
        context,
        i18n.tr('remote_source_refresh_added', {'count': addedCount}),
        tone: AppFeedbackTone.success,
        icon: Icons.check_circle_outline_rounded,
      );
    } else if (removedCount > 0 || modified || syncChanged) {
      showAppSnackBar(
        context,
        i18n.tr('remote_source_refresh_updated'),
        tone: AppFeedbackTone.success,
        icon: Icons.sync_rounded,
      );
    } else {
      showAppSnackBar(
        context,
        i18n.tr('remote_source_refresh_no_changes'),
        icon: Icons.check_circle_outline_rounded,
        iconColor: primaryColor,
      );
    }
  } on Object catch (error) {
    if (!context.mounted) return;
    final isAuth =
        error is HttpException &&
        error.message.contains('remote_source_unauthorized');
    showAppSnackBar(
      context,
      i18n.tr(
        isAuth ? 'remote_source_auth_failed' : 'remote_source_load_failed',
      ),
      tone: AppFeedbackTone.destructive,
    );
  }
}

class RemoteLibraryBrowseView extends ConsumerStatefulWidget {
  const RemoteLibraryBrowseView({
    super.key,
    required this.source,
    required this.scrollController,
    required this.topPadding,
    required this.bottomPadding,
    this.isSelectionMode = false,
    this.selectedWorkIds = const <String>{},
    this.onEnterSelectionMode,
    this.onToggleSelection,
  });

  final RemoteMediaSource source;
  final ScrollController scrollController;
  final double topPadding;
  final double bottomPadding;
  final bool isSelectionMode;
  final Set<String> selectedWorkIds;
  final ValueChanged<RemoteLibraryWork>? onEnterSelectionMode;
  final ValueChanged<RemoteLibraryWork>? onToggleSelection;

  @override
  ConsumerState<RemoteLibraryBrowseView> createState() =>
      _RemoteLibraryBrowseViewState();
}

class _RemoteLibraryBrowseViewState
    extends ConsumerState<RemoteLibraryBrowseView> {
  final GlobalKey<GlassRefreshIndicatorState> _refreshKey = GlobalKey();
  final _masonryGridKey = GlobalKey();
  List<RemoteLibraryWork>? _cachedAnchorWorks;
  List<String> _cachedAnchorIds = const <String>[];
  LibraryCoverUiController? _coverUi;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _tickerModeEnabled = true;
  ModalRoute<dynamic>? _route;

  List<String> _anchorIdsFor(List<RemoteLibraryWork> works) {
    if (!identical(_cachedAnchorWorks, works)) {
      _cachedAnchorWorks = works;
      _cachedAnchorIds = [for (final work in works) work.uniqueKey];
    }
    return _cachedAnchorIds;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _maybeLoadInitialCatalog();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = TickerMode.getValuesNotifier(context);
    if (!identical(notifier, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_handleActivityChanged);
      _tickerModeNotifier = notifier;
      notifier.addListener(_handleActivityChanged);
    }
    _route = ModalRoute.of(context);
    _handleActivityChanged();
  }

  void _handleActivityChanged() {
    _tickerModeEnabled = _tickerModeNotifier?.value.enabled ?? true;
    _coverUi?.refreshBrowsePrefetch(this);
  }

  @override
  void didUpdateWidget(covariant RemoteLibraryBrowseView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.id != widget.source.id) {
      _coverUi?.cancelBrowsePrefetch(this);
      _maybeLoadInitialCatalog();
    }
  }

  @override
  void dispose() {
    _coverUi?.cancelBrowsePrefetch(this);
    _tickerModeNotifier?.removeListener(_handleActivityChanged);
    super.dispose();
  }

  void _maybeLoadInitialCatalog() {
    final ctrl = ref.read(remoteLibraryControllerProvider);
    if (!ctrl.hasLoadedCatalog(widget.source.id) &&
        !ctrl.isLoading(widget.source.id) &&
        ctrl.errorFor(widget.source.id) == null) {
      unawaited(_loadCatalog(syncProgress: false, showSuccessFeedback: false));
    }
  }

  Future<void> _refresh() => _loadCatalog(syncProgress: true);

  Future<void> _loadCatalog({
    required bool syncProgress,
    bool showSuccessFeedback = true,
  }) => refreshRemoteSourceWithFeedback(
    context,
    ref,
    widget.source.id,
    syncProgress: syncProgress,
    showSuccessFeedback: showSuccessFeedback,
  );

  Widget _buildCard(
    RemoteLibraryWork work, {
    WorkLibraryDisplayMode displayMode = WorkLibraryDisplayMode.list,
    double? gridContentWidth,
    bool? isHidden,
    bool? isOffline,
  }) {
    return BrowseAnchor(
      id: work.uniqueKey,
      child: RemoteWorkCardTile(
        work: work,
        displayMode: displayMode,
        gridContentWidth: gridContentWidth,
        isHidden: isHidden,
        isOffline: isOffline,
        isSelectionMode: widget.isSelectionMode,
        isSelected: widget.selectedWorkIds.contains(work.workId),
        onLongPress: widget.onEnterSelectionMode == null
            ? null
            : () => widget.onEnterSelectionMode!(work),
        onToggleSelect: widget.onToggleSelection == null
            ? null
            : () => widget.onToggleSelection!(work),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final language =
        ref.watch(appLanguageStateProvider).value?.language ?? i18n.language;
    final workNameDisplay = ref.watch(workNameDisplayProvider);
    final coverResolution = ref.watch(coverImageResolutionProvider);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final sourceId = widget.source.id;
    final isOffline = ref.watch(
      remoteLibraryControllerProvider.select(
        (c) => c.isSourceOffline(sourceId),
      ),
    );
    final hiddenKeys = ref.watch(
      undoableRemovalStateProvider.select((state) => state.hiddenKeys),
    );
    final activeSource = ref.watch(
      remoteLibraryControllerProvider.select(
        (c) => c.sourceById(sourceId) ?? widget.source,
      ),
    );
    final hasLoadedCatalog = ref.watch(
      remoteLibraryControllerProvider.select(
        (c) => c.hasLoadedCatalog(sourceId),
      ),
    );
    final projectionProvider = remoteLibraryBrowseProjectionProvider(sourceId);
    final projection = ref.watch(projectionProvider);
    final catalogError = ref.watch(
      remoteLibraryControllerProvider.select((c) => c.errorFor(sourceId)),
    );
    final error = catalogError ?? projection.error;
    final works = projection.value?.works ?? const <RemoteLibraryWork>[];
    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;
    final cs = Theme.of(context).colorScheme;
    final initialLoading =
        (!hasLoadedCatalog && error == null) ||
        (projection.isLoading && works.isEmpty);
    _coverUi = ref.read(libraryCoverUiControllerProvider);
    if (initialLoading || works.isEmpty || isOffline) {
      _coverUi!.cancelBrowsePrefetch(this);
    }

    final errorLabelKey =
        error is HttpException &&
            error.message.contains('remote_source_unauthorized')
        ? 'remote_source_auth_failed'
        : 'remote_source_load_failed';

    return BrowsePageScroll(
      pageKey: 'remote_library_$sourceId',
      controller: widget.scrollController,
      restoreReady: !initialLoading,
      child: AppPageContentTransition.deferred(
        prepared: !initialLoading,
        isReady: !initialLoading,
        holdPlaceholder: initialLoading,
        animatePlaceholder: true,
        placeholder: LibraryLoadingSkeleton(
          bottomInset: widget.bottomPadding,
          topInset: widget.topPadding,
        ),
        builder: (_) => GlassRefreshIndicator(
          key: _refreshKey,
          lockChildWhileRefreshing: true,
          color: cs.primary,
          backgroundColor: cs.surfaceContainerHighest,
          edgeOffset: widget.topPadding,
          displacement: 32,
          triggerMode: GlassRefreshIndicatorTriggerMode.anywhere,
          onRefresh: _refresh,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final metrics = ResponsiveLibraryCardGridMetrics.resolve(
                constraints.maxWidth,
                isGridMode: isGridMode,
              );
              final columns = metrics.columns;
              final gridContentWidth = metrics.gridContentWidth;
              final physics = AlwaysScrollableScrollPhysics(
                parent: GlassRefreshIndicatorScrollPhysics(
                  isIndicatorVisible: () =>
                      _refreshKey.currentState?.isIndicatorVisible ?? false,
                ),
              );

              if (works.isEmpty) {
                final availableHeight =
                    constraints.maxHeight -
                    widget.topPadding -
                    widget.bottomPadding;
                return ListView(
                  controller: widget.scrollController,
                  padding: EdgeInsets.fromLTRB(
                    AppSpacing.xl,
                    widget.topPadding,
                    AppSpacing.xl,
                    widget.bottomPadding,
                  ),
                  physics: physics,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: availableHeight > 0 ? availableHeight : 0,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.xl,
                              vertical: 40,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                AppDesignTokens.of(context).radiusOverlay,
                              ),
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  cs.surfaceContainerHigh.withValues(
                                    alpha: 0.6,
                                  ),
                                  cs.surfaceContainerLow.withValues(alpha: 0.4),
                                ],
                              ),
                              border: Border.all(
                                color: appOverlayBorderColor(
                                  cs,
                                  AppDesignTokens.of(context),
                                ),
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  error != null
                                      ? Icons.cloud_off_rounded
                                      : (activeSource.isLan
                                            ? Icons.desktop_windows_rounded
                                            : Icons.cloud_rounded),
                                  size: 40,
                                  color: error != null ? cs.error : cs.primary,
                                ),
                                const SizedBox(height: AppSpacing.md),
                                Text(
                                  i18n.tr(
                                    error != null
                                        ? errorLabelKey
                                        : 'remote_source_empty',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: AppSpacing.md),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    AppPrimaryButton(
                                      expanded: false,
                                      onPressed: () {
                                        if (projection.hasError) {
                                          ref.invalidate(projectionProvider);
                                        }
                                        if (!projection.hasError ||
                                            catalogError != null) {
                                          unawaited(_refresh());
                                        }
                                      },
                                      label: i18n.tr('retry'),
                                    ),
                                    AppSecondaryButton(
                                      expanded: false,
                                      onPressed: () =>
                                          showAddOrEditRemoteSourceDialog(
                                            context,
                                            existing: activeSource,
                                          ),
                                      label: i18n.tr('edit'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              }

              BrowsePageScroll.setAnchorIds(
                context,
                _anchorIdsFor(works),
                columnCount: isGridMode ? null : columns,
                rowExtent: isGridMode
                    ? null
                    : LibraryLikeCardMetrics.rootTileHeight,
                topPadding: widget.topPadding,
                masonryGridKey: isGridMode ? _masonryGridKey : null,
              );
              if (!isOffline) {
                final library = ref.read(libraryFacadeProvider);
                final logicalCoverWidth = isGridMode
                    ? (gridContentWidth ?? 160.0)
                    : LibraryLikeCardMetrics.coverHeight *
                          LibraryLikeCardMetrics.coverAspectRatio;
                _coverUi!.updateBrowsePrefetch(
                  owner: this,
                  context: context,
                  scrollController: widget.scrollController,
                  source: works,
                  itemCount: works.length,
                  columnCount: columns,
                  topPadding: widget.topPadding,
                  rowExtent: LibraryLikeCardMetrics.rootTileHeight,
                  masonryGridKey: isGridMode ? _masonryGridKey : null,
                  cacheWidth: coverThumbnailCacheWidth(
                    logicalWidth: logicalCoverWidth,
                    devicePixelRatio: devicePixelRatio,
                    resolution: coverResolution,
                  ),
                  coverAt: (index) {
                    final url = works[index].coverUrl;
                    if (url == null || url.isEmpty) return null;
                    return library.coverPathFutureForRemoteCover(url);
                  },
                  isActive: () =>
                      mounted &&
                      _tickerModeEnabled &&
                      _route?.isCurrent != false,
                );
              }

              return WorkCardThemeScope.provide(
                context,
                listTagLineMaxWidth: metrics.listTagLineMaxWidth,
                child: LibraryCardRenderScope(
                  i18n: i18n,
                  language: language,
                  workNameDisplay: workNameDisplay,
                  coverResolution: coverResolution,
                  devicePixelRatio: devicePixelRatio,
                  child: CustomScrollView(
                    controller: widget.scrollController,
                    clipBehavior: Clip.none,
                    cacheExtent: 480,
                    physics: physics,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          LibraryLikeCardMetrics.listHorizontalPadding,
                          widget.topPadding,
                          LibraryLikeCardMetrics.listHorizontalPadding,
                          widget.bottomPadding,
                        ),
                        sliver: buildResponsiveLibraryCardsSliver(
                          masonryKey: _masonryGridKey,
                          isGridMode: isGridMode,
                          metrics: metrics,
                          layoutKey: works,
                          itemCount: works.length,
                          itemBuilder: (_, index) {
                            final work = works[index];
                            return _buildCard(
                              work,
                              displayMode: displayMode,
                              gridContentWidth: gridContentWidth,
                              isOffline: isOffline,
                              isHidden:
                                  hiddenKeys.isNotEmpty &&
                                  hiddenKeys.contains(
                                    remoteWorkRemovalKey(work),
                                  ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Renders a [RemoteLibraryWork] with the exact same surface, padding,
/// [CoverArtworkFrame] + [DurationOverlay] + [WorkListenStatusBadge], metadata
/// lines, and [LibraryLikeCardActions] as local [RootFolderCardContent].
Future<void> _downloadRemoteWork(
  BuildContext context,
  WidgetRef ref,
  RemoteLibraryWork work,
) async {
  final ctrl = ref.read(remoteLibraryControllerProvider);
  final lang = ref.read(appLanguageProviderInstanceProvider);
  final manager = ref.read(asmrDownloadManagerProvider);
  String? destination;
  try {
    if (manager == null) throw StateError('Downloads unavailable');
    destination = await manager.pickDestinationFolder(
      dialogTitle: lang.tr('asmr_download_choose_path'),
    );
  } on Object {
    if (context.mounted) {
      showAppSnackBar(
        context,
        lang.tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
      );
    }
    return;
  }
  if (!context.mounted ||
      destination == null ||
      destination.trim().isEmpty ||
      ctrl.isSourceOffline(work.sourceId)) {
    return;
  }
  final synthetic = RemoteLibraryWorkDetail.buildDownloadableWork(work);
  await Navigator.of(context).push<AsmrDownloadPageResult>(
    buildAppPageRoute<AsmrDownloadPageResult>(
      context: context,
      child: AsmrDownloadPage(
        work: synthetic,
        customDestinationRoot: destination,
        customTreeLoader: () => ctrl.ensureWorkTree(work),
      ),
    ),
  );
}

Future<void> _playRemoteWork(
  BuildContext context,
  WidgetRef ref,
  RemoteLibraryWork work,
) async {
  final controller = ref.read(remoteLibraryControllerProvider);
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  final beforeEpoch = controller.directPlayEpoch;
  String? messageKey;
  try {
    if (await controller.playWork(work)) return;
    if (controller.directPlayEpoch > beforeEpoch + 1) return;
    messageKey = switch (controller.lastPlayWorkOutcome) {
      RemoteWorkPlayOutcome.started || RemoteWorkPlayOutcome.superseded => null,
      RemoteWorkPlayOutcome.empty => 'no_audio_found',
      RemoteWorkPlayOutcome.failed => 'operation_failed_retry',
    };
  } catch (error, stack) {
    if (controller.directPlayEpoch > beforeEpoch + 1) return;
    AppLogService.warning(
      'remote_work_playback_failed',
      error: error,
      stackTrace: stack,
    );
    messageKey = 'operation_failed_retry';
  }
  if (messageKey != null && context.mounted) {
    showAppSnackBar(context, i18n.tr(messageKey), tone: AppFeedbackTone.warning);
  }
}

List<ItemCommand> remoteItemActions(
  BuildContext context,
  WidgetRef ref,
  List<RemoteLibraryWork> works, {
  VoidCallback? exit,
  VoidCallback? select,
}) {
  if (works.isEmpty) return const [];
  final first = works.first;
  final controller = ref.read(remoteLibraryControllerProvider);
  final source = controller.sourceById(first.sourceId);
  if (source == null ||
      controller.isSourceOffline(first.sourceId) ||
      !works.every((w) => w.sourceId == first.sourceId)) {
    return const [];
  }
  final selecting = exit != null;
  final done = exit ?? () {};
  final ids = works.map((w) => w.workId).toList();
  final canCollect =
      works.every(controller.canCollectRemoteWork) &&
      canCollectWorks(ref, watch: selecting);
  final collected =
      canCollect &&
      works.length == 1 &&
      isWorkCollected(ref, CollectionWork.remote(first), watch: selecting);
  final ready = selecting
      ? ref.watch(coreRuntimeReadyProvider)
      : ref.read(coreRuntimeReadyProvider);
  return resolveItemActions(
    ref.read(appLanguageProviderInstanceProvider),
    {
      if (ready) ...{
        ItemAction.play: works.length == 1
            ? () => _playRemoteWork(context, ref, first)
            : () => playCollection(
                context,
                ref,
                works.map(CollectionWork.remote).toList(),
                name: first.title,
              ),
        ItemAction.playlist: () => addRemoteBatchWorksToPlaylist(
          context: context,
          ref: ref,
          works: works,
          exitSelectionMode: done,
        ),
        ItemAction.queue: () => addWorksToQueue(
          context,
          ref,
          works.map(CollectionWork.remote).toList(),
          onAdded: exit,
        ),
      },
      if (canCollect)
        (collected ? ItemAction.collected : ItemAction.collect): () async {
          if (await chooseWorkGroups(
                context,
                ref,
                works.map(CollectionWork.remote).toList(),
              ) &&
              context.mounted) {
            done();
          }
        },
      if (ref.read(asmrDownloadManagerProvider) != null)
        ItemAction.downloadLocal: () =>
            _downloadRemoteWork(context, ref, first),
      (works.every((w) => w.isPinned)
          ? ItemAction.unpin
          : ItemAction.pin): () => toggleRemoteBatchWorksPinned(
        context: context,
        ref: ref,
        sourceId: first.sourceId,
        workIds: ids,
        exitSelectionMode: done,
      ),
      if (source.allowEdit)
        ItemAction.review: () =>
            openRemoteWorkReviewEditor(context, ref, first),
      if (source.canEditMetadata) ...{
        ItemAction.editInfo: () =>
            openRemoteWorkDetailEditor(context, ref, first),
        ItemAction.metadata: () {
          done();
          Navigator.of(context).push(
            buildAppPageRoute<void>(
              context: context,
              child: DlsiteMetadataBatchPage(
                remoteSourceId: first.sourceId,
                initialRemoteWorkIds: ids.toSet(),
                initialScope: DlsiteMetadataBatchScope.all,
              ),
            ),
          );
        },
      },
      ItemAction.select: select,
      if (!source.isLan || source.allowEdit)
        ItemAction.remove: () => stageRemoteBatchWorksRemoval(
          context: context,
          ref: ref,
          works: works,
          exitSelectionMode: done,
        ),
    },
    count: works.length,
    selecting: selecting,
  );
}

class RemoteWorkCardTile extends ConsumerWidget {
  const RemoteWorkCardTile({
    super.key,
    required this.work,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
    this.isHidden,
    this.isOffline,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onLongPress,
    this.onToggleSelect,
  });

  final RemoteLibraryWork work;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final bool? isHidden;
  final bool? isOffline;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    final bool isHidden =
        this.isHidden ??
        ref.watch(isUndoableRemovalHiddenProvider(remoteWorkRemovalKey(work)));
    final bool isOffline =
        this.isOffline ??
        ref.watch(
          remoteLibraryControllerProvider.select(
            (c) => c.isSourceOffline(work.sourceId),
          ),
        );
    final AppLanguageProvider i18n =
        renderScope?.i18n ?? ref.read(appLanguageProviderInstanceProvider);
    final WorkNameDisplay workNameDisplay =
        renderScope?.workNameDisplay ?? ref.watch(workNameDisplayProvider);
    final CoverImageResolution resolution =
        renderScope?.coverResolution ?? ref.watch(coverImageResolutionProvider);
    final double devicePixelRatio =
        renderScope?.devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context);
    final labels = renderScope?.labels;
    final themeScope = WorkCardThemeScope.readOf(context);
    final cs = themeScope?.colorScheme ?? Theme.of(context).colorScheme;
    final platform = themeScope?.platform ?? Theme.of(context).platform;
    final coverBorderColor = themeScope?.coverBorderColor;
    final coverUrl = work.coverUrl;
    final status = WorkListenStatus.tryFromWireValue(work.listenStatus);
    final duration = Duration(milliseconds: work.durationMs);

    final displayTitle = workNameDisplay.resolve(
      workTitle: work.title,
      folderName: work.folderName,
    );

    Widget buildCover(double coverWidth) {
      final coverHeight = coverWidth / kStandardCoverAspectRatio;
      final coverCacheWidth = coverThumbnailCacheWidth(
        logicalWidth: coverWidth,
        devicePixelRatio: devicePixelRatio,
        resolution: resolution,
      );
      final fallbackIconSize = math.min(coverWidth, coverHeight);
      final Widget rawCover;
      if (coverUrl == null || coverUrl.isEmpty) {
        rawCover = CoverFallbackArtwork(
          iconSize: fallbackIconSize,
          primaryColor: cs.primary,
          devicePixelRatio: devicePixelRatio,
        );
      } else {
        rawCover = RemoteWorkCardCover(
          url: coverUrl,
          cacheWidth: coverCacheWidth,
          fallbackIconSize: fallbackIconSize,
          fallbackPrimaryColor: cs.primary,
          devicePixelRatio: devicePixelRatio,
        );
      }

      return SizedBox(
        width: coverWidth,
        height: coverHeight,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            SizedBox(
              width: coverWidth,
              height: coverHeight,
              child: CoverArtworkFrame(
                clipBehavior: Clip.hardEdge,
                showShadow: false,
                showBorder: true,
                borderColor: coverBorderColor,
                borderRadius: BorderRadius.circular(
                  LibraryLikeCardMetrics.coverRadiusOf(context),
                ),
                child: rawCover,
              ),
            ),
            if (status != null)
              Positioned(
                left: 4,
                top: 4,
                child: WorkListenStatusBadge(
                  status: status,
                  label:
                      labels?.listenStatusLabel(status) ??
                      i18n.tr(workListenStatusTranslationKey(status)),
                ),
              ),
            if (duration > Duration.zero)
              Positioned(
                left: 4,
                bottom: 4,
                child: DurationOverlay(duration: duration),
              ),
            Positioned(
              right: -2,
              bottom: -2,
              child: LibrarySelectionIndicator(
                path: work.uniqueKey,
                isSelected: isSelected,
              ),
            ),
            Positioned(
              right: -2,
              top: -2,
              child: LibraryPinnedIndicator(
                isPinned: work.isPinned,
                path: work.uniqueKey,
              ),
            ),
          ],
        ),
      );
    }

    final actions = LibraryLikeCardActions(
      compact: displayMode == WorkLibraryDisplayMode.grid,
      addLabel: labels?.add ?? i18n.tr('add'),
      playLabel: labels?.play ?? i18n.tr('play'),
      onAdd: isSelectionMode || isOffline
          ? null
          : () => unawaited(
              addRemoteBatchWorksToPlaylist(
                context: context,
                ref: ref,
                works: [work],
                exitSelectionMode: () {},
              ),
            ),
      onPlay: isSelectionMode || isOffline
          ? null
          : () => unawaited(_playRemoteWork(context, ref, work)),
    );

    final metadataContent = LibraryLikeMetadataWorkCardContent(
      title: displayTitle,
      metadata: LibraryLikeInfoMetadata(
        voiceActors: work.voiceActors,
        circleName: work.circleName,
        workCode: work.rjCode,
        tags: work.tags,
        releaseDate: work.releaseDateMs == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(work.releaseDateMs!),
        rating: work.rating,
        userRating: work.userRating,
        hasReviewNote: work.hasReviewNote,
      ),
      voiceActorLabel: labels?.voiceActors ?? i18n.tr('card_info_voice_actors'),
      circleLabel: labels?.circles ?? i18n.tr('library_category_circles'),
      tagsLabel: labels?.tags ?? i18n.tr('library_category_tags'),
      releaseDateLabel:
          labels?.releaseDate ?? i18n.tr('card_info_release_date'),
      ratingLabel: labels?.rating ?? i18n.tr('card_info_rating'),
      userRatingLabel: labels?.userRating ?? i18n.tr('work_user_rating'),
      reviewNoteLabel: labels?.reviewNote ?? i18n.tr('work_review_note'),
      elementBuilder: isOffline ? null : ElementActionMenu.workCard,
      displayMode: displayMode,
      gridContentWidth: gridContentWidth,
      coverBuilder: buildCover,
      trailingActions: actions,
    );

    final tileContent = Material(
      type: MaterialType.transparency,
      child: AppEntryInkWell(
        customBorder: LibraryLikeCardMetrics.cardShapeOf(context),
        excludeMarkedRegions: true,
        lightweight: true,
        canRequestFocus:
            !isOffline &&
            (isSelectionMode || platform == TargetPlatform.windows),
        onLongPress: isOffline ? null : onLongPress,
        onTap: isOffline
            ? null
            : (isSelectionMode
                  ? onToggleSelect
                  : () =>
                        unawaited(openRemoteLibraryWorkDetail(context, work))),
        child: Padding(
          padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
          child: metadataContent,
        ),
      ),
    );
    final tile = isOffline
        ? Opacity(opacity: 0.45, child: tileContent)
        : tileContent;

    final card = SwipeRevealCard(
      key: ValueKey('remote_work_${work.uniqueKey}'),
      buildMenu: () =>
          remoteItemActions(context, ref, [work], select: onLongPress),
      shape: LibraryLikeCardMetrics.cardShapeOf(context),
      swipeEnabled: false,
      enabled: !isSelectionMode && !isOffline,
      closedColor: cs.surface,
      actionLabel: labels?.remove ?? i18n.tr('remove'),
      removeTooltip: labels?.removeAudioFolder ?? i18n.tr('remove_audio_folder'),
      onRemove: () => stageRemoteWorkRemoval(context, ref, work),
      child: tile,
    );

    return UndoableRemovalTransition(hidden: isHidden, child: card);
  }
}

class _RemoteSourceEditDialog extends ConsumerStatefulWidget {
  const _RemoteSourceEditDialog({this.existing, required this.discoverLan});

  final RemoteMediaSource? existing;
  final Future<List<LanDiscoveredServer>> Function() discoverLan;

  @override
  ConsumerState<_RemoteSourceEditDialog> createState() =>
      _RemoteSourceEditDialogState();
}

class _RemoteSourceEditDialogState
    extends ConsumerState<_RemoteSourceEditDialog> {
  late RemoteMediaSourceType _type;
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _usernameController;
  late final TextEditingController _extraRootsController;
  final TextEditingController _secretController = TextEditingController();

  bool _allowInsecureTls = false;
  bool _discovering = false;
  bool _hasDiscoveredOnce = false;
  bool _testing = false;
  bool _saving = false;
  bool _obscureSecret = true;
  String? _inlineError;
  List<LanDiscoveredServer> _discovered = const <LanDiscoveredServer>[];

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _type = existing?.type ?? RemoteMediaSourceType.windowsLan;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _urlController = TextEditingController(text: existing?.baseUrl ?? '');
    _usernameController = TextEditingController(text: existing?.username ?? '');
    _extraRootsController = TextEditingController(
      text: (existing?.extraRootPaths ?? const <String>[]).join('\n'),
    );
    _allowInsecureTls = existing?.allowInsecureTls ?? false;
    if (existing == null && _type == RemoteMediaSourceType.windowsLan) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_discoverLan());
      });
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _usernameController.dispose();
    _extraRootsController.dispose();
    _secretController.dispose();
    super.dispose();
  }

  List<String> _parsedExtraRootPaths() => _extraRootsController.text
      .split(RegExp(r'[\r\n]+'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);

  Future<void> _pastePairingLink() async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final parsed = LanPairing.parsePairingUri(data?.text ?? '');
    if (parsed == null) {
      showAppSnackBar(
        context,
        i18n.tr('lan_pairing_link_invalid'),
        tone: AppFeedbackTone.warning,
      );
      return;
    }
    setState(() {
      _inlineError = null;
      _urlController.text = parsed.baseUrl;
      if (parsed.name != null && _nameController.text.trim().isEmpty) {
        _nameController.text = parsed.name!;
      }
      if (parsed.accessCode != null) {
        _secretController.text = parsed.accessCode!;
      }
    });
    showAppSnackBar(
      context,
      i18n.tr('lan_pairing_link_applied'),
      tone: AppFeedbackTone.success,
    );
  }

  Future<void> _discoverLan() async {
    if (_discovering) return;
    setState(() => _discovering = true);
    try {
      final list = await ref
          .read(remoteLibraryControllerProvider)
          .discoverLanSources(discover: widget.discoverLan);
      if (mounted) {
        setState(() {
          _discovered = list;
          _hasDiscoveredOnce = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _discovering = false;
          _hasDiscoveredOnce = true;
        });
      }
    }
  }

  void _applyDiscovered(LanDiscoveredServer server) {
    setState(() {
      _inlineError = null;
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = server.name;
      }
      _urlController.text = server.baseUrl;
    });
  }

  Future<void> _submit({required bool test}) async {
    if (_testing || _saving) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final rawUrl = _urlController.text.trim();
    if (rawUrl.isEmpty) return;
    setState(() {
      _inlineError = null;
      _testing = test;
      _saving = !test;
    });
    try {
      final ctrl = ref.read(remoteLibraryControllerProvider);
      final id = widget.existing?.id;
      final username = _usernameController.text.trim();
      final secret = _secretController.text.isEmpty
          ? null
          : _secretController.text;
      if (!test) {
        final saved = await ctrl.addOrUpdateSource(
          id: id,
          type: _type,
          name: _nameController.text.trim(),
          baseUrl: rawUrl,
          username: username,
          secret: secret,
          allowInsecureTls: _type == RemoteMediaSourceType.webDav
              ? _allowInsecureTls
              : null,
          extraRootPaths: _type == RemoteMediaSourceType.webDav
              ? _parsedExtraRootPaths()
              : null,
        );
        if (mounted) {
          ctrl.selectSource(saved.id);
          AppMenuHandle.dismissOf(context);
        }
        return;
      }
      await ctrl.testConnection(
        type: _type,
        baseUrl: rawUrl,
        username: username,
        secret: secret,
        existingSourceId: id,
        allowInsecureTls: _type == RemoteMediaSourceType.webDav
            ? _allowInsecureTls
            : false,
      );
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr('remote_source_test_success'),
        tone: AppFeedbackTone.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      final messageKey = switch (error) {
        RemoteMediaSourceConflict.duplicate => 'remote_source_duplicate',
        RemoteMediaSourceConflict.localServer => 'remote_source_local_server',
        HttpException(:final message)
            when message.contains('remote_source_unauthorized') =>
          'remote_source_auth_failed',
        HttpException(:final message)
            when message.contains('lan_pair_failed') =>
          'lan_pair_failed',
        FormatException() || ArgumentError() => 'network_invalid_value',
        _ when test => 'remote_source_test_failed',
        _ => 'remote_source_save_failed',
      };
      final errorText = i18n.tr(messageKey);
      setState(() => _inlineError = errorText);
      showAppSnackBar(context, errorText, tone: AppFeedbackTone.destructive);
    } finally {
      if (mounted) setState(() => _testing = _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final isEditing = widget.existing != null;
    final tokens = AppDesignTokens.of(context);
    final cs = Theme.of(context).colorScheme;
    final isLan = _type == RemoteMediaSourceType.windowsLan;
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;
    final discoverAboveField = !isEditing &&
        isLan &&
        _discovered.isEmpty &&
        (_discovering || !_hasDiscoveredOnce);
    final busy = _saving || _testing;
    final canSubmit = !busy && _urlController.text.trim().isNotEmpty;

    return PopScope(
      canPop: !busy,
      child: AppDialog(
        title: i18n.tr(
          isEditing ? 'remote_source_edit_title' : 'remote_source_add_title',
        ),
        icon: Icons.lan_rounded,
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isEditing)
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: isAndroid ? 0 : AppSpacing.xs,
                children: [
                  ChoiceChip(
                    materialTapTargetSize:
                        AppControlMetrics.compactTapTargetSize(
                          Theme.of(context).platform,
                        ),
                    showCheckmark: false,
                    label: Text(i18n.tr('remote_source_type_lan')),
                    selected: isLan,
                    onSelected: busy
                        ? null
                        : (_) {
                            setState(() {
                              _inlineError = null;
                              _type = RemoteMediaSourceType.windowsLan;
                            });
                            if (_discovered.isEmpty) unawaited(_discoverLan());
                          },
                  ),
                  ChoiceChip(
                    materialTapTargetSize:
                        AppControlMetrics.compactTapTargetSize(
                          Theme.of(context).platform,
                        ),
                    showCheckmark: false,
                    label: const Text('WebDAV'),
                    selected: _type == RemoteMediaSourceType.webDav,
                    onSelected: busy
                        ? null
                        : (_) => setState(() {
                            _inlineError = null;
                            _type = RemoteMediaSourceType.webDav;
                          }),
                  ),
                ],
              ),
            if (isLan)
              Padding(
                padding: EdgeInsets.only(
                  top: isAndroid && !isEditing ? 0 : AppSpacing.xs,
                ),
                child: Text(
                  i18n.tr('lan_pair_hint'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (!isEditing && isLan) ...[
              if (!isAndroid) const SizedBox(height: AppSpacing.xs),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: AppSpacing.xs,
                  children: [
                    TextButton.icon(
                      style: appCompactTextButtonStyle(
                        platform: Theme.of(context).platform,
                      ),
                      iconAlignment: _discovering
                          ? IconAlignment.end
                          : IconAlignment.start,
                      onPressed: _discovering || busy ? null : _discoverLan,
                      icon: _discovering
                          ? const SizedBox.square(
                              dimension: AppControlMetrics.chipIconSize,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(
                              Icons.radar_rounded,
                              size: AppControlMetrics.buttonIconSize,
                            ),
                      label: Text(i18n.tr('remote_source_discover')),
                    ),
                    AppLabelledButton(
                      TextButton.icon,
                      style: appCompactTextButtonStyle(
                        platform: Theme.of(context).platform,
                      ),
                      onPressed: busy ? null : _pastePairingLink,
                      icon: const Icon(
                        Icons.link_rounded,
                        size: AppControlMetrics.buttonIconSize,
                      ),
                      label: Text(i18n.tr('lan_paste_pairing_link')),
                    ),
                  ],
                ),
              ),
              if (_discovered.isNotEmpty)
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: isAndroid ? 0 : AppSpacing.xs,
                  children: [
                    for (final server in _discovered)
                      appNoPointerInkTheme(
                        context: context,
                        androidPressHighlight: true,
                        child: ActionChip(
                          materialTapTargetSize:
                              AppControlMetrics.compactTapTargetSize(
                                Theme.of(context).platform,
                              ),
                          avatar: Icon(
                            Icons.desktop_windows_rounded,
                            size: AppControlMetrics.chipIconSize,
                            color: tokens.success,
                          ),
                          label: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                server.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (server.host != server.name)
                                Text(
                                  server.host,
                                  style: Theme.of(context).textTheme.labelSmall,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                          tooltip: '${server.name} (${server.baseUrl})',
                          onPressed: busy
                              ? null
                              : () => _applyDiscovered(server),
                        ),
                      ),
                  ],
                )
              else if (!_discovering && _hasDiscoveredOnce)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    i18n.tr('remote_lan_no_devices'),
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
            ],
            if (!isEditing || isLan)
              SizedBox(
                height:
                    isAndroid &&
                        ((!isEditing && !isLan) ||
                            (!isEditing && isLan && _discovered.isNotEmpty))
                    ? AppSpacing.xxs
                    : (isAndroid && discoverAboveField ? AppSpacing.xs : 12),
              ),
            TextField(
              enabled: !busy,
              contextMenuBuilder: buildAppEditableTextMenu,
              controller: _nameController,
              onChanged: (_) {
                if (_inlineError != null) setState(() => _inlineError = null);
              },
              decoration: InputDecoration(
                labelText: i18n.tr('remote_source_name'),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              enabled: !busy,
              contextMenuBuilder: buildAppEditableTextMenu,
              controller: _urlController,
              onChanged: (_) => setState(() => _inlineError = null),
              autocorrect: false,
              decoration: InputDecoration(
                labelText: i18n.tr(
                  isLan
                      ? 'remote_source_lan_address'
                      : 'remote_source_webdav_url',
                ),
                hintText: isLan
                    ? 'http://192.168.1.10:42871'
                    : 'http://192.168.1.20:5244/dav/Audio',
              ),
            ),
            if (_type == RemoteMediaSourceType.webDav) ...[
              const SizedBox(height: 12),
              TextField(
                enabled: !busy,
                contextMenuBuilder: buildAppEditableTextMenu,
                controller: _usernameController,
                onChanged: (_) {
                  if (_inlineError != null) setState(() => _inlineError = null);
                },
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: i18n.tr('network_proxy_username'),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              enabled: !busy,
              contextMenuBuilder: buildAppEditableTextMenu,
              controller: _secretController,
              onChanged: (_) {
                if (_inlineError != null) setState(() => _inlineError = null);
              },
              obscureText: _obscureSecret,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: i18n.tr(
                  isLan
                      ? 'remote_source_access_code'
                      : 'network_proxy_password',
                ),
                hintText: widget.existing?.secretConfigured == true
                    ? i18n.tr('network_password_keep')
                    : null,
                suffixIcon: IconButton(
                  style: appCompactIconButtonStyle(
                    size: AppControlMetrics.compactIconButtonSize,
                    platform: Theme.of(context).platform,
                  ),
                  tooltip: i18n.tr(
                    _obscureSecret ? 'show_password' : 'hide_password',
                  ),
                  icon: Icon(
                    _obscureSecret
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                  ),
                  onPressed: busy
                      ? null
                      : () => setState(() => _obscureSecret = !_obscureSecret),
                ),
              ),
            ),
            if (_type == RemoteMediaSourceType.webDav) ...[
              const SizedBox(height: 12),
              TextField(
                enabled: !busy,
                contextMenuBuilder: buildAppEditableTextMenu,
                controller: _extraRootsController,
                minLines: 1,
                maxLines: 3,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: i18n.tr('webdav_extra_roots_label'),
                  hintText: i18n.tr('webdav_extra_roots_hint'),
                ),
              ),
              const SizedBox(height: AppSpacing.tight),
              SwitchListTile(
                contentPadding: AppControlMetrics.modalTilePadding,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCard,
                  ),
                ),
                value: _allowInsecureTls,
                onChanged: busy
                    ? null
                    : (value) => setState(() => _allowInsecureTls = value),
                title: Text(
                  i18n.tr('webdav_trust_self_signed'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
            if (_inlineError != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.micro),
                    child: Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: cs.error,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.tight),
                  Expanded(
                    child: Text(
                      _inlineError!,
                      key: const ValueKey<String>('remote_source_inline_error'),
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: cs.error),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
        actions: AppDialogActions(
          leading: AppConnectionTestButton(
            tooltip: i18n.tr('network_test'),
            onPressed: canSubmit ? () => _submit(test: true) : null,
            isTesting: _testing,
          ),
          children: [
            AppSecondaryButton(
              onPressed: busy ? null : () => Navigator.of(context).pop(),
              label: i18n.tr('cancel'),
            ),
            AppPrimaryButton(
              isLoading: _saving,
              onPressed: canSubmit ? () => _submit(test: false) : null,
              label: i18n.tr('confirm'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ManageRemoteSourcesDialog extends ConsumerWidget {
  const _ManageRemoteSourcesDialog({required this.feedbackContext});

  final BuildContext feedbackContext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final controller = ref.watch(remoteLibraryControllerProvider);
    final sources = controller.sources;
    final cs = Theme.of(context).colorScheme;

    return AppDialog(
      title: i18n.tr('remote_source_manage'),
      icon: Icons.lan_rounded,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: sources.isEmpty
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lan_rounded, color: cs.onSurfaceVariant, size: 36),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    i18n.tr('remote_sources_none_configured'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              )
            : appNoPointerInkTheme(
                context: context,
                child: ListView.separated(
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  itemCount: sources.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final source = sources[index];

                    void editSource() {
                      unawaited(
                        showAddOrEditRemoteSourceDialog(
                          context,
                          existing: source,
                        ),
                      );
                    }

                    return ListTile(
                      contentPadding: AppControlMetrics.modalTilePadding,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          AppDesignTokens.of(context).radiusCard,
                        ),
                      ),
                      onTap: editSource,
                      leading: Icon(
                        source.isLan
                            ? Icons.desktop_windows_rounded
                            : Icons.cloud_rounded,
                        color: cs.primary,
                      ),
                      title: Text(source.name),
                      subtitle: Text(
                        ref
                                .read(remoteLibraryControllerProvider)
                                .isPaired(source)
                            ? "${i18n.tr('lan_paired')} · ${source.baseUrl}"
                            : source.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            style: appCompactIconButtonStyle(),
                            tooltip: i18n.tr('edit'),
                            icon: const Icon(Icons.edit_rounded),
                            onPressed: editSource,
                          ),
                          IconButton(
                            style: appCompactIconButtonStyle(
                              foregroundColor: cs.error,
                            ),
                            tooltip: i18n.tr('remove'),
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => showUndoableRemovalFeedback(
                              feedbackContext.mounted
                                  ? feedbackContext
                                  : context,
                              overlay: Overlay.of(context, rootOverlay: true),
                              service: ref.read(undoableRemovalServiceProvider),
                              action: UndoableRemovalAction(
                                key: UndoableRemovalKey(
                                  'remote_source',
                                  source.id,
                                ),
                                prepare: () =>
                                    controller.stageSourceRemoval(source.id),
                                commit: () =>
                                    controller.removeSource(source.id),
                                undo: () =>
                                    controller.cancelSourceRemoval(source.id),
                              ),
                              message: i18n.tr('removed_prefix', {
                                'name': source.name,
                              }),
                              batchMessage: (count) => i18n.tr(
                                'items_removed_count',
                                {'count': count},
                              ),
                              undoLabel: i18n.tr('undo'),
                              failureMessage: i18n.tr('removal_failed'),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ).withWindowsSmoothScroll(),
              ),
      ),
      actions: AppDialogActions(
        children: [
          AppSecondaryButton(
            onPressed: () => Navigator.of(context).pop(),
            label: i18n.tr('close'),
          ),
          AppPrimaryButton(
            onPressed: () => showAddOrEditRemoteSourceDialog(context),
            label: i18n.tr('add'),
          ),
        ],
      ),
    );
  }
}

class RemoteWorkCardCover extends ConsumerStatefulWidget {
  const RemoteWorkCardCover({
    super.key,
    required this.url,
    required this.cacheWidth,
    this.fallbackIconSize,
    this.fallbackPrimaryColor,
    this.devicePixelRatio,
  });

  final String url;
  final int? cacheWidth;
  final double? fallbackIconSize;
  final Color? fallbackPrimaryColor;
  final double? devicePixelRatio;

  @override
  ConsumerState<RemoteWorkCardCover> createState() =>
      _RemoteWorkCardCoverState();
}

class _RemoteWorkCardCoverState extends ConsumerState<RemoteWorkCardCover> {
  Object? _observedCache;
  String? _observedUrl;
  ValueListenable<int>? _scopeListenable;
  Object? _requestKey;
  Future<String?>? _future;

  ValueListenable<int> _listenableFor(
    Object cache,
    ValueListenable<int> Function(String scope) scopeNotifier,
    String url,
  ) {
    if (!identical(_observedCache, cache) ||
        _observedUrl != url ||
        _scopeListenable == null) {
      _observedCache = cache;
      _observedUrl = url;
      _scopeListenable = scopeNotifier(url);
    }
    return _scopeListenable!;
  }

  @override
  Widget build(BuildContext context) {
    final libraryFacade = ref.watch(libraryFacadeProvider);
    final cache = libraryFacade.coverArtworkCacheService;
    final coverUi = ref.watch(libraryCoverUiControllerProvider);
    return ValueListenableBuilder<int>(
      valueListenable: _listenableFor(cache, cache.scopeNotifier, widget.url),
      builder: (context, revisionToken, _) {
        final coverRevision = cache.revisionForScope(widget.url);
        final resolvedPath = libraryFacade.resolvedCoverPathForRemoteCover(
          widget.url,
        );
        final requestKey = (
          ObjectKey(cache),
          widget.url,
          resolvedPath,
          coverRevision,
          revisionToken,
        );
        if (_requestKey != requestKey) {
          _requestKey = requestKey;
          _future = resolvedPath != null
              ? SynchronousFuture<String?>(resolvedPath)
              : coverUi.deferredRemoteCover(widget.url, context: context);
        }
        return AsyncRemoteCoverImage(
          key: ValueKey((ObjectKey(cache), widget.url, coverRevision)),
          url: widget.url,
          initialPath: resolvedPath,
          future: _future!,
          retryFutureBuilder: () =>
              coverUi.deferredRemoteCover(widget.url, context: context),
          onImageError: cache.reportArtworkReadFailure,
          fallbackBuilder: (_) => CoverFallbackArtwork(
            iconSize: widget.fallbackIconSize,
            primaryColor: widget.fallbackPrimaryColor,
            devicePixelRatio: widget.devicePixelRatio,
          ),
          cacheWidth: widget.cacheWidth,
          useDefaultCacheWidth: false,
          deferLoadDuringInteraction: true,
          browseThumbnail: true,
          fit: BoxFit.cover,
        );
      },
    );
  }
}
