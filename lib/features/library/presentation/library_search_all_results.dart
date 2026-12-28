import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/screen_view_models.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/search_query_utils.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_search_page.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/scroll_to_top_list.dart';
import '../../../core/widgets/sliver_masonry_grid.dart';
import '../../../core/widgets/search_highlight.dart';
import '../application/library_facade.dart';
import '../domain/audio_library_category.dart';
import '../domain/library_node.dart';
import 'library_card_artwork.dart'
    show LibraryCardRenderScope, PreparedLibraryCardScope;
import 'library_providers.dart';
import 'library_tab_empty_scan.dart';
import 'library_tab_tree_widgets.dart';
import 'library_tab_ui_helpers.dart';

/// Owns the asynchronous tree result for a submitted library search.
class LibrarySearchAllResults extends ConsumerStatefulWidget {
  const LibrarySearchAllResults({
    super.key,
    required this.query,
    this.filters = emptySearchFilters,
    this.queryRevision = 0,
    required this.structureRevision,
    required this.detailRevision,
    this.subtitleRevision = 0,
    required this.scrollController,
    this.physics = const ClampingScrollPhysics(),
    required this.topPadding,
    required this.isSelectionMode,
    required this.selectedPaths,
    required this.onEnterSelectionMode,
    required this.onToggleSelection,
    required this.onTreeChanged,
    this.searchIndex,
    this.onClearFilters,
    this.onEditSearch,
  });

  final String query;
  final SearchFilters filters;
  // Resubmitting the same query also resets its previous error.
  final int queryRevision;
  final int structureRevision;
  final int detailRevision;
  final int subtitleRevision;
  final ScrollController scrollController;
  final ScrollPhysics physics;
  final double topPadding;
  final bool isSelectionMode;
  final Set<String> selectedPaths;
  final ValueChanged<LibraryNode> onEnterSelectionMode;
  final ValueChanged<LibraryNode> onToggleSelection;
  final ValueChanged<List<LibraryNode>> onTreeChanged;
  final LibrarySearchIndex? searchIndex;
  final VoidCallback? onClearFilters;
  final VoidCallback? onEditSearch;

  @override
  ConsumerState<LibrarySearchAllResults> createState() =>
      _LibrarySearchAllResultsState();
}

typedef _SearchKey = ({
  LibraryFacade facade,
  int structureRevision,
  int detailRevision,
  String query,
  SearchFilters filters,
  int subtitleRevision,
  int queryRevision,
  int preparedContentRevision,
});

