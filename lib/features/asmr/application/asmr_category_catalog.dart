import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/immutable_collections.dart';
import '../../../core/media/search_query_utils.dart';
import '../domain/asmr_models.dart';
import 'asmr_library_view_state.dart';
import 'asmr_remote_catalog_service.dart';
import 'asmr_request_cancellation.dart';

typedef AsmrCategoryRequestContext = ({
  int authEpoch,
  String? token,
  int contentEpoch,
  AsmrContentLanguage language,
  String scope,
});
typedef _CategoryKey = ({
  String scope,
  AsmrCategoryType category,
  String query,
  int searchEpoch,
});
typedef _CategoryRequestKey = ({
  AsmrCategoryRequestContext context,
  int serial,
});
typedef _VisibleCategoryWorks = ({
  AsmrWorkSnapshot works,
  ({Object token, int length})? appendedTo,
});

final class _CategoryState {
  List<AsmrWork>? works;
  List<AsmrWork>? localSource;
  AsmrCatalogCursor cursor = AsmrCatalogCursor();
  final workIndices = <String, int>{};
  Object paginationToken = Object();
  ({Object token, int length})? appendedTo;
  bool isLoading = false;
  bool isLoadingMore = false;
  int page = 1;
  int? totalCount;
  bool hasCombinedTotalCount = false;
  bool hasMore = false;
  bool needsLoadMoreRetry = false;
  bool preferencesStale = false;
  String? query;
  int revision = 0;
  Object? error;
  int requestSerial = 0;
  Future<void>? refreshTask;
  Future<void>? loadMoreTask;
  AsmrRequestCancellationToken? cancellationToken;

  void publishPagination({int? previousLength}) {
    appendedTo = previousLength == null
        ? null
        : (token: paginationToken, length: previousLength);
    paginationToken = Object();
  }

  void invalidateRequest() {
    cancellationToken?.cancel();
    cancellationToken = null;
    requestSerial++;
    isLoading = false;
    isLoadingMore = false;
    needsLoadMoreRetry = false;
    refreshTask = null;
    loadMoreTask = null;
    publishPagination();
  }
}

/// Owns query snapshots and requests; account and language stay in the controller.
final class AsmrCategoryCatalog {
  AsmrCategoryCatalog({
    required AsmrRemoteCatalogService remoteCatalogService,
    required void Function() onChanged,
    required bool Function(AsmrCategoryRequestContext) isContextCurrent,
    required AsmrCategoryRequestContext Function() currentContext,
    required List<AsmrWork> Function(AsmrCategoryType) localWorks,
    required Set<String> Function() favoriteIds,
    Map<String, AsmrWork> Function()? reviewedByWorkKey,
    bool Function(AsmrWork)? isWorkAllowed,
    bool Function()? hasExclusions,
  }) : _remoteCatalogService = remoteCatalogService,
       _onChanged = onChanged,
       _isContextCurrent = isContextCurrent,
       _currentContext = currentContext,
       _localWorks = localWorks,
       _favoriteIds = favoriteIds,
       _reviewedByWorkKey =
           reviewedByWorkKey ?? (() => const <String, AsmrWork>{}),
       _isWorkAllowed = isWorkAllowed ?? ((_) => true),
       _hasExclusions = hasExclusions ?? (() => false);
  final AsmrRemoteCatalogService _remoteCatalogService;
  final void Function() _onChanged;
  final bool Function(AsmrCategoryRequestContext) _isContextCurrent;
  final AsmrCategoryRequestContext Function() _currentContext;
  final List<AsmrWork> Function(AsmrCategoryType) _localWorks;
  final Set<String> Function() _favoriteIds;
  final Map<String, AsmrWork> Function() _reviewedByWorkKey;
  final bool Function(AsmrWork) _isWorkAllowed;
  final bool Function() _hasExclusions;
  static const int _maxCachedCategoryStates = 32;
  Expando<_VisibleCategoryWorks> _visibleCache = Expando();
  final Map<_CategoryKey, _CategoryState> _categories = {};
  int _activeSearchSessionCount = 0;
  final _ascending = <AsmrCategoryType>{};
  bool ascending(AsmrCategoryType category) => _ascending.contains(category);
  void toggleDirection(AsmrCategoryType category) {
    if (!_ascending.remove(category)) _ascending.add(category);
    for (final entry in _categories.entries) {
      if (entry.key.category != category) continue;
      final state = entry.value;
      state.invalidateRequest();
      state.works = null;
      state.query = null;
      state.error = null;
      state.workIndices.clear();
      state.totalCount = null;
      state.hasMore = false;
      state.revision++;
    }
    _onChanged();
  }

