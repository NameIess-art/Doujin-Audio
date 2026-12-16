import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../../core/immutable_collections.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/app_language.dart';
import '../domain/asmr_models.dart';

class AsmrLibraryGlobalViewState {
  AsmrLibraryGlobalViewState({
    required this.initialized,
    required List<AsmrCategoryType> visibleCategories,
    required this.contentLanguage,
    required this.contentLanguagePreference,
    required this.revision,
    this.favoritesStatusFilter = AsmrFavoritesStatusFilter.marked,
  }) : visibleCategories = immutableList(visibleCategories);

  final bool initialized;
  final List<AsmrCategoryType> visibleCategories;
  final AsmrContentLanguage contentLanguage;
  final ContentLanguagePreference contentLanguagePreference;
  final int revision;
  final AsmrFavoritesStatusFilter favoritesStatusFilter;

  @override
  bool operator ==(Object other) {
    return other is AsmrLibraryGlobalViewState &&
        initialized == other.initialized &&
        listEquals(visibleCategories, other.visibleCategories) &&
        contentLanguage == other.contentLanguage &&
        contentLanguagePreference == other.contentLanguagePreference &&
        favoritesStatusFilter == other.favoritesStatusFilter &&
        revision == other.revision;
  }

  @override
  int get hashCode => Object.hash(
    initialized,
    Object.hashAll(visibleCategories),
    contentLanguage,
    contentLanguagePreference,
    favoritesStatusFilter,
    revision,
  );
}

/// Shares unchanged chunks between pagination snapshots while keeping indexed
/// access constant-time for the visible list and work ID index.
final class AsmrWorkSnapshot extends ListBase<AsmrWork> {
  factory AsmrWorkSnapshot(Iterable<AsmrWork> works) =>
      works is AsmrWorkSnapshot
      ? works
      : AsmrWorkSnapshot._(const [], 0).updated(additions: works);

  AsmrWorkSnapshot._(this._chunks, this.length);

  static const _chunkSize = 64;
  final List<List<AsmrWork>> _chunks;

  @override
  final int length;

  @override
  set length(int _) => throw UnsupportedError('Immutable works snapshot');

  @override
  AsmrWork operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _chunks[index ~/ _chunkSize][index % _chunkSize];
  }

  @override
  void operator []=(int _, AsmrWork _) =>
      throw UnsupportedError('Immutable works snapshot');

  /// Returns changed objects in a prefix whose length is already known. A
  /// page shares its unchanged chunks with the preceding snapshot.
  static Iterable<int> changedPrefixIndices(
    List<AsmrWork> previous,
    List<AsmrWork> current,
  ) sync* {
    assert(current.length >= previous.length);
    if (previous is AsmrWorkSnapshot && current is AsmrWorkSnapshot) {
      for (var chunk = 0; chunk < previous._chunks.length; chunk++) {
        final before = previous._chunks[chunk];
        final after = current._chunks[chunk];
        if (identical(before, after)) continue;
        for (var offset = 0; offset < before.length; offset++) {
          if (!identical(before[offset], after[offset])) {
            yield chunk * _chunkSize + offset;
          }
        }
      }
      return;
    }
    for (var index = 0; index < previous.length; index++) {
      if (!identical(previous[index], current[index])) yield index;
    }
  }

  AsmrWorkSnapshot updated({
    Iterable<AsmrWork> additions = const [],
    Map<int, AsmrWork> replacements = const {},
  }) {
    final added = additions.iterator;
    final hasAdditions = added.moveNext();
    if (!hasAdditions && replacements.isEmpty) return this;

    final chunks = List<List<AsmrWork>>.of(_chunks);
    final copied = <int>{};
    void copyChunk(int index) {
      if (copied.add(index)) chunks[index] = List.of(chunks[index]);
    }

    for (final MapEntry(:key, :value) in replacements.entries) {
      RangeError.checkValidIndex(key, this);
      final chunk = key ~/ _chunkSize;
      copyChunk(chunk);
      chunks[chunk][key % _chunkSize] = value;
    }

    var updatedLength = length;
    if (hasAdditions) {
      if (updatedLength % _chunkSize != 0) copyChunk(chunks.length - 1);
      do {
        if (updatedLength % _chunkSize == 0) chunks.add([]);
        chunks.last.add(added.current);
        updatedLength++;
      } while (added.moveNext());
    }
    return AsmrWorkSnapshot._(chunks, updatedLength);
  }
}

class AsmrCategoryViewState {
  AsmrCategoryViewState({
    required this.category,
    required List<AsmrWork> works,
    required this.isLoading,
    required this.isLoadingMore,
    required this.isRefreshing,
    required this.isStale,
    required this.hasAttemptedLoad,
    required this.hasMore,
    required this.needsLoadMoreRetry,
    required this.totalCount,
    this.hasCombinedTotalCount = false,
    required this.activeQuery,
    required this.lastError,
    required this.operationError,
    required this.revision,
    this.paginationToken,
    this.appendedTo,
  }) : works = works is AsmrWorkSnapshot ? works : immutableList(works);