class _LibrarySearchAllResultsState
    extends ConsumerState<LibrarySearchAllResults> {
  late final _searchCommitKey = 'library_search_page_${identityHashCode(this)}';

  LibraryFacade? _activeFacade;
  LibrarySearchIndex? _ownedSearchIndex;
  LibrarySearchIndex get _searchIndex =>
      widget.searchIndex ?? (_ownedSearchIndex ??= LibrarySearchIndex());
  FilteredLibraryTreeResult? _visibleSearchResult;
  _SearchKey? _visibleSearchKey;
  ({_SearchKey key, Object token})? _pendingSearch;
  _SearchKey? _visibleSearchErrorKey;

  int get _effectiveSubtitleRevision =>
      widget.filters.hasSubtitle == null ? 0 : widget.subtitleRevision;

  _SearchKey _searchKeyFor(LibraryFacade libraryFacade) => (
    facade: libraryFacade,
    structureRevision: widget.structureRevision,
    detailRevision: widget.detailRevision,
    query: widget.query,
    filters: widget.filters,
    subtitleRevision: _effectiveSubtitleRevision,
    queryRevision: widget.queryRevision,
    preparedContentRevision: libraryFacade.preparedWorkContentRevision,
  );
  LibraryRowOffsets _rowOffsets = LibraryRowOffsets();

  void _syncActiveFacade(LibraryFacade libraryFacade) {
    if (identical(_activeFacade, libraryFacade)) return;
    final previous = _activeFacade;
    _activeFacade = libraryFacade;
    if (previous == null) return;
    UiInteractionCoordinator.instance.cancelCommit(_searchCommitKey);
    _visibleSearchResult = null;
    _visibleSearchKey = null;
    _pendingSearch = null;
    _visibleSearchErrorKey = null;
    _folderExpansionOverrides.clear();
    _overrideVisibleRows = null;
    _rowOffsets = LibraryRowOffsets();
    _ownedSearchIndex?.dispose();
    _ownedSearchIndex = null;
  }
  int _layoutColumns = 1;
  final Map<String, bool> _folderExpansionOverrides = <String, bool>{};
  List<LibrarySearchRow>? _overrideVisibleRows;

  bool _isFolderExpanded(
    FilteredLibraryTreeResult result,
    FolderNode folder,
  ) =>
      _folderExpansionOverrides[folder.normalizedPath] ??
      result.expandedFolderPaths.contains(folder.normalizedPath);

  bool _hasAnyExpandedFolder(FilteredLibraryTreeResult result) {
    if (_folderExpansionOverrides.isEmpty) {
      return result.expandedFolderPaths.isNotEmpty;
    }
    for (final path in result.expandedFolderPaths) {
      if (_folderExpansionOverrides[path] ?? true) return true;
    }
    return _folderExpansionOverrides.values.any((expanded) => expanded);
  }

  List<LibrarySearchRow> _projectVisibleRows(
    FilteredLibraryTreeResult result,
  ) {
    if (_folderExpansionOverrides.isEmpty) return result.initialRows;
    if (_overrideVisibleRows case final cached?) return cached;
    final rows = <LibrarySearchRow>[];
    void visit(LibraryNode node, int depth) {
      rows.add((node: node, depth: depth));
      if (node is! FolderNode || !_isFolderExpanded(result, node)) return;
      for (final child in node.children) {
        visit(child, depth + 1);
      }
    }

    for (final node in result.tree) {
      visit(node, 0);
    }
    return _overrideVisibleRows = List<LibrarySearchRow>.unmodifiable(rows);
  }

  void _handleFolderExpansionChanged(FolderNode folder, bool expanded) {
    final result = _visibleSearchResult;
    if (result == null) return;
    final path = folder.normalizedPath;
    final defaultExpanded = result.expandedFolderPaths.contains(path);
    setState(() {
      if (expanded == defaultExpanded) {
        _folderExpansionOverrides.remove(path);
      } else {
        _folderExpansionOverrides[path] = expanded;
      }
      _overrideVisibleRows = null;
    });
  }

  @override
  void didUpdateWidget(covariant LibrarySearchAllResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.filters != widget.filters ||
        oldWidget.queryRevision != widget.queryRevision ||
        (widget.filters.hasSubtitle != null &&
            oldWidget.subtitleRevision != widget.subtitleRevision)) {
      _pendingSearch = null;
      _clearSearchError();
    }
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_searchCommitKey);
    _ownedSearchIndex?.dispose();
    super.dispose();
  }

  void _ensureFilteredSearchSnapshot({
    required LibraryFacade libraryFacade,
    required String query,
    required int structureRevision,
    required int detailRevision,
  }) {
    final resolvedCategorySnapshot = currentLibraryCategorySnapshot(
      snapshot: libraryFacade.categorySnapshot,
      detailRevision: detailRevision,
    );
    final categorySnapshot =
        resolvedCategorySnapshot?.structureRevision == structureRevision
        ? resolvedCategorySnapshot
        : null;
    final filters = widget.filters;
    final requestKey = _searchKeyFor(libraryFacade);
    final facadeId = identityHashCode(libraryFacade);
    final subtitleCacheRevision = Object.hash(facadeId, structureRevision);
    final searchRevision = libraryFacade.hasPreparedWorkIndex
        ? Object.hash(
            facadeId,
            structureRevision,
            requestKey.preparedContentRevision,
          )
        : subtitleCacheRevision;
    if (_visibleSearchKey == requestKey) return;
    if (_pendingSearch?.key == requestKey) return;
    if (_visibleSearchErrorKey == requestKey) return;

    final hasSubtitle = filters.hasSubtitle;
    final subtitles = hasSubtitle == null
        ? null
        : ref.read(playbackSubtitleServiceProvider);
    final availabilityRevision = subtitles?.availabilityRevision;
    final token = Object();
    _pendingSearch = (key: requestKey, token: token);
    bool isCurrentRequest() {
      if (!mounted || !identical(_activeFacade, libraryFacade)) return false;
      final currentFacade = ref.read(libraryFacadeProvider);
      if (!identical(currentFacade, libraryFacade)) return false;
      return _searchKeyFor(currentFacade) == requestKey &&
          subtitles?.availabilityRevision == availabilityRevision &&
          libraryFacade.structureRevision == structureRevision &&
          libraryFacade.detailCacheService.revision == detailRevision &&
          identical(_pendingSearch?.token, token);
    }
    final searchFuture = () async {
      final cached = _searchIndex.cachedResult(
        query: query,
        structureRevision: searchRevision,
        detailRevision: detailRevision,
        filters: filters,
      );
      if (cached != null) return cached;
      final indexed = libraryFacade.hasPreparedWorkIndex;
      final customTargets = indexed && subtitles != null
          ? (await subtitles.localTracksWithCustomSubtitles())
                .map(libraryFacade.audioDetailTargetForPath)
                .toSet()
          : const <AudioDetailTarget>{};
      if (!isCurrentRequest()) return null;
      late final AudioLibraryCategorySnapshot effectiveCategorySnapshot;
      if (categorySnapshot != null) {
        effectiveCategorySnapshot = categorySnapshot;
      }
      late final List<LibraryNode> tree;
      await Future.wait<void>([
        if (categorySnapshot == null)
          libraryFacade
              .audioLibraryCategorySnapshot(isActive: isCurrentRequest)
              .then((snapshot) {
                effectiveCategorySnapshot = snapshot;
              }),
        (indexed
                ? libraryFacade
                      .searchPreparedLibraryTree(query)
                      .then(
                        (narrowed) async =>
                            narrowed ?? await libraryFacade.loadLibraryTree(),
                      )
                : libraryFacade.loadLibraryTree())
            .then((nodes) {
              tree = nodes;
            }),
      ], eagerError: true);
      if (!isCurrentRequest()) return null;
      var yielded = false;
      final FilteredLibraryTreeResult result;
      if (useBackgroundLibrarySearch(tree)) {
        yielded = true;
        result = await _searchIndex.searchInBackground(
          customSubtitleTargets: customTargets,
          tree: tree,
          query: query,
          filters: filters,
          structureRevision: searchRevision,
          detailRevision: detailRevision,
          categorySnapshot: effectiveCategorySnapshot,
          isActive: isCurrentRequest,
        );
      } else {
        result = _searchIndex.resolve(
          customSubtitleTargets: customTargets,
          tree: tree,
          query: query,
          filters: filters,
          structureRevision: searchRevision,
          categorySnapshot: effectiveCategorySnapshot,
        );
      }
      if (!isCurrentRequest()) return null;
      var finalResult = result;
      if (!indexed && subtitles != null && hasSubtitle != null) {
        if (!yielded) {
          await Future<void>.delayed(Duration.zero);
          if (!isCurrentRequest()) return null;
        }
        final filtered = await result.filterSubtitles(
          snapshot: effectiveCategorySnapshot,
          hasSubtitle: hasSubtitle,
          isActive: isCurrentRequest,
          checkTracks: subtitles.localSubtitleAvailabilityProbe(),
          workSubtitleCache: _searchIndex.workSubtitleCacheForRevision(
            subtitleCacheRevision,
          ),
          trackSubtitleCache: _searchIndex.trackSubtitleCacheForRevision(
            subtitleCacheRevision,
          ),
        );
        if (filtered == null || !isCurrentRequest()) return null;
        finalResult = filtered;
      }
      _searchIndex.storeResult(
        query: query,
        structureRevision: searchRevision,
        detailRevision: detailRevision,
        filters: filters,
        result: finalResult,
      );
      return finalResult;
    }();
    unawaited(
      searchFuture.then<void>(
        (result) async {
          if (result == null || !isCurrentRequest()) {
            return;
          }
          final rows = result.initialRows;
          await _rowOffsets.prepare(
            rows: rows,
            length: rows.length,
            columns: _layoutColumns,
            itemExtent: (index) => libraryTileExtent(rows[index].node),
          );
          if (!isCurrentRequest()) return;
          UiInteractionCoordinator.instance.scheduleCommit(
            key: _searchCommitKey,
            structural: true,
            priority: 5,
            commit: () {
              if (!isCurrentRequest()) return;
              setState(() {
                _visibleSearchResult = result;
                _visibleSearchKey = requestKey;
                _pendingSearch = null;
                _folderExpansionOverrides.clear();
                _overrideVisibleRows = null;
                _clearSearchError();
              });
              widget.onTreeChanged(result.tree);
            },
          );
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!isCurrentRequest()) return;
          AppLogService.error(
            'library_search_snapshot_failed',
            error: error,
            stackTrace: stackTrace,
          );
          setState(() {
            _pendingSearch = null;
            _visibleSearchErrorKey = requestKey;
          });
        },
      ),
    );
  }

  void _clearSearchError() {
    _visibleSearchErrorKey = null;
  }

  void _retrySearch() {
    setState(() {
      _pendingSearch = null;
      _clearSearchError();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.query.trim().isEmpty && widget.filters == emptySearchFilters) {
      return const SizedBox.shrink();
    }
    ref.watch(appLanguageStateProvider);
    ref.watch(preparedLibraryContentRevisionProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final libraryFacade = ref.watch(libraryFacadeProvider);
    _syncActiveFacade(libraryFacade);
    final structureRevision = widget.structureRevision;
    final detailRevision = widget.detailRevision;
    final topPadding = widget.topPadding;
    _ensureFilteredSearchSnapshot(
      libraryFacade: libraryFacade,
      query: widget.query,
      structureRevision: structureRevision,
      detailRevision: detailRevision,
    );
    final currentSearchKey = _searchKeyFor(libraryFacade);
    final hasCurrentResult = _visibleSearchKey == currentSearchKey;
    final hasCurrentError = _visibleSearchErrorKey == currentSearchKey;
    // Keep mounted rows while the next query is filtered; the first load still
    // uses a skeleton, and a failed new query keeps the existing error behavior.
    final result =
        hasCurrentError &&
            (_visibleSearchKey?.query != widget.query ||
                _visibleSearchKey?.filters != widget.filters)
        ? null
        : _visibleSearchResult;
    final hasActiveFilters = widget.filters != emptySearchFilters;
    final Widget content;
    if (result == null) {
      content = const SizedBox.expand();
    } else if (result.tree.isEmpty) {
      content = AppSearchEmptyResults(
        keyPrefix: 'library_search',
        topInset: topPadding,
        bottomInset: AppSearchPageScaffold.resultsBottomInset(context),
        title: i18n.tr('no_search_results'),
        message: i18n.tr('search_try_another_term'),
        hasActiveFilters: hasActiveFilters,
        clearFiltersLabel: i18n.tr('clear_filters'),
        onClearFilters: widget.onClearFilters,
        editSearchLabel: i18n.tr('edit_search'),
        onEditSearch: widget.onEditSearch,
      );
    } else {
      final visibleItems = _projectVisibleRows(result);
      final displayMode = ref.watch(workLibraryDisplayModeProvider);
      final language =
          ref.watch(appLanguageStateProvider).value?.language ?? i18n.language;
      final workNameDisplay = ref.watch(workNameDisplayProvider);
      final coverResolution = ref.watch(coverImageResolutionProvider);
      final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
      final pinnedPaths = ref.watch(
        settingsStateProvider.select(
          (state) => state.value?.pinnedLibraryPaths ?? const <String>[],
        ),
      );
      final pinnedSet = pinnedPaths.isEmpty
          ? const <String>{}
          : <String>{
              for (final path in pinnedPaths) PathMatcher.normalize(path),
            };
      final hasAnyExpanded = _hasAnyExpandedFolder(result);
      final canUseGrid = result.expandedFolderPaths.isEmpty && !hasAnyExpanded;
      final useMasonryGrid =
          canUseGrid && displayMode == WorkLibraryDisplayMode.grid;
      final fixedExtents =
          !useMasonryGrid && libraryTileExtentsAreFixed(context);
      final highlightQuery = searchElementHighlight(
        _visibleSearchKey?.query ?? '',
      );
      Widget buildSearchItem(int itemIndex, {double? gridContentWidth}) {
        final item = visibleItems[itemIndex];
        final node = item.node;
        final isRoot = item.depth == 0;
        final canInteract =
            hasCurrentResult && (isRoot || !widget.isSelectionMode);
        Widget treeItem = LibraryTreeItem(
          node: node,
          isPinned:
              isRoot &&
              pinnedSet.isNotEmpty &&
              pinnedSet.contains(
                node is FolderNode
                    ? node.normalizedPath
                    : PathMatcher.normalize(node.path),
              ),
          displayMode: useMasonryGrid
              ? WorkLibraryDisplayMode.grid
              : WorkLibraryDisplayMode.list,
          gridContentWidth: gridContentWidth,
          initiallyExpanded:
              node is FolderNode && _isFolderExpanded(result, node),
          onFolderExpansionChanged:
              node is FolderNode &&
                  result.expandedFolderPaths.contains(node.normalizedPath)
              ? _handleFolderExpansionChanged
              : null,
          renderChildrenInline: false,
          searchQuery: highlightQuery,
          isSelectionMode: isRoot && widget.isSelectionMode,
          isSelected:
              widget.selectedPaths.isNotEmpty &&
              widget.selectedPaths.contains(selectionKeyForLibraryNode(node)),
          onLongPress: isRoot ? () => widget.onEnterSelectionMode(node) : null,
          onToggleSelect: isRoot ? () => widget.onToggleSelection(node) : null,
        );
        if (isRoot && libraryFacade.supportsPreparedWorkIndex) {
          final target = node is FolderNode
              ? AudioDetailTarget.libraryRootFolder(node.path)
              : AudioDetailTarget.singleAudioFile(node.path);
          treeItem = PreparedLibraryCardScope.forTarget(
            target: target,
            facade: libraryFacade,
            child: treeItem,
          );
        }
        return Padding(
          key: ValueKey<String>('search_${node.path}'),
          padding: EdgeInsets.only(left: math.min(item.depth * 8.0, 64.0)),
          child: ExcludeFocus(
            excluding: !canInteract,
            child: ExcludeSemantics(
              excluding: !hasCurrentResult,
              child: IgnorePointer(ignoring: !canInteract, child: treeItem),
            ),
          ),
        );
      }

      content = SearchHighlightScope(
        query: highlightQuery,
        child: LibraryCardRenderScope(
          i18n: i18n,
          language: language,
          workNameDisplay: workNameDisplay,
          coverResolution: coverResolution,
          devicePixelRatio: devicePixelRatio,
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (useMasonryGrid) {
                final columnCount = responsiveLibraryGridColumnCount(
                  math.max(
                    0.0,
                    constraints.maxWidth -
                        LibraryLikeCardMetrics.listHorizontalPadding * 2,
                  ),
                );
                final gridCardWidth = responsiveLibraryGridCardWidth(
                  constraints.maxWidth,
                  columnCount: columnCount,
                );
                final gridContentWidth = math.max(
                  1.0,
                  gridCardWidth - LibraryLikeCardMetrics.coverDistance * 2,
                );
                _layoutColumns = columnCount;
                return WorkCardThemeScope.provide(
                  context,
                  child: CustomScrollView(
                    key: const ValueKey<String>('library_search_results_all'),
                    controller: widget.scrollController,
                    cacheExtent: 480,
                    physics: widget.physics,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          LibraryLikeCardMetrics.listHorizontalPadding,
                          topPadding,
                          LibraryLikeCardMetrics.listHorizontalPadding,
                          AppSearchPageScaffold.resultsBottomInset(context),
                        ),
                        sliver: SliverMasonryGrid.builder(
                          crossAxisCount: columnCount,
                          layoutKey: visibleItems,
                          estimatedItemExtent:
                              LibraryLikeCardMetrics.estimatedGridTileExtent(
                                gridContentWidth,
                              ),
                          addAutomaticKeepAlives: false,
                          itemCount: visibleItems.length,
                          itemBuilder: (context, index) => buildSearchItem(
                            index,
                            gridContentWidth: gridContentWidth,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }
              final innerListWidth = math.max(
                0.0,
                constraints.maxWidth -
                    LibraryLikeCardMetrics.listHorizontalPadding * 2,
              );
              final columnCount = canUseGrid
                  ? responsiveLibraryCardColumnCount(innerListWidth)
                  : 1;
              _layoutColumns = columnCount;
              final offsets = fixedExtents
                  ? _rowOffsets.read(visibleItems, columnCount)
                  : null;
              if (fixedExtents && offsets == null) {
                unawaited(
                  _rowOffsets.prepare(
                    rows: visibleItems,
                    length: visibleItems.length,
                    columns: columnCount,
                    itemExtent: (index) =>
                        libraryTileExtent(visibleItems[index].node),
                    onReady: () {
                      if (mounted &&
                          _visibleSearchResult != null &&
                          identical(
                            _projectVisibleRows(_visibleSearchResult!),
                            visibleItems,
                          ) &&
                          _layoutColumns == columnCount) {
                        setState(() {});
                      }
                    },
                  ),
                );
              }
              final itemCount = columnCount == 1
                  ? visibleItems.length
                  : (visibleItems.length / columnCount).ceil();
              return WorkCardThemeScope.provide(
                context,
                listTagLineMaxWidth: LibraryLikeCardMetrics.listTagLineMaxWidth(
                  constraints.maxWidth,
                  columnCount: columnCount,
                ),
                child: ScrollToTopListView.builder(
                  key: const ValueKey<String>('library_search_results_all'),
                  controller: widget.scrollController,
                  padding: EdgeInsets.fromLTRB(
                    LibraryLikeCardMetrics.listHorizontalPadding,
                    topPadding,
                    LibraryLikeCardMetrics.listHorizontalPadding,
                    AppSearchPageScaffold.resultsBottomInset(context),
                  ),
                  cacheExtent: 480,
                  physics: widget.physics,
                  addAutomaticKeepAlives: false,
                  addRepaintBoundaries: columnCount == 1,
                  itemCount: itemCount,
                  rowOffsets: offsets,
                  itemExtentBuilder: offsets == null
                      ? null
                      : (index, _) => offsets[index + 1] - offsets[index],
                  itemBuilder: (context, index) {
                    if (columnCount == 1) {
                      return buildSearchItem(index);
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (
                          var column = 0;
                          column < columnCount;
                          column++
                        ) ...[
                          if (column > 0)
                            const SizedBox(
                              width: kResponsiveLibraryCardSpacing,
                            ),
                          Expanded(
                            child:
                                index * columnCount + column <
                                    visibleItems.length
                                ? RepaintBoundary(
                                    child: buildSearchItem(
                                      index * columnCount + column,
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              );
            },
          ),
        ),
      );
    }
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        ref.read(libraryCoverUiControllerProvider).viewportChanged();
        return false;
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlaceholderContentTransition(
            showPlaceholder: result == null && !hasCurrentError,
            placeholder: LibraryLoadingSkeleton(
              bottomInset: 16,
              topInset: topPadding,
            ),
            content: content,
          ),
          if (hasCurrentError)
            AppOperationFeedback(
              key: ValueKey<String>(
                result == null
                    ? 'library_search_error'
                    : 'library_search_stale_error',
              ),
              message: i18n.tr('operation_failed_retry'),
              onAction: _retrySearch,
              actionLabel: i18n.tr('retry'),
            ),
        ],
      ),
    );
  }
}