  bool _subtitleOnly = false;
  bool _searchAscending = false;
  void setSearchOptions({required bool subtitleOnly, required bool ascending}) {
    if (_subtitleOnly == subtitleOnly && _searchAscending == ascending) return;
    clearSearchQueries();
    _subtitleOnly = subtitleOnly;
    _searchAscending = ascending;
    _onChanged();
  }

  int _searchEpoch = 1;
  int get searchEpoch => _searchEpoch;
  String _searchQuery = '';
  AsmrCategoryType? _searchCategory;
  final Map<AsmrCategoryType, String> _lastQueries = {};
  final Map<AsmrCategoryType, String> _pendingAuthRefreshes = {};
  final Map<AsmrCategoryType, ({List<AsmrWork> works, List<String> text})>
  _localSearchText = {};
  _CategoryKey _key(
    AsmrCategoryType category,
    String query, [
    AsmrCategoryRequestContext? context,
    bool searchSession = false,
  ]) => (
    scope: (context ?? _currentContext()).scope,
    category: category,
    query: canonicalElementQuery(query),
    // Subtitle-only searches must never publish into the unfiltered browse cache.
    searchEpoch:
        searchSession &&
            (_subtitleOnly ||
                _searchAscending != ascending(category) ||
                canonicalElementQuery(query).isNotEmpty)
        ? _searchEpoch
        : 0,
  );
  _CategoryState _state(
    AsmrCategoryType category, [
    String? query,
    bool searchSession = false,
  ]) {
    final effectiveQuery = canonicalElementQuery(
      query ?? _lastQueries[category] ?? '',
    );
    // Offstage providers can read the previous keyword during invalidation.
    // Do not recreate discarded query entries while they unsubscribe.
    if (searchSession &&
        effectiveQuery.isNotEmpty &&
        effectiveQuery != _searchQuery) {
      return _CategoryState();
    }
    final key = _key(category, effectiveQuery, null, searchSession);
    final existing = _categories.remove(key);
    if (existing != null) {
      _categories[key] = existing;
      return existing;
    }
    final created = _CategoryState();
    _categories[key] = created;
    _trimInactiveCategories(protectedKey: key);
    return created;
  }

  void _trimInactiveCategories({required _CategoryKey protectedKey}) {
    if (_categories.length <= _maxCachedCategoryStates) return;
    final evictable = <_CategoryKey>[];
    for (final entry in _categories.entries) {
      if (_categories.length - evictable.length <= _maxCachedCategoryStates) {
        break;
      }
      final key = entry.key;
      final state = entry.value;
      // Never evict root (empty-query) tabs, actively loading states, or the
      // current search session.
      if (key == protectedKey ||
          key.query.isEmpty ||
          state.isLoading ||
          (key.searchEpoch != 0 && key.searchEpoch == _searchEpoch)) {
        continue;
      }
      evictable.add(key);
    }
    for (final key in evictable) {
      _categories.remove(key);
    }
  }

  static bool isRemote(AsmrCategoryType category) =>
      category != AsmrCategoryType.favorites &&
      category != AsmrCategoryType.history;
  bool isLoading(AsmrCategoryType category) => _state(category).isLoading;
  bool hasLoaded(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) => _state(category, searchQuery, searchSession).works != null;
  bool hasAttemptedLoad(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    final state = _state(category, searchQuery, searchSession);
    if (state.preferencesStale) return false;
    if (!isRemote(category) &&
        canonicalElementQuery(searchQuery).isNotEmpty &&
        !identical(state.localSource, _localWorks(category))) {
      return state.isLoading;
    }
    return state.query != null || state.error != null || state.isLoading;
  }

  Future<void>? pendingRefresh(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) => _state(category, searchQuery, searchSession).refreshTask;
  bool isLoadingMore(AsmrCategoryType category) =>
      _state(category).isLoadingMore;
  bool hasMore(AsmrCategoryType category) => _state(category).hasMore;
  int totalCount(AsmrCategoryType category) =>
      _state(category).totalCount ?? worksFor(category).length;
  String activeQuery(AsmrCategoryType category) => _state(category).query ?? '';
  Object? errorFor(AsmrCategoryType category) => _state(category).error;