  final AsmrCategoryType category;
  final List<AsmrWork> works;
  final bool isLoading;
  final bool isLoadingMore;
  final bool isRefreshing;
  final bool isStale;
  final bool hasAttemptedLoad;
  final bool hasMore;
  final bool needsLoadMoreRetry;
  final int totalCount;
  final bool hasCombinedTotalCount;
  final String activeQuery;
  final Object? lastError;
  final Object? operationError;
  final int revision;
  final Object? paginationToken;
  final ({Object token, int length})? appendedTo;

  AsmrCategoryViewState withFilteredWorks(
    List<AsmrWork> matches, {
    required ({Object token, int length})? appendedTo,
  }) => AsmrCategoryViewState(
    category: category,
    works: matches,
    isLoading: isLoading,
    isLoadingMore: isLoadingMore,
    isRefreshing: isRefreshing,
    isStale: isStale,
    hasAttemptedLoad: hasAttemptedLoad,
    hasMore: hasMore,
    needsLoadMoreRetry: needsLoadMoreRetry,
    totalCount: matches.length,
    activeQuery: activeQuery,
    lastError: lastError,
    operationError: operationError,
    revision: revision,
    paginationToken: paginationToken,
    appendedTo: appendedTo,
  );

  @override
  bool operator ==(Object other) {
    return other is AsmrCategoryViewState &&
        category == other.category &&
        identical(works, other.works) &&
        isLoading == other.isLoading &&
        isLoadingMore == other.isLoadingMore &&
        isRefreshing == other.isRefreshing &&
        isStale == other.isStale &&
        hasAttemptedLoad == other.hasAttemptedLoad &&
        hasMore == other.hasMore &&
        needsLoadMoreRetry == other.needsLoadMoreRetry &&
        totalCount == other.totalCount &&
        hasCombinedTotalCount == other.hasCombinedTotalCount &&
        activeQuery == other.activeQuery &&
        lastError == other.lastError &&
        operationError == other.operationError &&
        paginationToken == other.paginationToken &&
        appendedTo == other.appendedTo &&
        revision == other.revision;
  }

  @override
  int get hashCode => Object.hash(
    category,
    identityHashCode(works),
    isLoading,
    isLoadingMore,
    isRefreshing,
    isStale,
    hasAttemptedLoad,
    hasMore,
    needsLoadMoreRetry,
    totalCount,
    hasCombinedTotalCount,
    activeQuery,
    lastError,
    operationError,
    revision,
    paginationToken,
    appendedTo,
  );
}

extension AsmrWorkSearchFilters on AsmrWork {
  bool matchesFilters(SearchFilters filters) =>
      (filters.hasSubtitle == null || filters.hasSubtitle == hasSubtitle) &&
      matchesSearchMetadata(
        filters,
        rating: rating,
        userRating: userRating,
        listenStatus: listenStatus,
        duration: duration > Duration.zero ? duration : null,
        releaseDate: releaseDate,
      );
}

class AsmrTrackTreeViewState {
  AsmrTrackTreeViewState({
    required this.workKey,
    required List<AsmrTrackFile>? tree,
    required List<AsmrTrackFile>? visibleTree,
    required this.isLoading,
    required this.isRefreshing,
    required this.isStale,
    required this.operationError,
    required this.revision,
  }) : tree = tree == null ? null : immutableList(tree),
       visibleTree = visibleTree == null ? null : immutableList(visibleTree);

  final String workKey;
  final List<AsmrTrackFile>? tree;
  final List<AsmrTrackFile>? visibleTree;
  final bool isLoading;
  final bool isRefreshing;
  final bool isStale;
  final Object? operationError;
  final int revision;

  @override
  bool operator ==(Object other) {
    return other is AsmrTrackTreeViewState &&
        workKey == other.workKey &&
        identical(tree, other.tree) &&
        identical(visibleTree, other.visibleTree) &&
        isLoading == other.isLoading &&
        isRefreshing == other.isRefreshing &&
        isStale == other.isStale &&
        operationError == other.operationError &&
        revision == other.revision;
  }

  @override
  int get hashCode => Object.hash(
    workKey,
    identityHashCode(tree),
    identityHashCode(visibleTree),
    isLoading,
    isRefreshing,
    isStale,
    operationError,
    revision,
  );
}

class AsmrAuthViewState {
  const AsmrAuthViewState({
    required this.isLoggedIn,
    required this.isRestoring,
    required this.userName,
    required this.revision,
  });

  final bool isLoggedIn;
  final bool isRestoring;
  final String userName;
  final int revision;

  @override
  bool operator ==(Object other) =>
      other is AsmrAuthViewState &&
      isLoggedIn == other.isLoggedIn &&
      isRestoring == other.isRestoring &&
      userName == other.userName;

  @override
  int get hashCode => Object.hash(isLoggedIn, isRestoring, userName);
}

class AsmrSyncViewState {
  const AsmrSyncViewState({
    required this.phase,
    required this.lastSyncAt,
    required this.pendingCount,
    required this.lastError,
    required this.revision,
  });

  final AsmrSyncPhase phase;
  final DateTime? lastSyncAt;
  final int pendingCount;
  final Object? lastError;
  final int revision;

  @override
  bool operator ==(Object other) =>
      other is AsmrSyncViewState &&
      phase == other.phase &&
      lastSyncAt == other.lastSyncAt &&
      pendingCount == other.pendingCount &&
      lastError == other.lastError;

  @override
  int get hashCode => Object.hash(phase, lastSyncAt, pendingCount, lastError);
}
