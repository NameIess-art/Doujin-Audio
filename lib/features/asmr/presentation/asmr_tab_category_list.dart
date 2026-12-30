part of 'asmr_tab.dart';

class _AsmrWorkRowsDelegate extends SliverChildBuilderDelegate {
  _AsmrWorkRowsDelegate(
    super.builder, {
    required this.works,
    required this.columnCount,
    required this.displayMode,
    required this.searchQuery,
    required this.searchSession,
    required this.loadAnimationRevision,
    this.gridContentWidth,
    super.childCount,
    super.findChildIndexCallback,
  }) : // Each card already isolates its paint, including cards sharing a row.
       super(addAutomaticKeepAlives: false, addRepaintBoundaries: false);

  final List<AsmrWork> works;
  final int columnCount;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final String searchQuery;
  final bool searchSession;
  final int loadAnimationRevision;

  @override
  bool shouldRebuild(covariant _AsmrWorkRowsDelegate oldDelegate) {
    // Paging progress and retry/footer updates do not change the row content.
    // Let mounted cards keep their layout and decoded covers for those commits.
    return !identical(works, oldDelegate.works) ||
        columnCount != oldDelegate.columnCount ||
        displayMode != oldDelegate.displayMode ||
        gridContentWidth != oldDelegate.gridContentWidth ||
        searchQuery != oldDelegate.searchQuery ||
        searchSession != oldDelegate.searchSession ||
        loadAnimationRevision != oldDelegate.loadAnimationRevision;
  }
}

class _AsmrCategoryList extends ConsumerStatefulWidget {
  const _AsmrCategoryList({
    super.key,
    required this.isActive,
    this.isPageActive,
    required this.category,
    required this.isLoadPending,
    required this.scrollController,
    required this.searchQuery,
    this.filters = emptySearchFilters,
    this.searchSession = false,
    required this.topInset,
    required this.bottomInset,
    required this.onRefresh,
    this.onClearFilters,
    this.onEditSearch,
    this.onOpenAccount,
    required this.selectionListenable,
    required this.onToggleSelection,
  });

  final bool Function() isActive;
  final bool Function()? isPageActive;
  final AsmrCategoryType category;
  final bool isLoadPending;
  final ScrollController scrollController;
  final String searchQuery;
  final SearchFilters filters;
  final bool searchSession;
  final double topInset;
  final double bottomInset;
  final Future<void> Function() onRefresh;
  final VoidCallback? onClearFilters;
  final VoidCallback? onEditSearch;
  final VoidCallback? onOpenAccount;
  final ValueListenable<({bool active, Set<String> ids})> selectionListenable;
  final ValueChanged<AsmrWork> onToggleSelection;

  @override
  ConsumerState<_AsmrCategoryList> createState() => _AsmrCategoryListState();
}