  AsmrCategoryViewState viewState(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    final state = _state(category, searchQuery, searchSession);
    final works = filteredWorksFor(
      category,
      searchQuery: searchQuery,
      searchSession: searchSession,
    );
    final rawWorks = state.works;
    return AsmrCategoryViewState(
      category: category,
      works: works,
      isLoading: state.isLoading,
      isLoadingMore: state.isLoadingMore,
      isRefreshing: state.isLoading && state.works != null,
      isStale: state.isLoading && state.works != null,
      hasAttemptedLoad: hasAttemptedLoad(
        category,
        searchQuery: searchQuery,
        searchSession: searchSession,
      ),
      hasMore: state.hasMore,
      needsLoadMoreRetry: state.needsLoadMoreRetry,
      totalCount: isRemote(category)
          ? state.totalCount ?? works.length
          : works.length,
      hasCombinedTotalCount: state.hasCombinedTotalCount,
      activeQuery: state.query ?? canonicalElementQuery(searchQuery),
      lastError: state.error,
      operationError: state.error,
      revision: state.revision,
      paginationToken: state.paginationToken,
      appendedTo: switch (rawWorks) {
        null => null,
        _ when !_hasExclusions() => state.appendedTo,
        _ => _visibleCache[rawWorks]?.appendedTo,
      },
    );
  }

  List<AsmrWork> _visible(List<AsmrWork> works) {
    if (!_hasExclusions()) return works;
    // View states preserve immutable snapshots. Cache that same snapshot so
    // unrelated controller notifications cannot copy and republish the catalog.
    final visible = _visibleCache[works] ??= (
      works: AsmrWorkSnapshot(works.where(_isWorkAllowed)),
      appendedTo: null,
    );
    return visible.works;
  }

