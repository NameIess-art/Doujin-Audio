part of 'collection_page.dart';

class CollectionSearchPage extends ConsumerStatefulWidget {
  const CollectionSearchPage({
    super.key,
    required this.groupId,
    this.initialQuery = '',
  });

  final String groupId;
  final String initialQuery;

  @override
  ConsumerState<CollectionSearchPage> createState() =>
      _CollectionSearchPageState();
}

class _CollectionSearchPageState extends ConsumerState<CollectionSearchPage> {
  final _draft = AppSearchDraftController();
  final _resultsScrollController = WindowsSmoothScrollController(
    keepScrollOffset: false,
  );
  late final _resultsScrollPhysics = _CollectionSearchResultsPhysics(() {
    final shift = _pendingHeaderShift;
    _pendingHeaderShift = 0;
    return shift;
  });
  final _suggestionsScrollController = WindowsSmoothScrollController(
    keepScrollOffset: false,
  );

  int _queryRevision = 0;
  bool _isSelectionMode = false;
  ({int queryRevision, bool selecting})? _resultsHeader;
  double _pendingHeaderShift = 0;
  final _selectedWorkIds = <String>{};

  PlaybackSubtitleService? _observedSubtitleService;
  int? _observedAvailabilityRevision;
  Object? _scope;
  CollectionSearchIndex? _index;
  Object? _request;
  Object? _activeToken;
  CollectionSuggestions? _suggestions;
  bool _suggestionsReady = false;
  String? _visibleQuery;
  SearchFilters? _visibleFilters;
  List<CollectionWork>? _filtered;
  bool _failed = false;
  int _filteredRevision = 0;