class _AsmrCategoryListState extends ConsumerState<_AsmrCategoryList>
    with TickerProviderStateMixin {
  final GlobalKey<GlassRefreshIndicatorState> _refreshIndicatorKey =
      GlobalKey();
  final _masonryGridKey = GlobalKey();
  ({Object? paginationToken, int workCount})? _loadMoreTriggeredInCurrentScroll;
  bool _automaticLoadMoreScheduled = false;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  AsmrCategoryStateRequest? _lastPresentedRequest;
  AsmrLibraryController? _lastPresentedController;
  AsmrCategoryViewState? _lastPresentedState;
  ({
    SearchFilters filters,
    AsmrCategoryViewState source,
    AsmrCategoryViewState result,
  })?
  _filteredProjection;
  late final String _automaticLoadMoreCommitKey =
      'asmr_load_more_${identityHashCode(this)}';
  AsmrCategoryViewState? _lastLoadState;
  final Map<String, Animation<double>> _loadingWorkAnimations = {};
  final Set<AnimationController> _loadingBatchControllers = {};
  final List<AnimationController> _pendingDisposedLoadControllers = [];
  bool _loadControllerDisposeScheduled = false;
  int _loadAnimationRevision = 0;
  final Map<String, GlobalKey> _itemKeys = {};
  final Map<String, _SelectableAsmrWorkCard> _workCardCache = {};
  List<AsmrWork> _visibleWorksCache = const [];
  Object? _visiblePaginationToken;
  int _gridLayoutGeneration = 0;
  Map<String, int> _workIndexById = {};
  Map<Key, int> _workKeyIndices = {};
  LibraryCoverUiController? _coverUi;
  BuildContext? _coverContext;
  (AsmrCategoryType, String, int, Object?)? _lastNotifiedErrorKey;
  bool _unavailableFeedbackScheduled = false;

  Future<void> _handleRefresh() {
    clearAsmrUnavailableNotice(
      ref.read(asmrLibraryControllerProvider) ?? this,
    );
    _lastNotifiedErrorKey = null;
    return widget.onRefresh();
  }

  ({bool order, bool layout}) _appendCompatibility(
    List<AsmrWork> works,
    AsmrCategoryViewState state,
  ) {
    const reset = (order: false, layout: false);
    final append = state.appendedTo;
    if (append == null ||
        !identical(append.token, _visiblePaginationToken) ||
        append.length != _visibleWorksCache.length ||
        works.length < append.length) {
      return reset;
    }
    var layout = true;
    for (final index in AsmrWorkSnapshot.changedPrefixIndices(
      _visibleWorksCache,
      works,
    )) {
      final before = _visibleWorksCache[index];
      final after = works[index];
      if (before.workKey != after.workKey) return reset;
      layout = layout && _hasSameGridMetadata(before, after);
    }
    return (order: true, layout: layout);
  }

  List<AsmrWork> _prepareVisibleWorks(
    List<AsmrWork> works,
    AsmrCategoryViewState state,
    ({bool order, bool layout}) append,
  ) {
    if (identical(_visibleWorksCache, works)) {
      _visiblePaginationToken = state.paginationToken;
      return _visibleWorksCache;
    }
    final extendsVisibleOrder = append.order;
    final preservesGridLayout = append.layout;
    final start = extendsVisibleOrder ? _visibleWorksCache.length : 0;
    _visiblePaginationToken = state.paginationToken;
    _visibleWorksCache = works;
    if (!preservesGridLayout) _gridLayoutGeneration++;
    if (!extendsVisibleOrder) {
      _workIndexById = {};
      _workKeyIndices = {};
    }
    for (var index = start; index < works.length; index++) {
      final id = works[index].workKey;
      _workIndexById[id] = index;
      final key = _itemKeys[id];
      if (key != null) _workKeyIndices[key] = index;
    }
    if (!extendsVisibleOrder) {
      _itemKeys.removeWhere((id, _) => !_workIndexById.containsKey(id));
      _workCardCache.removeWhere((id, _) => !_workIndexById.containsKey(id));
    }
    return works;
  }

  static bool _hasSameGridMetadata(AsmrWork before, AsmrWork after) =>
      before.title == after.title &&
      before.circleName == after.circleName &&
      listEquals(before.voiceActors, after.voiceActors) &&
      listEquals(before.tags, after.tags) &&
      before.releaseDate == after.releaseDate &&
      before.rating == after.rating &&
      before.userRating == after.userRating &&
      before.reviewText.isEmpty == after.reviewText.isEmpty;

  bool get _isActive =>
      widget.isActive() &&
      (widget.isPageActive?.call() ?? true) &&
      (_tickerModeNotifier?.value.enabled ?? true) &&
      _route?.isCurrent != false;

  ModalRoute<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = TickerMode.getValuesNotifier(context);
    if (!identical(notifier, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_handleActivityChanged);
      _tickerModeNotifier = notifier;
      notifier.addListener(_handleActivityChanged);
    }
    _handleActivityChanged();
  }

  void _handleActivityChanged() {
    _coverUi?.refreshBrowsePrefetch(this);
    if (!_isActive) {
      UiInteractionCoordinator.instance.cancelCommit(
        _automaticLoadMoreCommitKey,
      );
      _automaticLoadMoreScheduled = false;
      _loadMoreTriggeredInCurrentScroll = null;
      // Retained cards still reference these animations. TickerMode pauses them
      // while the next data commit establishes a fresh pagination baseline.
      _lastLoadState = null;
      return;
    }
    final state = _lastPresentedState;
    if (state != null) _scheduleAutomaticLoadMore(state);
  }

  @override
  void didUpdateWidget(covariant _AsmrCategoryList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.category != widget.category ||
        oldWidget.searchSession != widget.searchSession ||
        oldWidget.filters != widget.filters ||
        canonicalElementQuery(oldWidget.searchQuery) !=
            canonicalElementQuery(widget.searchQuery)) {
      _filteredProjection = null;
      _clearLoadAnimations();
      _lastLoadState = null;
    }
    _handleActivityChanged();
  }

  AsmrCategoryViewState _applyFilters(AsmrCategoryViewState state) {
    final filters = widget.filters;
    if (filters == emptySearchFilters) return state;
    final cached = _filteredProjection;
    final previous = cached?.filters == filters ? cached : null;
    if (previous != null && identical(previous.source, state)) {
      return previous.result;
    }

    final append = state.appendedTo;
    List<AsmrWork>? matches;
    ({Object token, int length})? filteredAppend;
    if (previous != null && identical(previous.source.works, state.works)) {
      matches = previous.result.works;
      if (identical(previous.source.paginationToken, state.paginationToken)) {
        filteredAppend = previous.result.appendedTo;
      }
    } else if (previous != null &&
        append != null &&
        identical(append.token, previous.source.paginationToken) &&
        append.length == previous.source.works.length &&
        state.works.length >= append.length) {
      final previousMatches = previous.result.works;
      final replacements = _filteredPrefixUpdates(
        previous.source.works,
        state.works,
        previousMatches,
        filters,
      );
      if (replacements != null) {
        matches = AsmrWorkSnapshot(previousMatches).updated(
          additions: state.works
              .skip(append.length)
              .where((work) => work.matchesFilters(filters)),
          replacements: replacements,
        );
        filteredAppend = (token: append.token, length: previousMatches.length);
      }
    }
    matches ??= AsmrWorkSnapshot(
      state.works.where((work) => work.matchesFilters(filters)),
    );
    final result = state.withFilteredWorks(matches, appendedTo: filteredAppend);
    _filteredProjection = (filters: filters, source: state, result: result);
    return result;
  }

  Map<int, AsmrWork>? _filteredPrefixUpdates(
    List<AsmrWork> previous,
    List<AsmrWork> current,
    List<AsmrWork> previousMatches,
    SearchFilters filters,
  ) {
    final replacements = <int, AsmrWork>{};
    for (final index in AsmrWorkSnapshot.changedPrefixIndices(
      previous,
      current,
    )) {
      final before = previous[index];
      final after = current[index];
      // The mounted projection already indexes selected work keys. If a
      // different projection is on screen, its indices cannot be reused.
      if (!identical(previousMatches, _visibleWorksCache) ||
          before.workKey != after.workKey) {
        return null;
      }
      final target = _workIndexById[before.workKey];
      if (after.matchesFilters(filters) != (target != null)) return null;
      if (target != null) replacements[target] = after;
    }
    return replacements;
  }

  @override
  void dispose() {
    _coverUi?.cancelBrowsePrefetch(this);
    _tickerModeNotifier?.removeListener(_handleActivityChanged);
    UiInteractionCoordinator.instance.cancelCommit(_automaticLoadMoreCommitKey);
    _clearLoadAnimations(immediate: true);
    super.dispose();
  }

  void _retireLoadControllers(Iterable<AnimationController> controllers) {
    var added = false;
    for (final controller in controllers) {
      controller.stop(canceled: false);
      _pendingDisposedLoadControllers.add(controller);
      added = true;
    }
    if (!added || _loadControllerDisposeScheduled) return;
    _loadControllerDisposeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadControllerDisposeScheduled = false;
      _disposePendingLoadControllers();
    });
  }

  void _disposePendingLoadControllers() {
    if (_pendingDisposedLoadControllers.isEmpty) return;
    final controllers = List<AnimationController>.of(
      _pendingDisposedLoadControllers,
    );
    _pendingDisposedLoadControllers.clear();
    for (final controller in controllers) {
      controller.dispose();
    }
  }

  void _clearLoadAnimations({bool immediate = false}) {
    if (_loadingWorkAnimations.isNotEmpty) {
      _loadingWorkAnimations.clear();
      _loadAnimationRevision++;
    }
    if (_loadingBatchControllers.isEmpty) {
      if (immediate) _disposePendingLoadControllers();
      return;
    }
    final controllers = List<AnimationController>.of(_loadingBatchControllers);
    _loadingBatchControllers.clear();
    if (immediate) {
      for (final controller in controllers) {
        controller.dispose();
      }
      _disposePendingLoadControllers();
      return;
    }
    _retireLoadControllers(controllers);
  }

  void _updateLoadAnimations(
    AsmrCategoryViewState state,
    List<AsmrWork> works, {
    required bool reduceMotion,
  }) {
    if (!_isActive) {
      _lastLoadState = null;
      return;
    }
    final previous = _lastLoadState;
    _lastLoadState = state;
    if (reduceMotion || state.isLoading || state.isRefreshing) {
      _clearLoadAnimations();
      return;
    }
    // Skip fading newly appended batches during fast scroll without cutting
    // off already-visible older batches mid-fade.
    if (_coverContext?.mounted == true &&
        ScrollActivityGate.isFastScrollingWithoutDependencyOf(_coverContext!)) {
      return;
    }
    if (previous == null ||
        previous.works.isEmpty ||
        !previous.hasMore ||
        previous.isLoading ||
        previous.isRefreshing ||
        works.length <= previous.works.length) {
      return;
    }
    final append = state.appendedTo;
    if (append == null ||
        !identical(append.token, previous.paginationToken) ||
        append.length != previous.works.length) {
      for (var i = 0; i < previous.works.length; i++) {
        if (previous.works[i].workKey != works[i].workKey) return;
      }
    }
    // Start once when a page enters the rendered data, including offscreen
    // records. Lazy card creation then observes the batch's current opacity.
    final controller = AnimationController(
      vsync: this,
      duration: kAppFadeDuration,
    );
    final animation = controller.drive(CurveTween(curve: kAppFadeCurve));
    _loadingBatchControllers.add(controller);
    for (final work in works.skip(previous.works.length)) {
      _loadingWorkAnimations[work.workKey] = animation;
    }
    _loadAnimationRevision++;
    controller.forward().then((_) {
      if (!_loadingBatchControllers.remove(controller)) return;
      _loadingWorkAnimations.removeWhere((_, value) => value == animation);
      // Keep the finished controller alive until the next natural rebuild or
      // disposal so mounted FadeTransitions stay at opacity 1 without forcing
      // an immediate full-list rebuild when each batch finishes fading in.
      _pendingDisposedLoadControllers.add(controller);
      if (!mounted) {
        _disposePendingLoadControllers();
      } else if (_pendingDisposedLoadControllers.length >= 6 &&
          _loadingBatchControllers.isEmpty) {
        // Reclaim accumulated pagination controllers once idle without
        // detaching any mounted FadeTransition mid-frame.
        setState(() => _loadAnimationRevision++);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_loadingBatchControllers.isEmpty) {
            _disposePendingLoadControllers();
          }
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _coverUi = ref.read(libraryCoverUiControllerProvider);
    final coverResolution = ref.watch(coverImageResolutionProvider);
    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;
    final normalizedSearchQuery = canonicalElementQuery(widget.searchQuery);
    final request = (
      category: widget.category,
      searchQuery: normalizedSearchQuery,
      searchSession: widget.searchSession,
    );
    final categoryProvider = asmrCategoryStateProvider(request);
    final snapshot = ref.watch(categoryProvider);
    final controller = ref.read(asmrLibraryControllerProvider);
    if (_lastPresentedRequest != request ||
        !identical(_lastPresentedController, controller)) {
      _lastPresentedRequest = request;
      _lastPresentedController = controller;
      _lastPresentedState = null;
      _filteredProjection = null;
    }
    // A deferred projection must not replace the last published cards with a
    // placeholder while the page's subscriptions resume.
    if (!snapshot.isLoading && snapshot.value != null) {
      _lastPresentedState = snapshot.value;
    }
    if (_lastPresentedState == null &&
        normalizedSearchQuery.isEmpty &&
        !widget.searchSession &&
        controller?.hasLoadedCategory(widget.category) == true) {
      _lastPresentedState = controller!.categoryViewState(widget.category);
    }
    final rawState =
        _lastPresentedState ??
        AsmrCategoryViewState(
          category: widget.category,
          works: const <AsmrWork>[],
          isLoading: false,
          isLoadingMore: false,
          isRefreshing: false,
          isStale: false,
          hasAttemptedLoad: false,
          hasMore: false,
          needsLoadMoreRetry: false,
          totalCount: 0,
          activeQuery: widget.searchQuery,
          lastError: null,
          operationError: null,
          revision: 0,
        );
    final loadedUnfilteredCount = rawState.works.length;
    final state = _applyFilters(rawState);
    final queryMismatch =
        widget.category != AsmrCategoryType.history &&
        canonicalElementQuery(state.activeQuery) != normalizedSearchQuery;
    final works = queryMismatch ? const <AsmrWork>[] : state.works;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (snapshot.isLoading) {
      // Retained cards are not a new data commit. After reactivation, establish
      // the new provider baseline before animating subsequent appended pages.
      _clearLoadAnimations();
      _lastLoadState = null;
    } else {
      _updateLoadAnimations(state, works, reduceMotion: reduceMotion);
    }

    final append = identical(_visibleWorksCache, works)
        ? (order: false, layout: false)
        : _appendCompatibility(works, state);
    final visibleWorks = _prepareVisibleWorks(works, state, append);
    // Outgoing placeholder transitions can still build the previous list.
    // Keep each delegate's indices with the projection it renders.
    final workIndexById = _workIndexById;
    final workKeyIndices = _workKeyIndices;
    final playbackAvailable = ref.watch(
      asmrPlaybackCoordinatorProvider.select((c) => c != null),
    );

    Widget buildWorkCard(AsmrWork work, {double? gridContentWidth}) {
      var card = _workCardCache[work.workKey];
      if (card == null ||
          !identical(card.work, work) ||
          card.displayMode != displayMode ||
          card.gridContentWidth != gridContentWidth ||
          card.searchQuery != widget.searchQuery ||
          card.actionsAvailable != playbackAvailable ||
          !identical(card.selectionListenable, widget.selectionListenable)) {
        if (_workCardCache.length >= 192) {
          _workCardCache.removeWhere(
            (id, _) => _itemKeys[id]?.currentContext == null,
          );
        }
        // Paging changes the row delegate, but unchanged mounted cards can
        // reuse their complete widget instead of rebuilding text and artwork.
        card = _SelectableAsmrWorkCard(
          work: work,
          displayMode: displayMode,
          gridContentWidth: gridContentWidth,
          searchQuery: widget.searchQuery,
          actionsAvailable: playbackAvailable,
          selectionListenable: widget.selectionListenable,
          onLongPress: () => widget.onToggleSelection(work),
          onToggleSelect: () => widget.onToggleSelection(work),
        );
        _workCardCache[work.workKey] = card;
      }
      final workCard = FadeTransition(
        key: ValueKey<String>('asmr-work-${work.workKey}'),
        opacity:
            _loadingWorkAnimations[work.workKey] ??
            const AlwaysStoppedAnimation<double>(1),
        child: RepaintBoundary(
          child: widget.searchSession
              ? card
              : BrowseAnchor(id: work.workKey, child: card),
        ),
      );
      // Retain the card and decoded cover when rows regroup on resize.
      var key = _itemKeys[work.workKey];
      if (key == null) {
        if (_itemKeys.length >= 192) {
          final staleIds = <String>[];
          _itemKeys.forEach((id, itemKey) {
            if (itemKey.currentContext == null) {
              staleIds.add(id);
            }
          });
          for (final id in staleIds) {
            final removedKey = _itemKeys.remove(id);
            if (removedKey != null) {
              _workKeyIndices.remove(removedKey);
              workKeyIndices.remove(removedKey);
            }
            _workCardCache.remove(id);
          }
        }
        key = GlobalKey();
        _itemKeys[work.workKey] = key;
      }
      workKeyIndices[key] = workIndexById[work.workKey]!;
      return KeyedSubtree(key: key, child: workCard);
    }

    final showPlaceholder =
        (queryMismatch && state.operationError == null) ||
        (widget.isLoadPending && normalizedSearchQuery.isNotEmpty) ||
        (visibleWorks.isEmpty &&
            (widget.isLoadPending ||
                state.isLoading ||
                !state.hasAttemptedLoad));
    if (showPlaceholder || visibleWorks.isEmpty) {
      _coverUi!.cancelBrowsePrefetch(this);
    }
    final activeError = state.operationError ?? state.lastError;
    if (!showPlaceholder &&
        !state.isLoading &&
        !state.isRefreshing &&
        state.hasAttemptedLoad &&
        _isActive) {
      if (activeError == null && controller != null) {
        clearAsmrUnavailableNotice(controller);
        _lastNotifiedErrorKey = null;
      } else if (activeError != null &&
          visibleWorks.isNotEmpty &&
          shouldShowAsmrUnavailableFeedback(activeError)) {
        final errorKey = (
          widget.category,
          normalizedSearchQuery,
          state.revision,
          activeError,
        );
        if (_lastNotifiedErrorKey != errorKey &&
            !_unavailableFeedbackScheduled) {
          _lastNotifiedErrorKey = errorKey;
          final scopeOwner = controller ?? this;
          if (consumeAsmrUnavailableNotice(scopeOwner, activeError)) {
            _unavailableFeedbackScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _unavailableFeedbackScheduled = false;
              if (!mounted || !_isActive) return;
              showAsmrUnavailableFeedback(
                context: context,
                i18n: ref.read(appLanguageProviderInstanceProvider),
                error: activeError,
                onRetry: () {
                  if (!mounted) return;
                  if ((parseSearchElements(widget.searchQuery)?.any.length ??
                              0) >
                          1 &&
                      state.hasMore) {
                    clearAsmrUnavailableNotice(scopeOwner);
                    _lastNotifiedErrorKey = null;
                    unawaited(_loadMore());
                  } else {
                    unawaited(_handleRefresh());
                  }
                },
              );
            });
          }
        }
      }
    }
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final isAndroid = theme.platform == TargetPlatform.android;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final mediaPadding = MediaQuery.paddingOf(context);
    final leftPadding =
        LibraryLikeCardMetrics.listHorizontalPadding + mediaPadding.left;
    final rightPadding =
        LibraryLikeCardMetrics.listHorizontalPadding + mediaPadding.right;
    double? listWidth;
    Widget? workList;
    final scrollable = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification) {
          final nearBottom =
              notification.metrics.extentAfter <=
              notification.metrics.viewportDimension;
          final towardBottom = (notification.scrollDelta ?? 0) > 0;
          if (nearBottom &&
              towardBottom &&
              (!state.needsLoadMoreRetry || notification.dragDetails != null)) {
            _loadMoreOncePerScroll(state);
          }
        } else if (notification is OverscrollNotification) {
          final isManualBottomOverscroll =
              notification.dragDetails != null && notification.overscroll > 0;
          if (state.needsLoadMoreRetry && isManualBottomOverscroll) {
            _loadMoreOncePerScroll(state);
          }
        } else if (notification is ScrollEndNotification) {
          _loadMoreTriggeredInCurrentScroll = null;
        }
        return false;
      },
      child: GlassRefreshIndicator(
            key: _refreshIndicatorKey,
            lockChildWhileRefreshing: true,
            color: primaryColor,
            backgroundColor: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest,
            edgeOffset: widget.topInset,
            displacement: 32,
            triggerMode: GlassRefreshIndicatorTriggerMode.anywhere,
            onRefresh: _handleRefresh,
            child: PlaceholderContentTransition(
              showPlaceholder: showPlaceholder,
              placeholder: Padding(
                padding: EdgeInsets.only(
                  left: mediaPadding.left,
                  right: mediaPadding.right,
                ),
                child: LibrarySkeletonListView(
                  key: const ValueKey('loading'),
                  topInset: widget.topInset,
                  bottomInset:
                      widget.bottomInset + (widget.searchSession ? 0 : 16),
                  displayMode: displayMode,
                ),
              ),
              content: LayoutBuilder(
                builder: (context, constraints) {
                  _coverContext = context;
                  // Keyboard height changes only resize the viewport. New
                  // data or a width change still rebuilds the row delegates.
                  if (listWidth == constraints.maxWidth && workList != null) {
                    return workList!;
                  }
                  listWidth = constraints.maxWidth;
                  final innerWidth = math.max(
                    0.0,
                    constraints.maxWidth - leftPadding - rightPadding,
                  );
                  final columnCount = isGridMode
                      ? responsiveLibraryGridColumnCount(innerWidth)
                      : responsiveLibraryCardColumnCount(innerWidth);
                  final gridCardWidth = isGridMode
                      ? responsiveLibraryGridCardWidth(
                          constraints.maxWidth,
                          columnCount: columnCount,
                          horizontalPadding: leftPadding + rightPadding,
                        )
                      : 0.0;
                  final prefetchCoverLogicalWidth = isGridMode
                      ? math.max(
                          1.0,
                          gridCardWidth -
                              LibraryLikeCardMetrics.coverDistance * 2,
                        )
                      : LibraryLikeCardMetrics.coverHeight *
                            LibraryLikeCardMetrics.coverAspectRatio;
                  if (!showPlaceholder && visibleWorks.isNotEmpty) {
                    final library = ref.read(libraryFacadeProvider);
                    _coverUi!.updateBrowsePrefetch(
                      owner: this,
                      context: context,
                      scrollController: widget.scrollController,
                      source: visibleWorks,
                      itemCount: visibleWorks.length,
                      columnCount: columnCount,
                      topPadding: widget.topInset,
                      rowExtent: LibraryLikeCardMetrics.rootTileHeight,
                      masonryGridKey: isGridMode ? _masonryGridKey : null,
                      cacheWidth: coverThumbnailCacheWidth(
                        logicalWidth: prefetchCoverLogicalWidth,
                        devicePixelRatio: MediaQuery.devicePixelRatioOf(
                          context,
                        ),
                        resolution: coverResolution,
                      ),
                      coverAt: (index) {
                        final url =
                            visibleWorks[index].browseCoverUrls.firstOrNull;
                        return url == null
                            ? null
                            : library.coverPathFutureForRemoteCover(url);
                      },
                      isActive: () => mounted && _isActive,
                    );
                  } else {
                    _coverUi!.cancelBrowsePrefetch(this);
                  }
                  if (!widget.searchSession) {
                    BrowsePageScroll.setAnchorIds(
                      context,
                      null,
                      columnCount: !isGridMode
                          ? columnCount
                          : null,
                      rowExtent: isGridMode
                          ? null
                          : LibraryLikeCardMetrics.rootTileHeight,
                      topPadding: widget.topInset,
                      masonryGridKey: isGridMode ? _masonryGridKey : null,
                    );
                  }
                  final rowCount = isGridMode
                      ? visibleWorks.length
                      : (visibleWorks.length / columnCount).ceil();
                  final hasLoadMore = state.isLoadingMore || state.hasMore;
                  Widget buildRetry() {
                    final isWindows =
                        defaultTargetPlatform == TargetPlatform.windows;
                    return TextButton(
                      key: ValueKey<String>(
                        isWindows
                            ? 'asmr_load_more_retry'
                            : 'asmr_load_more_retry_hint',
                      ),
                      onPressed: state.isLoadingMore
                          ? null
                          : () => _loadMore(
                              expectedPaginationToken: state.paginationToken,
                            ),
                      style: appCompactTextButtonStyle(
                        platform: theme.platform,
                        foregroundColor: isWindows
                            ? null
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                      child: Text(
                        i18n.tr('asmr_load_more_failed'),
                        style: isWindows
                            ? null
                            : theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                      ),
                    );
                  }

                  IconData emptyCategoryIcon() {
                    if (widget.searchSession ||
                        widget.filters != emptySearchFilters) {
                      return Icons.search_off_rounded;
                    }
                    return switch (widget.category) {
                      AsmrCategoryType.favorites =>
                        Icons.favorite_border_rounded,
                      AsmrCategoryType.history => Icons.history_rounded,
                      _ => Icons.cloud_outlined,
                    };
                  }

                  Widget buildFooter(BuildContext context) {
                    final isAuthError =
                        activeError != null &&
                        AsmrApiException.isAuthenticationError(activeError);
                    final hasFilters = widget.filters != emptySearchFilters;
                    return AnimatedSwitcher(
                      key: const ValueKey<String>('asmr_load_more_footer'),
                      duration: reduceMotion ? Duration.zero : kAppFadeDuration,
                      switchInCurve: kAppFadeCurve,
                      switchOutCurve: kAppFadeCurve,
                      child: visibleWorks.isEmpty && activeError != null
                          ? Padding(
                              key: ValueKey(('asmr_error', activeError)),
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AppEmptyState(
                                    key: const ValueKey<String>(
                                      'asmr_category_error_state',
                                    ),
                                    icon: isAuthError
                                        ? Icons.account_circle_outlined
                                        : Icons.cloud_off_rounded,
                                    title: localizedAsmrCatalogErrorText(
                                      i18n,
                                      activeError,
                                    ),
                                    actionLabel:
                                        isAuthError &&
                                            widget.onOpenAccount != null
                                        ? i18n.tr('asmr_relogin')
                                        : i18n.tr('retry'),
                                    actionIcon:
                                        isAuthError &&
                                            widget.onOpenAccount != null
                                        ? Icons.login_rounded
                                        : Icons.refresh_rounded,
                                    onAction:
                                        isAuthError &&
                                            widget.onOpenAccount != null
                                        ? widget.onOpenAccount
                                        : () => unawaited(_handleRefresh()),
                                  ),
                                  if (isAuthError &&
                                      widget.onOpenAccount != null)
                                    TextButton.icon(
                                      key: const ValueKey<String>(
                                        'asmr_category_error_retry',
                                      ),
                                      style: appCompactTextButtonStyle(
                                        platform: theme.platform,
                                      ),
                                      onPressed: () =>
                                          unawaited(_handleRefresh()),
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 18,
                                      ),
                                      label: Text(i18n.tr('retry')),
                                    ),
                                ],
                              ),
                            )
                          : visibleWorks.isEmpty &&
                                hasLoadMore &&
                                hasFilters &&
                                state.lastError == null
                          ? Padding(
                              key: const ValueKey('asmr_filtered_load_more'),
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (loadedUnfilteredCount > 0) ...[
                                    Text(
                                      i18n.tr('asmr_filter_loaded_empty', {
                                        'count': loadedUnfilteredCount
                                            .toString(),
                                      }),
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                    const SizedBox(height: 8),
                                  ],
                                  if (state.needsLoadMoreRetry &&
                                      !state.isLoadingMore)
                                    buildRetry()
                                  else
                                    AppLoadingTitle(
                                      loading: true,
                                      child: Text(i18n.tr('my_load_more')),
                                    ),
                                  if (widget.onClearFilters != null) ...[
                                    if (!isAndroid)
                                      const SizedBox(height: AppSpacing.xs),
                                    TextButton.icon(
                                      key: const ValueKey(
                                        'asmr_filtered_clear_filters',
                                      ),
                                      style: appCompactTextButtonStyle(
                                        platform: theme.platform,
                                        scaleOnPress: true,
                                      ),
                                      onPressed: widget.onClearFilters,
                                      icon: const Icon(
                                        Icons.filter_alt_off_rounded,
                                        size: 18,
                                      ),
                                      label: Text(i18n.tr('clear_filters')),
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : visibleWorks.isEmpty
                          ? Padding(
                              key: ValueKey(('asmr_empty', state.lastError)),
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AppEmptyState(
                                    icon: emptyCategoryIcon(),
                                    title: i18n.tr(
                                      widget.searchSession
                                          ? 'no_search_results'
                                          : 'asmr_empty_category',
                                    ),
                                    message:
                                        hasFilters && loadedUnfilteredCount > 0
                                        ? i18n.tr('asmr_filter_loaded_empty', {
                                            'count': loadedUnfilteredCount
                                                .toString(),
                                          })
                                        : widget.searchSession
                                        ? i18n.tr('search_try_another_term')
                                        : null,
                                    actionLabel:
                                        hasFilters &&
                                            widget.onClearFilters != null
                                        ? i18n.tr('clear_filters')
                                        : widget.searchSession &&
                                              widget.onEditSearch != null
                                        ? i18n.tr('edit_search')
                                        : null,
                                    actionIcon:
                                        hasFilters &&
                                            widget.onClearFilters != null
                                        ? Icons.filter_alt_off_rounded
                                        : Icons.edit_rounded,
                                    onAction:
                                        hasFilters &&
                                            widget.onClearFilters != null
                                        ? widget.onClearFilters
                                        : widget.searchSession
                                        ? widget.onEditSearch
                                        : null,
                                  ),
                                  if (hasLoadMore)
                                    TextButton(
                                      style: appTextButtonStyle(),
                                      key: const ValueKey(
                                        'asmr_empty_load_more',
                                      ),
                                      onPressed: state.isLoadingMore
                                          ? null
                                          : _loadMore,
                                      child: Text(i18n.tr('my_load_more')),
                                    ),
                                ],
                              ),
                            )
                          : !hasLoadMore
                          ? const SizedBox.shrink(
                              key: ValueKey<String>('asmr_load_more_complete'),
                            )
                          : Padding(
                              key: ValueKey((
                                'asmr_load_more_visible',
                                state.needsLoadMoreRetry,
                              )),
                              padding: const EdgeInsets.only(top: 4, bottom: 4),
                              child: Center(
                                child: state.needsLoadMoreRetry
                                    ? buildRetry()
                                    : AppLoadingTitle(
                                        key: const ValueKey<String>(
                                          'asmr_load_more_progress',
                                        ),
                                        loading: true,
                                        child: Text(
                                          i18n.tr('my_load_more'),
                                          style: theme.textTheme.bodySmall,
                                        ),
                                      ),
                              ),
                            ),
                    );
                  }

                  final gridContentWidth = isGridMode
                      ? prefetchCoverLogicalWidth
                      : null;
                  final rows = _AsmrWorkRowsDelegate(
                    (context, rowIndex) {
                      if (isGridMode || columnCount == 1) {
                        return buildWorkCard(
                          visibleWorks[rowIndex],
                          gridContentWidth: gridContentWidth,
                        );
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
                                  rowIndex * columnCount + column <
                                      visibleWorks.length
                                  ? buildWorkCard(
                                      visibleWorks[rowIndex * columnCount +
                                          column],
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ],
                      );
                    },
                    works: visibleWorks,
                    columnCount: columnCount,
                    displayMode: displayMode,
                    gridContentWidth: gridContentWidth,
                    searchQuery: widget.searchQuery,
                    searchSession: widget.searchSession,
                    loadAnimationRevision: _loadAnimationRevision,
                    childCount: rowCount,
                    findChildIndexCallback: isGridMode || columnCount == 1
                        ? (key) {
                            final index = workKeyIndices[key];
                            return index != null && index < visibleWorks.length
                                ? index
                                : null;
                          }
                        : null,
                  );
                  final footer = RepaintBoundary(
                    child: Builder(builder: buildFooter),
                  );
                  final listTagLineMaxWidth = isGridMode
                      ? null
                      : LibraryLikeCardMetrics.listTagLineMaxWidth(
                          math.max(
                            0.0,
                            constraints.maxWidth -
                                mediaPadding.left -
                                mediaPadding.right,
                          ),
                          columnCount: columnCount,
                        );
                  Widget scrollView = CustomScrollView(
                      key: PageStorageKey(widget.category),
                      controller: widget.scrollController,
                      cacheExtent: widget.searchSession ? 60 : 160,
                      physics: AlwaysScrollableScrollPhysics(
                        parent: GlassRefreshIndicatorScrollPhysics(
                          isIndicatorVisible: () =>
                              _refreshIndicatorKey
                                  .currentState
                                  ?.isIndicatorVisible ??
                              false,
                        ),
                      ),
                      semanticChildCount: rowCount + 1,
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            leftPadding,
                            widget.topInset,
                            rightPadding,
                            0,
                          ),
                          sliver: isGridMode
                              ? SliverMasonryGrid(
                                  key: _masonryGridKey,
                                  crossAxisCount: columnCount,
                                  layoutKey: _gridLayoutGeneration,
                                  estimatedItemExtent:
                                      LibraryLikeCardMetrics.estimatedGridTileExtent(
                                        prefetchCoverLogicalWidth,
                                      ),
                                  delegate: rows,
                                )
                              : SliverFixedExtentList(
                                  itemExtent:
                                      LibraryLikeCardMetrics.rootTileHeight,
                                  delegate: rows,
                                ),
                        ),
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            leftPadding,
                            0,
                            rightPadding,
                            widget.bottomInset +
                                (widget.searchSession ? 0 : 16),
                          ),
                          sliver: SliverLayoutBuilder(
                            builder: (context, constraints) {
                              if (constraints.remainingCacheExtent > 0 &&
                                  !state.needsLoadMoreRetry) {
                                _scheduleAutomaticLoadMore(state);
                              }
                              // The footer is measured offscreen too; keep its
                              // progress indicator idle until it can be painted.
                              final footerChild = TickerMode(
                                enabled: constraints.remainingPaintExtent > 0,
                                child: IndexedSemantics(
                                  index: rowCount,
                                  child: footer,
                                ),
                              );
                              if (visibleWorks.isEmpty) {
                                return SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Center(child: footerChild),
                                );
                              }
                              return SliverToBoxAdapter(child: footerChild);
                            },
                          ),
                        ),
                      ],
                    );
                  if (widget.searchQuery.isNotEmpty) {
                    scrollView = SearchHighlightScope(
                      query: searchElementHighlight(widget.searchQuery),
                      child: scrollView,
                    );
                  }
                  return workList = LibraryCardRenderScope(
                    i18n: i18n,
                    language: i18n.language,
                    workNameDisplay: WorkNameDisplay.workTitle,
                    coverResolution: coverResolution,
                    devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                    child: WorkCardThemeScope.provide(
                      context,
                      listTagLineMaxWidth: listTagLineMaxWidth,
                      child: scrollView,
                    ),
                  );
                },
              ),
            ),
          ),
        );
    final page = widget.searchSession
        ? scrollable
        : BrowsePageScroll(
            pageKey:
                'asmr_list:${ref.read(asmrLibraryControllerProvider)?.browseCacheScope ?? ''}:${widget.category.name}',
            controller: widget.scrollController,
            anchorIndices: workIndexById,
            child: scrollable,
          );
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        _handleActivityChanged();
        return Stack(
          children: [
            page,
            if (activeError != null &&
                visibleWorks.isNotEmpty &&
                !shouldShowAsmrUnavailableFeedback(activeError))
              AppOperationFeedback(
                message: localizedAsmrCatalogErrorText(i18n, activeError),
                active: _isActive &&
                    !showPlaceholder &&
                    !state.isLoading &&
                    !state.isRefreshing &&
                    state.hasAttemptedLoad,
                actionLabel: i18n.tr('retry'),
                onAction: () => unawaited(_handleRefresh()),
              ),
          ],
        );
      },
    );
  }

  void _loadMoreOncePerScroll(AsmrCategoryViewState state) {
    final current = (
      paginationToken: state.paginationToken,
      workCount: state.works.length,
    );
    if (!_isActive ||
        _loadMoreTriggeredInCurrentScroll == current ||
        state.isLoadingMore ||
        !state.hasMore) {
      return;
    }
    _loadMoreTriggeredInCurrentScroll = current;
    unawaited(_loadMore(expectedPaginationToken: state.paginationToken));
  }

  bool _canAutomaticallyLoadMore(AsmrCategoryViewState state) =>
      (state.works.isNotEmpty || widget.filters != emptySearchFilters) &&
      !state.isLoading &&
      !state.isLoadingMore &&
      state.hasMore &&
      !state.needsLoadMoreRetry;

  void _scheduleAutomaticLoadMore(AsmrCategoryViewState state) {
    if (_automaticLoadMoreScheduled ||
        !_isActive ||
        !_canAutomaticallyLoadMore(state)) {
      return;
    }
    _automaticLoadMoreScheduled = true;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _automaticLoadMoreCommitKey,
      commit: () {
        _automaticLoadMoreScheduled = false;
        if (!mounted || !_isActive) {
          return;
        }
        final currentState = _lastPresentedState;
        if (currentState == null || !_canAutomaticallyLoadMore(currentState)) {
          return;
        }
        if (!widget.scrollController.hasClients) return;
        final position = widget.scrollController.position;
        if (position.extentAfter > position.viewportDimension) return;
        unawaited(
          _loadMore(expectedPaginationToken: currentState.paginationToken),
        );
      },
    );
  }

  Future<void> _loadMore({Object? expectedPaginationToken}) async {
    await ref
        .read(asmrLibraryControllerProvider)
        ?.loadMoreCategory(
          widget.category,
          searchQuery: widget.searchQuery,
          searchSession: widget.searchSession,
          expectedPaginationToken: expectedPaginationToken,
        );
  }
}