  void _extendVisiblePage(
    _CategoryState state,
    List<AsmrWork> previous,
    AsmrWorkSnapshot next,
    List<AsmrWork> additions,
    Map<int, AsmrWork> replacements,
  ) {
    final visible = _visibleCache[previous];
    if (visible == null || !_hasExclusions()) return;

    final visibleReplacements = <int, AsmrWork>{};
    for (final MapEntry(:key, :value) in replacements.entries) {
      final wasAllowed = _isWorkAllowed(previous[key]);
      if (_isWorkAllowed(value) != wasAllowed) return;
      if (!wasAllowed) continue;

      // This projection preserves catalog order. Find the replaced entry by
      // its catalog position without building a second full index.
      var low = 0;
      var high = visible.works.length;
      while (low < high) {
        final middle = (low + high) >> 1;
        final sourceIndex = state.workIndices[visible.works[middle].workKey]!;
        if (sourceIndex < key) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      if (low >= visible.works.length ||
          visible.works[low].workKey != previous[key].workKey) {
        return;
      }
      visibleReplacements[low] = value;
    }
    _visibleCache[next] = (
      works: visible.works.updated(
        additions: additions.where(_isWorkAllowed),
        replacements: visibleReplacements,
      ),
      appendedTo: (token: state.paginationToken, length: visible.works.length),
    );
  }

  List<AsmrWork> worksFor(AsmrCategoryType category) => _visible(
    isRemote(category)
        ? _state(category).works ?? const []
        : _localWorks(category),
  );
  List<AsmrWork> filteredWorksFor(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    if (isRemote(category)) {
      return _visible(
        _state(category, searchQuery, searchSession).works ?? const [],
      );
    }
    final works = _localWorks(category);
    final query = canonicalElementQuery(searchQuery);
    if (query.isEmpty) return _visible(works);
    final state = _state(category, query, searchSession);
    return _visible(
      identical(state.localSource, works) ? state.works ?? const [] : const [],
    );
  }

  int stateRevision(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) => _state(category, canonicalElementQuery(searchQuery), searchSession).revision;

  void preferencesChanged({
    bool interruptRecommendations = false,
    bool recommendationsOnly = false,
  }) {
    if (!recommendationsOnly) {
      _visibleCache = Expando();
    }
    for (final entry in _categories.entries) {
      if (recommendationsOnly &&
          entry.key.category != AsmrCategoryType.recommendation) {
        continue;
      }
      final state = entry.value;
      if (entry.key.category == AsmrCategoryType.recommendation) {
        if (interruptRecommendations) state.invalidateRequest();
        state.preferencesStale = true;
      }
      state.revision++;
    }
    _onChanged();
  }

  void bumpRevision(AsmrCategoryType category) {
    if (!isRemote(category) &&
        !identical(_localSearchText[category]?.works, _localWorks(category))) {
      _localSearchText.remove(category);
    }
    for (final entry in _categories.entries) {
      if (entry.key.category != category) continue;
      final state = entry.value;
      state.revision++;
      if (!isRemote(category) && entry.key.query.isNotEmpty) {
        state.invalidateRequest();
        state.works = null;
        state.localSource = null;
        state.query = null;
        state.error = null;
        unawaited(_reloadLocalSearch(entry.key, state));
      }
    }
  }

  Future<void> _reloadLocalSearch(
    _CategoryKey key,
    _CategoryState state,
  ) async {
    // Let the account mutation finish publishing its new immutable snapshots.
    await Future<void>.value();
    if (!identical(_categories[key], state) ||
        key.scope != _currentContext().scope ||
        (key.searchEpoch != 0 &&
            !isSearchRequestCurrent(key.query, key.category))) {
      return;
    }
    await refresh(
      key.category,
      searchQuery: key.query,
      context: _currentContext(),
      searchSession: key.searchEpoch != 0,
    );
  }

  void refreshLocalSearch() {
    final category = _searchCategory;
    if (category == null || isRemote(category) || _searchQuery.isEmpty) return;
    final state = _state(category, _searchQuery, true);
    final source = _localWorks(category);
    if (identical(state.localSource, source) && state.query != null) {
      return;
    }
    if (state.refreshTask != null && !identical(state.localSource, source)) {
      // A refresh for the previous snapshot will reject its result; cancel it
      // so refresh() can start preparing the replacement instead of joining it.
      state.invalidateRequest();
    }
    unawaited(
      _reloadLocalSearch(_key(category, _searchQuery, null, true), state),
    );
  }

  void updateLocalCounts() {
    for (final category in [
      AsmrCategoryType.favorites,
      AsmrCategoryType.history,
    ]) {
      _state(category).totalCount = _localWorks(category).length;
    }
  }

  void updateFavorites(Map<String, bool> favorites) {
    if (favorites.isEmpty) return;
    final reviews = _reviewedByWorkKey();
    for (final entry in _categories.entries) {
      if (!isRemote(entry.key.category)) continue;
      final state = entry.value;
      final works = state.works;
      if (works == null) continue;
      final replacements = <int, AsmrWork>{};
      for (final favorite in favorites.entries) {
        final index = state.workIndices[favorite.key];
        if (index == null) continue;
        final current = works[index];
        final review = reviews[favorite.key];
        final next = review != null
            ? _overlayReview(current, review)
            : (current.isFavorite == favorite.value
                  ? current
                  : current.copyWith(isFavorite: favorite.value));
        if (identical(next, current)) continue;
        replacements[index] = next;
      }
      if (replacements.isEmpty) continue;
      state.works = AsmrWorkSnapshot(works).updated(replacements: replacements);
      state.revision++;
    }
  }

  void updateWorkReview(String workKey, AsmrWork? reviewedWork) {
    for (final entry in _categories.entries) {
      if (!isRemote(entry.key.category)) continue;
      final state = entry.value;
      final works = state.works;
      if (works == null) continue;
      final index = state.workIndices[workKey];
      if (index == null) continue;
      final current = works[index];
      final next = reviewedWork != null
          ? _overlayReview(current, reviewedWork)
          : current.copyWith(
              isFavorite: false,
              clearListenStatus: true,
              clearUserRating: true,
              reviewText: '',
              clearReviewUpdatedAt: true,
            );
      if (current.listenStatus == next.listenStatus &&
          current.isFavorite == next.isFavorite &&
          current.userRating == next.userRating &&
          current.reviewText == next.reviewText &&
          current.reviewUpdatedAt == next.reviewUpdatedAt) {
        continue;
      }
      state.works = AsmrWorkSnapshot(
        works,
      ).updated(replacements: {index: next});
      state.revision++;
    }
  }

  void syncAllReviewsToCurrent() {
    for (final entry in _categories.entries) {
      if (!isRemote(entry.key.category)) continue;
      final state = entry.value;
      final works = state.works;
      if (works == null || works.isEmpty) continue;
      final synced = _syncFavoritesToCurrent(works);
      if (!identical(synced, works)) {
        state.works = synced;
        state.revision++;
      }
    }
  }

  static AsmrWork _overlayReview(AsmrWork base, AsmrWork review) {
    if (base.listenStatus == review.listenStatus &&
        base.isFavorite == review.isFavorite &&
        base.userRating == review.userRating &&
        base.reviewText == review.reviewText &&
        base.reviewUpdatedAt == review.reviewUpdatedAt) {
      return base;
    }
    return base.copyWith(
      listenStatus: review.listenStatus,
      clearListenStatus: review.listenStatus == null,
      isFavorite: review.isFavorite,
      userRating: review.userRating,
      clearUserRating: review.userRating == null,
      reviewText: review.reviewText,
      reviewUpdatedAt: review.reviewUpdatedAt,
      clearReviewUpdatedAt: review.reviewUpdatedAt == null,
    );
  }

  List<AsmrWork> selectedWorks(
    AsmrCategoryType category, {
    required String searchQuery,
    required bool searchSession,
    required Set<String> workIds,
  }) {
    if (workIds.isEmpty) return const [];
    if (!isRemote(category)) {
      return filteredWorksFor(
        category,
        searchQuery: searchQuery,
        searchSession: searchSession,
      ).where((work) => workIds.contains(work.workKey)).toList(growable: false);
    }
    final state = _state(category, searchQuery, searchSession);
    final works = state.works;
    if (works == null) return const [];
    final indices = <int>[
      for (final id in workIds)
        ?state.workIndices[id],
    ]..sort();
    final hasExclusions = _hasExclusions();
    return [
      for (final index in indices)
        if (!hasExclusions || _isWorkAllowed(works[index])) works[index],
    ];
  }

  Map<AsmrCategoryType, String> get loadedRemoteQueries => {
    for (final entry in _categories.entries)
      if (entry.key.scope == _currentContext().scope &&
          entry.key.searchEpoch == 0 &&
          isRemote(entry.key.category) &&
          entry.value.query != null)
        entry.key.category: entry.key.query,
  };
  void invalidateForAuthChange() {
    final activeScope = _currentContext().scope;
    _categories.removeWhere((key, state) {
      if (key.searchEpoch == 0 &&
          isRemote(key.category) &&
          (state.works != null || state.isLoading)) {
        _pendingAuthRefreshes[key.category] = key.query;
      }
      state.invalidateRequest();
      if (key.scope != activeScope) {
        return true;
      }
      if (!isRemote(key.category)) {
        state.localSource = null;
        state.works = null;
        state.query = null;
      }
      return false;
    });
    _lastQueries.clear();
  }

  Map<AsmrCategoryType, String> takePendingAuthRefreshes() {
    final pending = Map<AsmrCategoryType, String>.from(_pendingAuthRefreshes);
    _pendingAuthRefreshes.clear();
    return pending;
  }

  void invalidateForContentChange() {
    final activeScope = _currentContext().scope;
    _categories.removeWhere((key, state) {
      state.invalidateRequest();
      if (key.scope != activeScope) {
        return true;
      }
      state.revision++;
      if (!isRemote(key.category)) {
        state.localSource = null;
        state.works = null;
        state.query = null;
      }
      return false;
    });
    _lastQueries.clear();
  }

  void cancelRequests() {
    for (final state in _categories.values) {
      state.invalidateRequest();
    }
  }

  void clearWorks() {
    cancelRequests();
    _categories.clear();
    _lastQueries.clear();
    _pendingAuthRefreshes.clear();
    _localSearchText.clear();
    refreshLocalSearch();
  }

  void beginSearchSession() {
    if (_activeSearchSessionCount++ == 0) {
      clearSearchQueries();
    }
  }

  void endSearchSession() {
    if (_activeSearchSessionCount <= 0) {
      _activeSearchSessionCount = 0;
      return;
    }
    if (--_activeSearchSessionCount == 0) {
      _subtitleOnly = false;
      _searchAscending = false;
      clearSearchQueries();
    }
  }

  void clearSearchQueries() {
    _searchEpoch++;
    _searchQuery = '';
    _searchCategory = null;
    _categories.removeWhere((key, state) {
      if (key.searchEpoch == 0) return false;
      state.invalidateRequest();
      return true;
    });
  }

  void setSearchQuery(String query, AsmrCategoryType category) {
    final normalized = canonicalElementQuery(query);
    final changed = normalized != _searchQuery || category != _searchCategory;
    if (!changed) return;
    var stateChanged = false;
    if (normalized != _searchQuery) {
      stateChanged = _categories.entries.any(
        (entry) =>
            entry.key.searchEpoch != 0 && entry.value.cancellationToken != null,
      );
      clearSearchQueries();
    }
    _searchQuery = normalized;
    _searchCategory = category;
    for (final entry in _categories.entries) {
      if (entry.key.searchEpoch != 0 &&
          entry.key.category != category &&
          entry.value.cancellationToken != null) {
        entry.value.invalidateRequest();
        stateChanged = true;
      }
    }
    // Query-dependent views subscribe to the new key themselves. Only broadcast
    // cancellation of live state; completed query eviction does not alter roots.
    if (stateChanged) _onChanged();
  }

  bool isSearchRequestCurrent(String query, AsmrCategoryType category) =>
      canonicalElementQuery(query) == _searchQuery &&
      (_searchQuery.isEmpty || _searchCategory == category);

  bool _isCurrent(_CategoryKey key, _CategoryRequestKey request) =>
      _isContextCurrent(request.context) &&
      request.serial == _categories[key]?.requestSerial;

  Future<void> refresh(
    AsmrCategoryType category, {
    required String searchQuery,
    required AsmrCategoryRequestContext context,
    bool searchSession = false,
  }) => _refreshInternal(
    category,
    searchQuery: searchQuery,
    context: context,
    searchSession: searchSession,
    waitForLoadMore: true,
  );

  Future<void> _refreshInternal(
    AsmrCategoryType category, {
    required String searchQuery,
    required AsmrCategoryRequestContext context,
    required bool searchSession,
    required bool waitForLoadMore,
  }) async {
    final query = canonicalElementQuery(searchQuery);
    if (searchSession && !isSearchRequestCurrent(query, category)) return;
    if (!searchSession) _lastQueries[category] = query;
    final cacheKey = _key(category, query, context, searchSession);
    final state = _categories.putIfAbsent(cacheKey, _CategoryState.new);
    if (waitForLoadMore) {
      final pagination = state.loadMoreTask;
      if (pagination != null) await pagination;
    }
    if (!_isContextCurrent(context) ||
        (searchSession && !isSearchRequestCurrent(query, category)) ||
        (cacheKey.searchEpoch != 0 && cacheKey.searchEpoch != _searchEpoch)) {
      return;
    }
    if (state.refreshTask != null) return state.refreshTask;
    final request = (context: context, serial: ++state.requestSerial);
    final cancellationToken = AsmrRequestCancellationToken();
    state.cancellationToken = cancellationToken;
    late final Future<void> task;
    task = _refresh(cacheKey, state, request, cancellationToken).whenComplete(
      () {
        if (identical(state.refreshTask, task)) state.refreshTask = null;
        if (identical(state.cancellationToken, cancellationToken)) {
          state.cancellationToken = null;
        }
      },
    );
    state.refreshTask = task;
    await task;
  }

  Future<AsmrWorkPage> _fetch(
    _CategoryKey key,
    AsmrCategoryRequestContext context,
    int page,
    int serial,
    AsmrRequestCancellationToken cancellationToken,
    AsmrCatalogCursor cursor,
  ) async {
    if (key.category == AsmrCategoryType.recommendation) {
      AsmrPartialCatalogException? partialError;
      int? sourceTotalCount;
      final ranked = await _remoteCatalogService.loadRecommendations(
        searchQuery: key.query,
        language: context.language,
        token: context.token,
        favoriteWorks: _localWorks(AsmrCategoryType.favorites),
        historyWorks: _localWorks(AsmrCategoryType.history),
        refreshSeed: serial,
        hasSubtitle: cursor.hasSubtitle,
        cancellationToken: cancellationToken,
        onPartialError: (error) => partialError = error,
        onSourceTotalCount: (count) => sourceTotalCount = count,
      );
      return AsmrMergedWorkPage(
        works: ranked,
        currentPage: 1,
        pageSize: ranked.length,
        hasMore: false,
        partialError: partialError,
        sourceTotalCount: sourceTotalCount,
      );
    }
    return _remoteCatalogService.loadPage(
      key.category,
      searchQuery: key.query,
      page: page,
      language: context.language,
      token: context.token,
      cancellationToken: cancellationToken,
      cursor: cursor,
    );
  }

  Future<void> _refresh(
    _CategoryKey cacheKey,
    _CategoryState state,
    _CategoryRequestKey request,
    AsmrRequestCancellationToken cancellationToken,
  ) async {
    state.isLoading = true;
    state.preferencesStale = false;
    state.needsLoadMoreRetry = false;
    state.error = null;
    if (_isCurrent(cacheKey, request)) _onChanged();
    try {
      if (!_isCurrent(cacheKey, request)) return;
      if (!isRemote(cacheKey.category)) {
        final source = _localWorks(cacheKey.category);
        if (!identical(state.localSource, source)) state.works = null;
        state.localSource = source;
        if (cacheKey.query.isNotEmpty) {
          final searchable = _localSearchText[cacheKey.category];
          final prepared = await cancellationToken.waitFor(
            compute(_prepareLocalSearch, (
              works: source,
              text: identical(searchable?.works, source)
                  ? searchable!.text
                  : null,
              query: cacheKey.query,
            )),
          );
          if (!_isCurrent(cacheKey, request) ||
              !identical(source, _localWorks(cacheKey.category))) {
            return;
          }
          _localSearchText[cacheKey.category] = (
            works: source,
            text: prepared.text,
          );
          state.works = prepared.works;
        }
        state.query = cacheKey.query;
        state.hasMore = false;
        state.revision++;
        return;
      }
      final cursor = AsmrCatalogCursor(
        ascending: cacheKey.searchEpoch != 0
            ? _searchAscending
            : ascending(cacheKey.category),
        hasSubtitle: cacheKey.searchEpoch != 0 && _subtitleOnly,
      );
      final result = await _fetch(
        cacheKey,
        request.context,
        1,
        request.serial,
        cancellationToken,
        cursor,
      );
      if (!_isCurrent(cacheKey, request)) return;
      final prepared = _syncFavoritesToCurrent(
        await _preparePage(result.works, cancellationToken),
      );
      if (!_isCurrent(cacheKey, request)) return;
      state.works = AsmrWorkSnapshot(prepared);
      state.workIndices.clear();
      for (var index = 0; index < prepared.length; index++) {
        state.workIndices[prepared[index].workKey] = index;
      }
      state.cursor = cursor;
      _applyPageResult(state, cacheKey.query, result);
      state.publishPagination();
      state.revision++;
      _onChanged();
    } on AsmrRequestCancelled {
      // Superseded searches are normal invalidation, not network failures.
    } catch (error) {
      if (_isCurrent(cacheKey, request)) state.error = error;
    } finally {
      if (identical(state.cancellationToken, cancellationToken)) {
        state.cancellationToken = null;
        state.refreshTask = null;
      }
      if (_isCurrent(cacheKey, request)) {
        state.isLoading = false;
        _onChanged();
      }
    }
  }

  Future<void> loadMore(
    AsmrCategoryType category, {
    required String searchQuery,
    required AsmrCategoryRequestContext context,
    bool searchSession = false,
    Object? expectedPaginationToken,
  }) async {
    if (searchSession && !isSearchRequestCurrent(searchQuery, category)) return;
    final state = _state(category, searchQuery, searchSession);
    while (state.refreshTask != null) {
      await state.refreshTask;
    }
    if (!_isContextCurrent(context) ||
        (expectedPaginationToken != null &&
            !identical(state.paginationToken, expectedPaginationToken)) ||
        (searchSession && !isSearchRequestCurrent(searchQuery, category)) ||
        (searchSession && !_categories.containsValue(state))) {
      return;
    }
    if (state.works == null) {
      if (!isRemote(category) || category == AsmrCategoryType.recommendation) {
        return;
      }
      await refresh(
        category,
        searchQuery: searchQuery,
        context: context,
        searchSession: searchSession,
      );
      return;
    }
    final existing = state.loadMoreTask;
    if (existing != null) return existing;
    late final Future<void> task;
    task =
        _loadMore(
          category,
          searchQuery: searchQuery,
          context: context,
          searchSession: searchSession,
        ).whenComplete(() {
          if (identical(state.loadMoreTask, task)) state.loadMoreTask = null;
        });
    state.loadMoreTask = task;
    await task;
  }

  Future<void> _loadMore(
    AsmrCategoryType category, {
    required String searchQuery,
    required AsmrCategoryRequestContext context,
    bool searchSession = false,
  }) async {
    final query = canonicalElementQuery(searchQuery);
    if (searchSession && !isSearchRequestCurrent(query, category)) return;
    final state = _state(category, query, searchSession);
    final refreshTask = state.refreshTask;
    if (refreshTask != null) await refreshTask;
    if (!isRemote(category) ||
        (searchSession && !isSearchRequestCurrent(query, category)) ||
        category == AsmrCategoryType.recommendation ||
        state.isLoadingMore ||
        !_isContextCurrent(context)) {
      return;
    }
    if (state.works == null) {
      await _refreshInternal(
        category,
        searchQuery: query,
        context: context,
        searchSession: searchSession,
        waitForLoadMore: false,
      );
      return;
    }
    if (!state.hasMore) return;
    final key = _key(category, query, context, searchSession);
    final request = (context: context, serial: ++state.requestSerial);
    final cancellationToken = AsmrRequestCancellationToken();
    state.cancellationToken = cancellationToken;
    state.isLoadingMore = true;
    state.needsLoadMoreRetry = false;
    state.error = null;
    _onChanged();
    try {
      final cursor = state.cursor.stagePage();
      final result = await _fetch(
        key,
        context,
        state.page + 1,
        request.serial,
        cancellationToken,
        cursor,
      );
      if (!_isCurrent(key, request)) return;
      final additions = _syncFavoritesToCurrent(
        await _preparePage(
          result.works
              .where((work) => !state.workIndices.containsKey(work.workKey))
              .toList(growable: false),
          cancellationToken,
        ),
      );
      if (!_isCurrent(key, request)) return;
      final previous = state.works!;
      // Only duplicate works from the new page can change existing records.
      // Read their current values so concurrent favorite changes survive.
      final replacements = <int, AsmrWork>{};
      final updates = result is AsmrMergedWorkPage
          ? result.works.followedBy(result.resourceUpdates)
          : result.works;
      for (final work in updates) {
        final index = state.workIndices[work.workKey];
        if (index == null) continue;
        final existing = previous[index];
        final merged = (replacements[index] ?? existing).mergedWith(work);
        final replacement = merged.isFavorite == existing.isFavorite
            ? merged
            : merged.copyWith(isFavorite: existing.isFavorite);
        if (!identical(replacement, existing)) {
          replacements[index] = replacement;
        }
      }
      if (additions.isNotEmpty || replacements.isNotEmpty) {
        final next = AsmrWorkSnapshot(
          previous,
        ).updated(additions: additions, replacements: replacements);
        _extendVisiblePage(state, previous, next, additions, replacements);
        state.works = next;
      }
      for (var index = 0; index < additions.length; index++) {
        state.workIndices[additions[index].workKey] = previous.length + index;
      }
      state.cursor = cursor..publishPage();
      state.revision++;
      _applyPageResult(state, query, result);
      // Duplicate records may update data in place, while the work keys in
      // the existing prefix retain their order.
      state.publishPagination(previousLength: previous.length);
      state.needsLoadMoreRetry = additions.isEmpty && state.hasMore;
    } on AsmrRequestCancelled {
      // Retain completed pages so returning to this category can resume.
    } catch (error) {
      if (_isCurrent(key, request)) {
        state.error = error;
        state.needsLoadMoreRetry = true;
        state.publishPagination();
      }
    } finally {
      if (identical(state.cancellationToken, cancellationToken)) {
        state.cancellationToken = null;
      }
      if (_isCurrent(key, request)) {
        state.isLoadingMore = false;
        _onChanged();
      }
    }
  }

  Future<List<AsmrWork>> _preparePage(
    List<AsmrWork> works,
    AsmrRequestCancellationToken cancellationToken,
  ) async {
    if (works.isEmpty) return const [];
    cancellationToken.throwIfCancelled();
    final favorites = _favoriteIds();
    return _prepareCategoryPage((incoming: works, favoriteIds: favorites));
  }

  List<AsmrWork> _syncFavoritesToCurrent(List<AsmrWork> works) {
    if (works.isEmpty) return works;
    final favorites = _favoriteIds();
    final reviews = _reviewedByWorkKey();
    final replacements = <int, AsmrWork>{};
    for (var i = 0; i < works.length; i++) {
      final work = works[i];
      final review = reviews[work.workKey];
      if (review != null) {
        final overlaid = _overlayReview(work, review);
        if (!identical(overlaid, work)) {
          replacements[i] = overlaid;
        }
        continue;
      }
      final favorite = favorites.contains(work.workKey);
      if (work.isFavorite == favorite) continue;
      replacements[i] = work.copyWith(isFavorite: favorite);
    }
    return replacements.isEmpty
        ? works
        : AsmrWorkSnapshot(works).updated(replacements: replacements);
  }

  void _applyPageResult(
    _CategoryState state,
    String query,
    AsmrWorkPage result,
  ) {
    state.query = query;
    state.page = result.currentPage;
    state.totalCount = result is AsmrMergedWorkPage
        ? result.sourceTotalCount
        : result.totalCount;
    state.hasCombinedTotalCount =
        result is AsmrMergedWorkPage && result.sourceTotalCount != null;
    state.hasMore =
        result.hasMore &&
        (result is AsmrMergedWorkPage ||
            (state.works?.length ?? 0) < result.totalCount);
    if (result is AsmrMergedWorkPage) state.error = result.partialError;
  }
}

({List<AsmrWork> works, List<String> text}) _prepareLocalSearch(
  ({List<AsmrWork> works, List<String>? text, String query}) request,
) {
  final whitespace = RegExp(r'\s+');
  final text =
      request.text ??
      [
        for (final work in request.works)
          [
                work.title,
                work.circleName,
                work.workCode,
                work.sourceId,
                work.reviewText,
                ...work.tags,
                ...work.voiceActors,
              ]
              .map(
                (value) =>
                    value.replaceAll(whitespace, ' ').trim().toLowerCase(),
              )
              .join('\n'),
      ];
  final elements = parseSearchElements(request.query) ?? emptySearchElements;
  final all = elements.all.map((term) => term.toLowerCase()).toList();
  final any = elements.any.map((term) => term.toLowerCase()).toList();
  return (
    works: immutableList([
      for (var i = 0; i < request.works.length; i++)
        if (all.every(text[i].contains) &&
            (any.isEmpty || any.any(text[i].contains)))
          request.works[i],
    ]),
    text: text,
  );
}

List<AsmrWork> _prepareCategoryPage(
  ({List<AsmrWork> incoming, Set<String> favoriteIds}) request,
) {
  final ids = <String>{};
  final additions = <AsmrWork>[];
  for (final work in request.incoming) {
    if (!ids.add(work.workKey)) continue;
    final favorite = request.favoriteIds.contains(work.workKey);
    additions.add(
      work.isFavorite == favorite ? work : work.copyWith(isFavorite: favorite),
    );
  }
  return immutableList(additions);
}