  AppLanguageProvider get _i18n =>
      ref.read(appLanguageProviderInstanceProvider);
  CollectionController? get _collectionController =>
      ref.read(collectionControllerProvider);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    if (widget.initialQuery.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onSubmitted(legacySearchElements(widget.initialQuery));
      });
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _draft.dispose();
    _resultsScrollController.dispose();
    _suggestionsScrollController.dispose();
    _observedSubtitleService?.removeListener(_handleSubtitlesChanged);
    _observedSubtitleService = null;
    super.dispose();
  }

  void _handleSubtitlesChanged() {
    final availabilityRevision = _observedSubtitleService?.availabilityRevision;
    if (availabilityRevision == _observedAvailabilityRevision) return;
    _observedAvailabilityRevision = availabilityRevision;
    if (mounted &&
        _draft.submittedQuery != null &&
        _draft.filters.hasSubtitle != null) {
      setState(() => _request = null);
    }
  }

  void _observeSubtitleService(PlaybackSubtitleService subtitles) {
    if (identical(_observedSubtitleService, subtitles)) return;
    _observedSubtitleService?.removeListener(_handleSubtitlesChanged);
    _observedSubtitleService = subtitles;
    _observedAvailabilityRevision = subtitles.availabilityRevision;
    subtitles.addListener(_handleSubtitlesChanged);
  }

  bool _handleHardwareKey(KeyEvent event) => handleSelectionEscapeKey(
    event,
    mounted: mounted,
    isSelectionMode: _isSelectionMode,
    context: context,
    onExit: _exitSelectionMode,
  );

  void _onChanged(String value) {
    final needsRebuild = _draft.updateDraft(value);
    if (!needsRebuild && !_isSelectionMode) return;
    setState(_clearSelection);
  }

  void _setDraft(String text) {
    _draft.setTextValue(text);
    _onChanged(text);
  }

  void _toggleTerm(String element) {
    final next = _draft.toggleElementText(element);
    if (next != null) _setDraft(next);
  }

  void _removeElement(String query) {
    if (query.isEmpty && !_draft.hasActiveFilters) {
      _setDraft('');
    } else {
      _onSubmitted(query, recordHistory: false);
    }
  }

  void _onSubmitted(String value, {bool recordHistory = true}) {
    final query = _draft.commitSubmit(value);
    if (query == null) return;
    setState(() {
      _queryRevision++;
      _clearSelection();
    });
    if (_resultsScrollController.hasClients) {
      _resultsScrollController.jumpTo(0);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (!recordHistory || query.isEmpty) return;
    unawaited(
      saveSettingsWithFeedback(
        context,
        () => ref
            .read(settingsRepositoryProvider)
            .recordSearchQuery(query, online: false),
      ),
    );
  }

  void _closeOrClear() => _draft.closeOrClear(context, () => _onChanged(''));

  void _clearSelection() {
    _isSelectionMode = false;
    _selectedWorkIds.clear();
  }

  void _exitSelectionMode() => setState(_clearSelection);

  void _toggleSelection(CollectionWork work) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      if (!_selectedWorkIds.add(work.id)) {
        _selectedWorkIds.remove(work.id);
      }
      _isSelectionMode = _selectedWorkIds.isNotEmpty;
    });
  }

  void _clearFilters() {
    setState(() {
      _draft.clearFilters();
      _clearSelection();
    });
  }

  void _editSearch() {
    setState(() {
      _draft.clearSubmitted();
      _clearSelection();
    });
    _draft.requestFocusPostFrame(() => mounted);
  }

  Future<void> _bind(CollectionWork work) async {
    final controller = _collectionController;
    if (controller == null) return;
    final picked = await pickCollectionWorks(
      context,
      ref,
      local: true,
      single: true,
    );
    if (!mounted || picked.isEmpty) return;
    if (controller.contains(picked.first)) {
      showAppSnackBar(
        context,
        _i18n.tr('collection_duplicate'),
        tone: AppFeedbackTone.warning,
      );
      return;
    }
    await runCollectionEdit(
      context,
      ref,
      () => controller.bind(work, picked.first),
    );
  }

  Future<void> _lookup(CollectionWork work) async {
    final found = await lookupCollectionWork(context, ref, work.code);
    if (mounted && found != null) await openCollectionWork(context, ref, found);
  }

  void _remove(WorkGroup group, List<CollectionWork> works) {
    final staged = _removeMembers(context, ref, group.id, works);
    if (staged.isEmpty) return;
    setState(() {
      _selectedWorkIds.removeAll(staged);
      if (_selectedWorkIds.isEmpty) _isSelectionMode = false;
    });
  }

  void _prepareSearch(
    WorkGroup? group,
    _CollectionHiddenIds hidden,
    LibraryFacade library,
    PlaybackSubtitleService subtitles,
  ) {
    final hasLocalWorks = group != null && group.localCount > 0;
    final scope = (
      group,
      hidden,
      library,
      hasLocalWorks ? library.structureRevision : null,
      hasLocalWorks ? library.detailCacheService.revision : null,
    );
    if (_scope != scope) {
      _scope = scope;
      _suggestionsReady = false;
      if (!identical(_index?.group, group) ||
          !setEquals(_index?.hiddenIds, hidden.ids)) {
        _suggestions = null;
        _filtered = null;
      }
      _index = group == null
          ? null
          : CollectionSearchIndex(library, group, hidden.ids);
      _request = null;
    }
    final index = _index;
    if (index == null) return;
    final query = _draft.submittedQuery;
    final filters = _draft.filters;
    final checkSubtitles = query != null && filters.hasSubtitle != null;
    final key = (
      index,
      query,
      query == null ? null : filters,
      checkSubtitles ? subtitles : null,
      checkSubtitles ? _observedAvailabilityRevision : null,
    );
    if (_request == key) return;
    _request = key;
    _failed = false;
    if (query == null || _visibleQuery != query || _visibleFilters != filters) {
      _filtered = null;
    }
    if (query == null && _suggestionsReady) return;
    final terms = _draft.parsedSubmittedElements ?? emptySearchElements;
    // Identity distinguishes an older A request after an A -> B -> A edit.
    final token = _activeToken = Object();
    bool isCurrent() =>
        mounted && identical(token, _activeToken) && _request == key;
    unawaited(
      Future<void>(() async {
        if (!isCurrent()) return;
        try {
          if (query == null) {
            final suggestions = await index.suggestions(isCurrent);
            if (isCurrent()) {
              setState(() {
                _suggestions = suggestions;
                _suggestionsReady = true;
              });
            }
          } else {
            final results = await index.search(
              terms,
              filters,
              subtitles,
              isCurrent,
            );
            if (!isCurrent() || results == null) return;
            if (_selectedWorkIds.isNotEmpty) {
              _selectedWorkIds.retainAll(results.map((work) => work.id));
            }
            setState(() {
              _filtered = results;
              _visibleQuery = query;
              _visibleFilters = filters;
              _filteredRevision++;
              _isSelectionMode = _selectedWorkIds.isNotEmpty;
            });
          }
        } catch (error, stackTrace) {
          if (!isCurrent()) return;
          AppLogService.error(
            'collection_search_failed',
            error: error,
            stackTrace: stackTrace,
          );
          setState(() => _failed = true);
        }
      }),
    );
  }

  void _updateResultsHeader(bool selecting) {
    final previous = _resultsHeader;
    final current = _draft.submittedQuery == null
        ? null
        : (queryRevision: _queryRevision, selecting: selecting);
    _resultsHeader = current;
    if (previous == null ||
        current == null ||
        previous.queryRevision != current.queryRevision) {
      _pendingHeaderShift = 0;
      return;
    }
    if (previous.selecting == current.selecting ||
        !_resultsScrollController.hasClients) {
      return;
    }
    final position = _resultsScrollController.position;
    if (!position.hasContentDimensions) return;
    _pendingHeaderShift += current.selecting
        ? AppPageHeaderMetrics.secondRowOffset
        : -AppPageHeaderMetrics.secondRowOffset;
    position.correctBy(0);
  }

  Widget _searchError() => Center(
    child: AppEmptyState(
      key: const ValueKey<String>('collection_search_error_state'),
      icon: Icons.cloud_off_rounded,
      title: _i18n.tr('operation_failed_retry'),
      actionLabel: _i18n.tr('retry'),
      actionIcon: Icons.refresh_rounded,
      onAction: () => setState(() => _request = null),
    ),
  );

  Widget _buildTile(WorkGroup group, CollectionWork work, double? width) {
    final selecting = _isSelectionMode;
    final selected = _selectedWorkIds.contains(work.id);
    return UnifiedContextMenuRegion(
      buildEntries: () => _memberActions(
        context,
        ref,
        group,
        [work],
        select: () => _toggleSelection(work),
        bind: () => _bind(work),
        lookup: () => _lookup(work),
        remove: () => _remove(group, [work]),
      ),
      enabled: !selecting,
      shape: LibraryLikeCardMetrics.cardShapeOf(context),
      skipTraversal: true,
      child: CollectionWorkTile(
        work: work,
        gridWidth: width,
        selected: selected,
        selectionMode: selecting,
        showPlaybackActions: true,
        onTap: selecting
            ? () => _toggleSelection(work)
            : work.remoteOffline
            ? null
            : () {
                if (!work.available) {
                  unawaited(_bind(work));
                } else {
                  unawaited(openCollectionWork(context, ref, work));
                }
              },
        onLongPress: () => _toggleSelection(work),
      ),
    );
  }

  Widget _buildSelectionHeader(WorkGroup group, List<CollectionWork> results) {
    final chosen = [
      for (final work in results)
        if (_selectedWorkIds.contains(work.id)) work,
    ];
    final actions = _memberActions(
      context,
      ref,
      group,
      chosen,
      select: () => _toggleSelection(chosen.first),
      bind: () => _bind(chosen.first),
      lookup: () => _lookup(chosen.first),
      remove: () => _remove(group, chosen),
      exit: _exitSelectionMode,
    );
    return _selectionHeader(
      context,
      _i18n,
      'collection_search',
      chosen.length,
      results.length,
      _exitSelectionMode,
      () => setState(() {
        _selectedWorkIds.addAll(results.map((work) => work.id));
        _isSelectionMode = _selectedWorkIds.isNotEmpty;
      }),
      actions,
    );
  }

  Widget _buildSuggestions(double topInset) {
    final i18n = _i18n;
    final history = ref.watch(
      settingsStateProvider.select(
        (state) => state.value?.librarySearchHistory ?? const <String>[],
      ),
    );
    final (:voices, :tags) =
        _suggestions ?? (voices: const <String>[], tags: const <String>[]);
    final suggestionsFailed = _failed && _draft.submittedQuery == null;
    final suggestionsLoading =
        !_suggestionsReady && !suggestionsFailed && _index != null;
    return AppSearchSuggestionsView(
      scrollViewKey: const ValueKey('collection_search_suggestions'),
      scrollController: _suggestionsScrollController,
      topInset: topInset,
      draft: _draft,
      translate: i18n.tr,
      keyPrefix: 'collection_search',
      history: history,
      voiceTerms: voices,
      tagTerms: tags,
      onSubmitHistory: _onSubmitted,
      onToggleTerm: _toggleTerm,
      onClearHistory: () =>
          unawaited(clearSearchHistoryWithFeedback(context, online: false)),
      buildHistoryMenu: (item) =>
          buildSearchHistoryMenu(context, item, online: false),
      onMatchAllChanged: (value) => setState(() => _draft.setMatchAll(value)),
      onFiltersChanged: (value) => setState(() => _draft.filters = value),
      isLoading: suggestionsLoading,
      failed: suggestionsFailed,
      onRetry: () => setState(() => _request = null),
    );
  }

  Widget _buildResults(
    WorkGroup group,
    List<CollectionWork> filtered,
    String query,
    double topInset,
  ) {
    final i18n = _i18n;
    if (filtered.isEmpty) {
      return AppSearchEmptyResults(
        keyPrefix: 'collection_search',
        topInset: topInset,
        bottomInset: AppSearchPageScaffold.resultsBottomInset(context),
        title: i18n.tr('no_search_results'),
        message: i18n.tr('search_try_another_term'),
        hasActiveFilters: _draft.hasActiveFilters,
        clearFiltersLabel: i18n.tr('clear_filters'),
        onClearFilters: _clearFilters,
        editSearchLabel: i18n.tr('edit_search'),
        onEditSearch: _editSearch,
      );
    }

    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;
    return SearchHighlightScope(
      query: searchElementHighlight(query),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final metrics = ResponsiveLibraryCardGridMetrics.resolve(
            constraints.maxWidth,
            isGridMode: isGridMode,
          );
          return LibraryCardRenderScope(
            i18n: _i18n,
            language: _i18n.language,
            workNameDisplay: ref.watch(workNameDisplayProvider),
            coverResolution: ref.watch(coverImageResolutionProvider),
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
            child: WorkCardThemeScope.provide(
              context,
              listTagLineMaxWidth: metrics.listTagLineMaxWidth,
              child: CustomScrollView(
                key: const ValueKey<String>('collection_search_results'),
                controller: _resultsScrollController,
                physics: _resultsScrollPhysics,
                cacheExtent: 480,
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      LibraryLikeCardMetrics.listHorizontalPadding,
                      topInset,
                      LibraryLikeCardMetrics.listHorizontalPadding,
                      AppSearchPageScaffold.resultsBottomInset(context),
                    ),
                    sliver: buildResponsiveLibraryCardsSliver(
                      isGridMode: isGridMode,
                      metrics: metrics,
                      layoutKey: (group.id, _filteredRevision),
                      itemCount: filtered.length,
                      itemBuilder: (_, index) => _buildTile(
                        group,
                        filtered[index],
                        metrics.gridContentWidth,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = _i18n;
    final library = ref.read(libraryFacadeProvider);
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    _observeSubtitleService(subtitles);
    final group = ref.watch(
      collectionControllerProvider.select((c) => c?.group(widget.groupId)),
    );
    if (group?.localCount case final count? when count > 0) {
      ref.watch(
        libraryListUiProvider.select((state) => state.structureRevision),
      );
      ref.watch(libraryDetailRevisionProvider);
    }
    final hiddenIds = ref.watch(
      undoableRemovalStateProvider.select(
        (removals) => _CollectionHiddenIds({
          for (final key in removals.hiddenKeys)
            ?_memberWorkIdFromKey(key, widget.groupId),
        }),
      ),
    );
    _prepareSearch(group, hiddenIds, library, subtitles);
    final topInset = AppSearchPageScaffold.controlsTopInset(
      context,
      hasSecondRow: false,
    );
    final query = _draft.submittedQuery;
    final filtered = _filtered;
    final effectiveSelectionMode =
        _isSelectionMode && group != null && filtered != null;
    _updateResultsHeader(effectiveSelectionMode);
    final resultsTopInset = effectiveSelectionMode
        ? topInset + AppPageHeaderMetrics.secondRowOffset
        : topInset;

    final scaffold = AppSearchPageScaffold<void>(
      controller: _draft.textController,
      focusNode: _draft.focusNode,
      requestInitialFocus: widget.initialQuery.isEmpty,
      hintText: i18n.tr('search_audio_placeholder'),
      onScrollMetricsChanged: ref
          .read(libraryCoverUiControllerProvider)
          .viewportChanged,
      onChanged: _onChanged,
      onSubmitted: _onSubmitted,
      committedElements: _draft.parsedSubmittedElements,
      onRemoveElement: _removeElement,
      translate: i18n.tr,
      onCloseOrClear: _closeOrClear,
      showConfirmButton: query == null,
      onConfirm: _draft.canSubmitDraft
          ? () => _onSubmitted(_draft.textController.text)
          : null,
      confirmLabel: i18n.tr('confirm'),
      controlsOverlay: effectiveSelectionMode
          ? _buildSelectionHeader(group, filtered)
          : null,
      body: PageHeaderInset(
        topInset: topInset,
        child: _buildSuggestions(topInset),
      ),
      resultsBody: query == null || group == null
          ? null
          : PageHeaderInset(
              topInset: resultsTopInset,
              child: HeroMode(
                key: const ValueKey('collection_search_hero_mode'),
                enabled: false,
                child: _failed
                    ? _searchError()
                    : filtered == null
                    ? LibrarySkeletonListView(
                        topInset: resultsTopInset,
                        bottomInset: AppSearchPageScaffold.resultsBottomInset(
                          context,
                        ),
                        displayMode: ref.watch(workLibraryDisplayModeProvider),
                      )
                    : _buildResults(group, filtered, query, resultsTopInset),
              ),
            ),
    );
    return PopScope<void>(
      canPop: !effectiveSelectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && effectiveSelectionMode) {
          _exitSelectionMode();
        }
      },
      child: scaffold,
    );
  }
}

final class _CollectionHiddenIds {
  const _CollectionHiddenIds(this.ids);

  final Set<String> ids;

  @override
  bool operator ==(Object other) =>
      other is _CollectionHiddenIds && setEquals(ids, other.ids);

  @override
  int get hashCode => Object.hashAllUnordered(ids);
}

class _CollectionSearchResultsPhysics extends ClampingScrollPhysics {
  const _CollectionSearchResultsPhysics(this.takeHeaderShift, {super.parent});

  final double Function() takeHeaderShift;

  @override
  _CollectionSearchResultsPhysics applyTo(ScrollPhysics? ancestor) =>
      _CollectionSearchResultsPhysics(
        takeHeaderShift,
        parent: buildParent(ancestor),
      );

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final shift = takeHeaderShift();
    if (shift != 0) {
      return (newPosition.pixels + shift).clamp(
        newPosition.minScrollExtent,
        newPosition.maxScrollExtent,
      );
    }
    return super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
  }
}