class _SelectableAsmrWorkCard extends StatefulWidget {
  const _SelectableAsmrWorkCard({
    required this.work,
    required this.displayMode,
    this.gridContentWidth,
    required this.searchQuery,
    required this.actionsAvailable,
    required this.selectionListenable,
    required this.onLongPress,
    required this.onToggleSelect,
  });

  final AsmrWork work;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final String searchQuery;
  final bool actionsAvailable;
  final ValueListenable<({bool active, Set<String> ids})> selectionListenable;
  final VoidCallback onLongPress;
  final VoidCallback onToggleSelect;

  @override
  State<_SelectableAsmrWorkCard> createState() =>
      _SelectableAsmrWorkCardState();
}

class _SelectableAsmrWorkCardState extends State<_SelectableAsmrWorkCard> {
  late bool _selectionMode;
  late bool _selected;

  @override
  void initState() {
    super.initState();
    _syncState();
    widget.selectionListenable.addListener(_handleSelectionChanged);
  }

  @override
  void didUpdateWidget(covariant _SelectableAsmrWorkCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.selectionListenable,
      widget.selectionListenable,
    )) {
      oldWidget.selectionListenable.removeListener(_handleSelectionChanged);
      widget.selectionListenable.addListener(_handleSelectionChanged);
    }
    _syncState();
  }

  void _syncState() {
    final snapshot = widget.selectionListenable.value;
    _selectionMode = snapshot.active;
    _selected = snapshot.ids.contains(widget.work.workKey);
  }

  void _handleSelectionChanged() {
    final snapshot = widget.selectionListenable.value;
    final nextMode = snapshot.active;
    final nextSelected = snapshot.ids.contains(widget.work.workKey);
    if (nextMode != _selectionMode || nextSelected != _selected) {
      setState(() {
        _selectionMode = nextMode;
        _selected = nextSelected;
      });
    }
  }

  @override
  void dispose() {
    widget.selectionListenable.removeListener(_handleSelectionChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AsmrWorkTreeCard(
    work: widget.work,
    displayMode: widget.displayMode,
    gridContentWidth: widget.gridContentWidth,
    searchQuery: widget.searchQuery,
    isSelectionMode: _selectionMode,
    isSelected: _selected,
    actionsAvailable: widget.actionsAvailable,
    onLongPress: widget.onLongPress,
    onToggleSelect: widget.onToggleSelect,
  );
}
